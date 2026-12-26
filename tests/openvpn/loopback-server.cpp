// SPDX-License-Identifier: MIT
// Test tool only, never part of the app: one OpenVPN server on 127.0.0.1 built from the
// server half of OpenVPN 3 Core's protocol code. It makes no network interface; every IP
// packet that arrives through the tunnel goes back with its two addresses swapped.
#include <iostream>
#define OPENVPN_LOG_STREAM std::cerr
#include <openvpn/log/logsimple.hpp>

#include <openvpn/io/io.hpp>
#include <openvpn/common/platform.hpp>
#include <openvpn/common/size.hpp>
#include <openvpn/crypto/cryptoalgs.hpp>
#include <openvpn/ssl/sslchoose.hpp>
#include <openvpn/client/cliproto.hpp>
#include <openvpn/crypto/cryptodcsel.hpp>
#include <openvpn/frame/frame_init.hpp>
#include <openvpn/init/initprocess.hpp>
#include <openvpn/crypto/data_epoch.cpp>

#include <fstream>
#include <map>
#include <sstream>

using namespace openvpn;
using asio::ip::tcp;
using asio::ip::udp;

namespace {

struct Options {
    std::map<std::string, std::string> values;
    std::string get(const std::string &key, const std::string &fallback = "") const {
        const auto found = values.find(key);
        return found == values.end() ? fallback : found->second;
    }
};

std::string file(const Options &options, const std::string &name) {
    std::ifstream stream(options.get("dir") + "/" + name);
    std::stringstream text;
    text << stream.rdbuf();
    if (text.str().empty()) throw std::runtime_error("missing test file " + name);
    return text.str();
}

void say(const std::string &line) { std::cout << line << std::endl; }

struct Shared {
    explicit Shared(const Options &options_) : options(options_), frame(frame_init(true, 1500, 1500, false)) {
        SSLLib::SSLAPI::Config::Ptr ssl(new SSLLib::SSLAPI::Config());
        random.reset(new SSLLib::RandomAPI());
        ssl->set_mode(Mode(Mode::SERVER));
        ssl->set_frame(frame);
        ssl->set_rng(random);
        ssl->load_ca(file(options, "ca.crt"), true);
        ssl->load_cert(file(options, options.get("identity", "server") + ".crt"));
        ssl->load_private_key(file(options, options.get("identity", "server") + ".key"));
        ssl->set_tls_version_min(TLSVersion::Type::V1_2);
        if (options.get("client-cert") == "none") ssl->set_flags(SSLConst::NO_VERIFY_PEER);
        factory = ssl->new_factory();
        CryptoAlgs::allow_default_dc_algs<SSLLib::CryptoAPI>(factory->libctx());
    }

    ProtoContext::ProtoConfig::Ptr config(const Protocol &protocol) {
        ProtoContext::ProtoConfig::Ptr result(new ProtoContext::ProtoConfig);
        result->ssl_factory = factory;
        result->dc.set_factory(new CryptoDCSelect<SSLLib::CryptoAPI>(factory->libctx(), frame, stats, random));
        result->tlsprf_factory.reset(new CryptoTLSPRFFactory<SSLLib::CryptoAPI>());
        result->frame = frame;
        result->now = &now;
        result->rng = random;
        result->prng = random;
        result->protocol = protocol;
        result->layer = Layer(Layer::OSI_LAYER_3);
        result->dc.set_cipher(CryptoAlgs::lookup(options.get("cipher", "AES-256-GCM")));
        result->dc.set_digest(CryptoAlgs::lookup(options.get("auth", "SHA256")));
        result->enable_op32 = true;
        result->remote_peer_id = 0;
        const std::string wrap = options.get("wrap", "none");
        if (wrap == "auth") {
            result->tls_auth_factory.reset(new CryptoOvpnHMACFactory<SSLLib::CryptoAPI>());
            result->tls_key.parse(file(options, "ta.key"));
            result->set_tls_auth_digest(CryptoAlgs::lookup(options.get("auth", "SHA256")));
            result->key_direction = 0;
        } else if (wrap == "crypt") {
            result->tls_crypt_factory.reset(new CryptoTLSCryptFactory<SSLLib::CryptoAPI>());
            result->tls_key.parse(file(options, "ta.key"));
            result->tls_crypt_ = ProtoContext::ProtoConfig::TLSCrypt::V1;
            result->set_tls_crypt_algs();
        }
        const int renegotiate = std::stoi(options.get("reneg", "3600"));
        result->handshake_window = Time::Duration::seconds(10);
        result->become_primary = Time::Duration::seconds(renegotiate < 10 ? 1 : 10);
        result->renegotiate = Time::Duration::seconds(renegotiate);
        result->expire = Time::Duration::seconds(renegotiate * 2);
        result->tls_timeout = Time::Duration::seconds(1);
        result->keepalive_ping = Time::Duration::seconds(5);
        result->keepalive_timeout = Time::Duration::seconds(60);
        result->keepalive_timeout_early = Time::Duration::seconds(10);
        return result;
    }

    const Options &options;
    Frame::Ptr frame;
    SessionStats::Ptr stats{new SessionStats};
    SSLLib::RandomAPI::Ptr random;
    SSLFactoryAPI::Ptr factory;
    Time now;
    int sessions = 0;
};

class Session final : ProtoContextCallbackInterface {
  public:
    std::function<void(const Buffer &)> send;
    std::function<void()> close;

    Session(asio::io_context &io, Shared &shared_, const Protocol &protocol)
        : shared(shared_), proto(this, shared_.config(protocol), shared_.stats), timer(io), number(++shared_.sessions) {
        say("SESSION " + std::to_string(number));
    }

    void start() {
        proto.update_now();
        proto.reset();
        proto.set_local_peer_id(0);
        proto.start();
        proto.flush(true);
        tick();
    }

    void receive(BufferAllocated &buffer) {
        if (closed) return;
        try {
            proto.update_now();
            const ProtoContext::PacketType type = proto.packet_type(buffer);
            if (type.is_data()) {
                proto.data_decrypt(type, buffer);
                if (buffer.size() >= 20) data(buffer);
                proto.flush(false);
            } else if (type.is_control()) {
                proto.control_net_recv(type, std::move(buffer));
                proto.flush(true);
            }
            if (proto.invalidated()) end("invalidated");
        } catch (const std::exception &error) {
            OPENVPN_LOG("server session: " << error.what());
            end("error");
        }
    }

    void end(const std::string &reason) {
        if (closed) return;
        closed = true;
        timer.cancel();
        proto.pre_destroy();
        say("CLOSED " + std::to_string(number) + " " + reason);
        if (close) close();
    }

  private:
    void tick() {
        timer.expires_after(std::chrono::milliseconds(100));
        timer.async_wait([this](const asio::error_code &error) {
            if (error || closed) return;
            try {
                proto.update_now();
                if (proto.now() >= proto.next_housekeeping()) proto.housekeeping();
                if (proto.invalidated()) return end("invalidated");
            } catch (const std::exception &) {
                return end("error");
            }
            tick();
        });
    }

    void control(const std::string &text) {
        auto buffer = BufferAllocatedRc::Create(1024, BufAllocFlags::GROW);
        buf_append_string(*buffer, text);
        buffer->null_terminate();
        proto.control_send(std::move(buffer));
        proto.flush(true);
    }

    void data(BufferAllocated &buffer) {
        ++packets;
        say("DATA " + std::to_string(number) + " " + std::to_string(buffer.size()));
        const bool six = buffer[0] >> 4 == 6 && buffer.size() >= 40;
        const int start = six ? 8 : 12, length = six ? 16 : 4;
        for (int index = start; index < start + length; ++index) std::swap(buffer[index], buffer[index + length]);
        BufferAllocated answer;
        shared.frame->prepare(Frame::READ_TUN, answer);
        answer.write(buffer.c_data(), buffer.size());
        proto.data_encrypt(answer);
        if (answer.size()) send(answer);
        if (std::to_string(packets) == shared.options.get("restart-after") && number == 1) {
            control("RESTART,test");
            end("restart");
        }
    }

    bool supports_epoch_data() override { return false; }
    void control_net_send(const Buffer &buffer) override { if (send) send(buffer); }
    void active(bool primary) override { say("ACTIVE " + std::to_string(number) + (primary ? " first" : " again")); }

    void server_auth(const std::string &username, const SafeString &password, const std::string &,
                     const AuthCert::Ptr &) override {
        accepted = username == shared.options.get("user") && password.to_string() == shared.options.get("pass");
        say(std::string("AUTH ") + (accepted ? "accepted" : "refused") + (username.empty() ? " anonymous" : " named"));
    }

    void control_recv(BufferPtr &&buffer) override {
        const std::string text = ProtoContext::read_control_string<std::string>(*buffer);
        if (text == "EXIT" || text.rfind("EXIT", 0) == 0) return end("exit");
        if (text != "PUSH_REQUEST") return;
        const std::string answer = shared.options.get("answer", "reply");
        if (!accepted) return control("AUTH_FAILED");
        if (answer == "challenge") return control("AUTH_FAILED,CRV1:R,E:dGVzdA==:dGVzdA==:Code");
        if (answer == "web") return control("INFO_PRE,OPEN_URL:https://login.invalid/");
        if (answer == "halt") return control("HALT,test");
        if (answer == "silent" || pushed) return;
        pushed = true;
        proto.init_data_channel();
        control("PUSH_REPLY," + shared.options.get("push"));
        say("PUSHED " + std::to_string(number));
    }

    Shared &shared;
    ProtoContext proto;
    asio::steady_timer timer;
    int number;
    int packets = 0;
    bool accepted = false, pushed = false, closed = false;
};

class UDPServer {
  public:
    UDPServer(asio::io_context &io_, Shared &shared_)
        : io(io_), shared(shared_),
          socket(io_, udp::endpoint(asio::ip::address_v4::loopback(), uint16_t(std::stoi(shared_.options.get("port", "0"))))) {
        say("PORT " + std::to_string(socket.local_endpoint().port()));
        receive();
    }

  private:
    void receive() {
        shared.frame->prepare(Frame::READ_LINK_UDP, buffer);
        socket.async_receive_from((*shared.frame)[Frame::READ_LINK_UDP].mutable_buffer(buffer), from,
                                  [this](const asio::error_code &error, size_t size) {
            if (error == asio::error::operation_aborted) return;
            if (!error) {
                buffer.set_size(size);
                deliver();
            }
            receive();
        });
    }

    void deliver() {
        auto found = sessions.find(from);
        if (found == sessions.end()) {
            // Only a client's first packet opens a session.
            const int opcode = buffer.empty() ? 0 : buffer[0] >> 3;
            if (opcode != 7) return;
            auto session = std::make_unique<Session>(io, shared, Protocol(Protocol::UDPv4));
            const udp::endpoint peer = from;
            session->send = [this, peer](const Buffer &packet) {
                asio::error_code ignored;
                socket.send_to(asio::buffer(packet.c_data(), packet.size()), peer, 0, ignored);
            };
            session->start();
            found = sessions.emplace(from, std::move(session)).first;
        }
        found->second->receive(buffer);
    }

    asio::io_context &io;
    Shared &shared;
    udp::socket socket;
    udp::endpoint from;
    BufferAllocated buffer;
    std::map<udp::endpoint, std::unique_ptr<Session>> sessions;
};

class TCPLink : public std::enable_shared_from_this<TCPLink> {
  public:
    TCPLink(asio::io_context &io, Shared &shared_, tcp::socket &&socket_)
        : shared(shared_), socket(std::move(socket_)), session(io, shared_, Protocol(Protocol::TCPv4)) {}

    void start() {
        session.send = [this](const Buffer &packet) {
            const uint8_t head[2] = {uint8_t(packet.size() >> 8), uint8_t(packet.size())};
            asio::error_code ignored;
            asio::write(socket, std::array<asio::const_buffer, 2>{asio::buffer(head), asio::buffer(packet.c_data(), packet.size())}, ignored);
        };
        session.close = [this] { asio::error_code ignored; socket.shutdown(tcp::socket::shutdown_both, ignored); };
        session.start();
        head();
    }

  private:
    void head() {
        asio::async_read(socket, asio::buffer(size), [self = shared_from_this()](const asio::error_code &error, size_t) {
            if (error) return self->session.end("disconnected");
            self->body((size_t(self->size[0]) << 8) | self->size[1]);
        });
    }
    void body(size_t length) {
        shared.frame->prepare(Frame::READ_LINK_TCP, buffer);
        if (!length || length > buffer.remaining()) return session.end("oversized");
        asio::async_read(socket, asio::buffer(buffer.data(), length), [self = shared_from_this(), length](const asio::error_code &error, size_t) {
            if (error) return self->session.end("disconnected");
            self->buffer.set_size(length);
            self->session.receive(self->buffer);
            self->head();
        });
    }

    Shared &shared;
    tcp::socket socket;
    Session session;
    uint8_t size[2];
    BufferAllocated buffer;
};

class TCPServer {
  public:
    TCPServer(asio::io_context &io_, Shared &shared_)
        : io(io_), shared(shared_),
          acceptor(io_, tcp::endpoint(asio::ip::address_v4::loopback(), uint16_t(std::stoi(shared_.options.get("port", "0"))))) {
        say("PORT " + std::to_string(acceptor.local_endpoint().port()));
        accept();
    }

  private:
    void accept() {
        acceptor.async_accept([this](const asio::error_code &error, tcp::socket socket) {
            if (error) return;
            std::make_shared<TCPLink>(io, shared, std::move(socket))->start();
            accept();
        });
    }

    asio::io_context &io;
    Shared &shared;
    tcp::acceptor acceptor;
};

} // namespace

int main(int count, char **arguments) {
    try {
        InitProcess::Init init;
        Options options;
        for (int index = 1; index < count; ++index) {
            const std::string argument = arguments[index];
            const size_t split = argument.find('=');
            if (split == std::string::npos) throw std::runtime_error("expected key=value");
            options.values[argument.substr(0, split)] = argument.substr(split + 1);
        }
        Shared shared(options);
        asio::io_context io(1);
        // The test closes our input when it is done, also when it crashes.
        asio::posix::stream_descriptor input(io, ::dup(0));
        char unused[16];
        input.async_read_some(asio::buffer(unused), [&](const asio::error_code &, size_t) { io.stop(); });
        std::unique_ptr<UDPServer> udp_server;
        std::unique_ptr<TCPServer> tcp_server;
        if (options.get("transport", "udp") == "udp") udp_server = std::make_unique<UDPServer>(io, shared);
        else tcp_server = std::make_unique<TCPServer>(io, shared);
        io.run();
        return 0;
    } catch (const std::exception &error) {
        std::cerr << "server: " << error.what() << std::endl;
        return 1;
    }
}
