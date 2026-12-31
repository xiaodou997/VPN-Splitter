// SPDX-License-Identifier: MIT
// Runs one OpenVPN 3 Core client on its own thread. The core never sees a network
// interface: what the server pushes is reported as a proposal, packets go through callbacks.
#include "splitter-openvpn.h"

#include <client/ovpncli.cpp>
#include <openvpn/crypto/data_epoch.cpp>
#include <openvpn/tun/builder/capture.hpp>
#include <openvpn/tun/extern/config.hpp>

#include <condition_variable>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>

#if !defined(OPENVPN_EXTERNAL_TUN_FACTORY)
#error the core must not create a network interface
#endif

namespace {

using namespace openvpn;

void wipe(std::string &text) {
    if (!text.empty()) OPENSSL_cleanse(text.data(), text.size());
    text.clear();
}

struct Network {
    std::string address, server, address6;
    std::vector<std::string> dns, routes6;
    int prefix = 0, mtu = 0, routes = 0;
    bool default_route = false;
};

class Tunnel;

} // namespace

struct splitter_ovpn final : public ClientAPI::OpenVPNClient {
    splitter_ovpn_callbacks callbacks;
    ClientAPI::Config config;
    ClientAPI::ProvideCreds credentials;
    std::thread thread;

    // Guards the fields below; `idle` also wakes senders.
    std::mutex mutex;
    std::condition_variable idle;
    openvpn_io::io_context *context = nullptr; // set while the core runs
    int senders = 0;
    bool ended = false;
    std::optional<splitter_ovpn_batch> pending;

    // Engine thread only.
    Tunnel *tunnel = nullptr;
    std::unique_ptr<Network> proposal;
    uint64_t epoch = 0;
    int32_t failure = 0;
    bool allow_cbc = false;
    bool key_locked = false;

    void run();
    void finish_batch();
    int32_t load();
    void report(int32_t event) { callbacks.event(callbacks.context, event); }
    void fail(int32_t code) { if (!failure) failure = code; }

    TunClientFactory *new_tun_factory(const ExternalTun::Config &conf, const OptionList &) override;
    void event(const ClientAPI::Event &event) override;
    void acc_event(const ClientAPI::AppCustomControlMessageEvent &) override {}
    void log(const ClientAPI::LogInfo &info) override {
        if (callbacks.log) callbacks.log(callbacks.context, info.text.c_str());
    }
    bool pause_on_connection_timeout() override { return false; }
    void external_pki_cert_request(ClientAPI::ExternalPKICertRequest &request) override { request.error = true; }
    void external_pki_sign_request(ClientAPI::ExternalPKISignRequest &request) override { request.error = true; }
    void connect_pre_run() override {
        const std::lock_guard<std::mutex> lock(mutex);
        context = state->io_context();
    }
    // Unlike stop(), this also counts when the core has not begun to connect yet.
    void halt() { state->trigger_async_stop_local(); }
    void announce();
};

namespace {

class Tunnel final : public TunClient {
  public:
    bool open = false;

    Tunnel(splitter_ovpn &engine_, const ExternalTun::Config &config_, TunClientParent &parent_)
        : engine(engine_), config(config_), parent(parent_), state(new TunProp::State) {}
    ~Tunnel() override { detach(); }

    void tun_start(const OptionList &options, TransportClient &transport, CryptoDCSettings &crypto) override {
        // The core lets a server choose any cipher it knows, "none" included. This is what
        // both sides settled on, whatever way it was negotiated.
        if (!acceptable(crypto)) {
            engine.fail(SPLITTER_OVPN_PROTOCOL);
            throw ErrorCode(Error::TUN_SETUP_FAILED, true, "cipher");
        }
        propose(options, transport);
    }

    void propose(const OptionList &options, TransportClient &transport) {
        TunBuilderCapture::Ptr capture(new TunBuilderCapture);
        const TunProp::Config &properties = config.tun_prop;
        try {
            TunProp::configure_builder(capture.get(), state.get(), config.stats.get(),
                                       transport.server_endpoint_addr(), properties, options, nullptr, false);
        } catch (const std::exception &) {
            engine.fail(SPLITTER_OVPN_ADDRESS);
            throw ErrorCode(Error::TUN_SETUP_FAILED, true, "network proposal");
        }
        const auto *address = capture->vpn_ipv4();
        if (!address || address->prefix_length < 1 || address->prefix_length > 32) {
            engine.fail(SPLITTER_OVPN_ADDRESS);
            throw ErrorCode(Error::TUN_SETUP_FAILED, true, "no IPv4 address");
        }
        auto network = std::make_unique<Network>();
        network->address = address->address;
        network->prefix = address->prefix_length;
        network->mtu = capture->mtu;
        network->server = transport.server_endpoint_addr().to_string();
        network->default_route = capture->reroute_gw.ipv4;
        for (const auto &route : capture->add_routes) if (!route.ipv6) ++network->routes;
        // A server that carries no IPv6 usually assigns no address, or says so.
        if (const auto *address6 = capture->vpn_ipv6(); address6 && !capture->block_ipv6) {
            network->address6 = address6->address;
            network->routes6.push_back(address6->address + "/" + std::to_string(address6->prefix_length));
            if (capture->reroute_gw.ipv6) network->routes6.push_back("::/0");
            for (const auto &route : capture->add_routes)
                if (route.ipv6 && network->routes6.size() < 1024)
                    network->routes6.push_back(route.address + "/" + std::to_string(route.prefix_length));
        }
        // The lowest number is the preferred server; the others are alternatives to it.
        for (const auto &[priority, server] : capture->dns_options.servers) {
            for (const auto &entry : server.addresses)
                if ((entry.port == 0 || entry.port == 53) && IP::Addr(entry.address).version() == IP::Addr::V4)
                    network->dns.push_back(entry.address);
            if (!network->dns.empty()) break;
        }
        engine.proposal = std::move(network);
        engine.tunnel = this;
        open = false;
        parent.tun_connected();
    }

    bool tun_send(BufferAllocated &buffer) override {
        if (!open || !carries(buffer.c_data(), buffer.size())) return false;
        config.stats->inc_stat(SessionStats::TUN_BYTES_OUT, buffer.size());
        config.stats->inc_stat(SessionStats::TUN_PACKETS_OUT, 1);
        engine.callbacks.packet(engine.callbacks.context, buffer.c_data(), int32_t(buffer.size()));
        return true;
    }

    void take(const uint8_t *bytes, const int32_t *lengths, int32_t count) {
        const Frame::Context &frame = (*config.frame)[Frame::READ_TUN];
        for (int32_t index = 0; index < count; bytes += lengths[index++]) {
            const auto length = size_t(lengths[index]);
            if (!open || engine.tunnel != this) return;
            if (length > frame.payload() || !carries(bytes, length)) continue;
            BufferAllocated buffer;
            frame.prepare(buffer);
            buffer.write(bytes, length);
            receive(buffer);
        }
    }

    void take(const splitter_ovpn_batch &batch) {
        const Frame::Context &frame = (*config.frame)[Frame::READ_TUN];
        for (int32_t index = 0; index < batch.count; ++index) {
            if (!open || engine.tunnel != this || engine.epoch != batch.epoch) return;
            BufferAllocated buffer;
            const auto capacity = frame.prepare(buffer);
            const auto length = size_t(batch.copy(batch.context, index, buffer.data(), int32_t(capacity)));
            if (length > capacity || !carries(buffer.c_data(), length)) continue;
            buffer.set_size(length);
            receive(buffer);
        }
    }

    void stop() override { detach(); }
    void set_disconnect() override {}
    void apply_push_update(const OptionList &options, TransportClient &transport) override {
        // A pushed update cannot change the cipher.
        propose(options, transport);
    }
    std::string tun_name() const override { return "app"; }
    std::string vpn_ip4() const override { return state->vpn_ip4_addr.specified() ? state->vpn_ip4_addr.to_string() : ""; }
    std::string vpn_ip6() const override { return ""; }
    int vpn_mtu() const override { return state->mtu; }

  private:
    void receive(BufferAllocated &buffer) {
        config.stats->inc_stat(SessionStats::TUN_BYTES_IN, buffer.size());
        config.stats->inc_stat(SessionStats::TUN_PACKETS_IN, 1);
        parent.tun_recv(buffer);
    }

    static bool carries(const uint8_t *bytes, size_t length) {
        if (length < 20) return false;
        const unsigned version = IPCommon::version(bytes[0]);
        return version == IPCommon::IPv4 || (version == IPCommon::IPv6 && length >= 40);
    }
    bool acceptable(CryptoDCSettings &crypto) const {
        switch (crypto.cipher()) {
        case CryptoAlgs::AES_128_GCM:
        case CryptoAlgs::AES_192_GCM:
        case CryptoAlgs::AES_256_GCM:
        case CryptoAlgs::CHACHA20_POLY1305:
            return true;
        case CryptoAlgs::AES_128_CBC:
        case CryptoAlgs::AES_192_CBC:
        case CryptoAlgs::AES_256_CBC:
            // Without a digest of at least SHA-1 size these packets would not be authenticated.
            return engine.allow_cbc && CryptoAlgs::defined(crypto.digest())
                && CryptoAlgs::get(crypto.digest()).size() >= 20;
        default:
            return false;
        }
    }
    void detach() {
        open = false;
        if (engine.tunnel == this) { engine.tunnel = nullptr; engine.proposal.reset(); }
    }

    splitter_ovpn &engine;
    ExternalTun::Config config;
    TunClientParent &parent;
    TunProp::State::Ptr state;
};

class TunnelFactory final : public TunClientFactory {
  public:
    TunnelFactory(splitter_ovpn &engine_, const ExternalTun::Config &config_) : engine(engine_), config(config_) {}

    TunClient::Ptr new_tun_client_obj(openvpn_io::io_context &, TunClientParent &parent, TransportClient *) override {
        return TunClient::Ptr(new Tunnel(engine, config, parent));
    }
    bool supports_epoch_data() override { return true; }

  private:
    splitter_ovpn &engine;
    ExternalTun::Config config;
};

int32_t failure_of(const std::string &name) {
    static const std::unordered_map<std::string, int32_t> table = {
        {"AUTH_FAILED", SPLITTER_OVPN_CREDENTIALS},
        {"NEED_CREDS", SPLITTER_OVPN_CREDENTIALS},
        {"SESSION_EXPIRED", SPLITTER_OVPN_CREDENTIALS},
        {"DYNAMIC_CHALLENGE", SPLITTER_OVPN_CHALLENGE},
        {"CERT_VERIFY_FAIL", SPLITTER_OVPN_SERVER_IDENTITY},
        {"SSL_CA_MD_TOO_WEAK", SPLITTER_OVPN_SERVER_IDENTITY},
        {"SSL_CA_KEY_TOO_SMALL", SPLITTER_OVPN_SERVER_IDENTITY},
        {"TLS_ALERT_UNKNOWN_CA", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_ALERT_CERTIFICATE_EXPIRED", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_ALERT_CERTIFICATE_REVOKED", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_ALERT_BAD_CERTIFICATE", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_ALERT_UNSUPPORTED_CERTIFICATE", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_ALERT_MISC", SPLITTER_OVPN_CLIENT_IDENTITY},
        {"TLS_VERSION_MIN", SPLITTER_OVPN_PROTOCOL},
        {"TLS_ALERT_PROTOCOL_VERSION", SPLITTER_OVPN_PROTOCOL},
        {"TLS_ALERT_HANDSHAKE_FAILURE", SPLITTER_OVPN_PROTOCOL},
        {"TLS_SIGALG_DISALLOWED_OR_UNSUPPORTED", SPLITTER_OVPN_PROTOCOL},
        {"COMPRESS_ERROR", SPLITTER_OVPN_PROTOCOL},
        {"CLIENT_HALT", SPLITTER_OVPN_REFUSED},
        {"INACTIVE_TIMEOUT", SPLITTER_OVPN_REFUSED},
        {"TUN_HALT", SPLITTER_OVPN_REFUSED},
        {"PEM_PASSWORD_FAIL", SPLITTER_OVPN_KEY_PASSWORD},
    };
    const auto found = table.find(name);
    return found == table.end() ? 0 : found->second;
}

} // namespace

TunClientFactory *splitter_ovpn::new_tun_factory(const ExternalTun::Config &conf, const OptionList &) {
    return new TunnelFactory(*this, conf);
}

void splitter_ovpn::announce() {
    if (!proposal || !tunnel) return;
    const std::unique_ptr<Network> network = std::move(proposal);
    std::vector<const char *> dns;
    for (const auto &server : network->dns) dns.push_back(server.c_str());
    std::vector<const char *> routes6;
    for (const auto &route : network->routes6) routes6.push_back(route.c_str());
    const splitter_ovpn_network value = {
        network->address.c_str(), network->prefix, network->server.c_str(), network->mtu,
        dns.data(), int32_t(dns.size()), network->routes, network->default_route ? 1 : 0,
        network->address6.empty() ? nullptr : network->address6.c_str(), routes6.data(), int32_t(routes6.size())};
    callbacks.network(callbacks.context, ++epoch, &value);
}

void splitter_ovpn::event(const ClientAPI::Event &event) {
    if (event.name == "CONNECTED") return announce();
    if (event.name == "RECONNECTING") return report(SPLITTER_OVPN_RECONNECTING);
    // A server that opens a web page or asks for a code needs a person. Waiting for one is
    // not offered, so this ends like the older challenge does.
    if (event.name == "INFO" && (event.info.rfind("OPEN_URL:", 0) == 0 || event.info.rfind("WEB_AUTH:", 0) == 0
                                 || event.info.rfind("CR_TEXT:", 0) == 0)) {
        fail(SPLITTER_OVPN_CHALLENGE);
        return halt();
    }
    if (event.name == "DISCONNECTED") return;
    if (const int32_t code = failure_of(event.name)) fail(code);
    else if (event.fatal) fail(SPLITTER_OVPN_ENGINE);
}

int32_t splitter_ovpn::load() {
    ClientAPI::EvalConfig facts = eval_config(config);
    // Accounts with a name and password only have no certificate of their own.
    if (!facts.error && facts.externalPki) {
        config.disableClientCert = true;
        facts = eval_config(config);
    }
    wipe(config.content);
    wipe(config.privateKeyPassword);
    if (facts.error) return SPLITTER_OVPN_CONFIGURATION;
    key_locked = facts.privateKeyPasswordRequired;
    if (!facts.staticChallenge.empty()) return SPLITTER_OVPN_CHALLENGE;
    if (!facts.autologin && credentials.username.empty()) return SPLITTER_OVPN_CREDENTIALS;
    if (!credentials.username.empty()) {
        const ClientAPI::Status status = provide_creds(credentials);
        if (status.error) return SPLITTER_OVPN_CREDENTIALS;
    }
    return 0;
}

// Engine thread only. Detach before calling Swift: it may request the next
// batch immediately. The exit path also covers an exception during take().
void splitter_ovpn::finish_batch() {
    std::optional<splitter_ovpn_batch> batch;
    {
        const std::lock_guard<std::mutex> lock(mutex);
        batch.swap(pending);
    }
    if (batch) batch->finish(batch->context);
}

void splitter_ovpn::run() {
    int32_t code;
    try {
        code = load();
        wipe(credentials.username);
        wipe(credentials.password);
        if (!code) {
            const ClientAPI::Status status = connect();
            if (status.error && !failure) {
                code = failure_of(status.status);
                // Before the first attempt only the file can be wrong. It was read successfully
                // above, so with a locked key what is left is its password.
                if (!code) code = state->is_foreign_thread_access() ? SPLITTER_OVPN_ENGINE
                    : key_locked ? SPLITTER_OVPN_KEY_PASSWORD : SPLITTER_OVPN_CONFIGURATION;
            }
        }
    } catch (const std::exception &) {
        code = SPLITTER_OVPN_ENGINE;
    }
    {
        // From here on no handler runs, so nobody may wait for one.
        const std::lock_guard<std::mutex> lock(mutex);
        context = nullptr;
        ended = true;
    }
    idle.notify_all();
    finish_batch();
    report(failure ? failure : code ? code : int32_t(SPLITTER_OVPN_ENDED));
}

extern "C" {

splitter_ovpn *splitter_ovpn_start(const char *profile, const char *username, const char *password,
                                   const char *key_password, int32_t allow_cbc,
                                   const splitter_ovpn_callbacks *callbacks) {
    try {
        auto engine = std::make_unique<splitter_ovpn>();
        engine->callbacks = *callbacks;
        engine->credentials.username = username ? username : "";
        engine->credentials.password = password ? password : "";
        ClientAPI::Config &config = engine->config;
        config.content = profile;
        config.privateKeyPassword = key_password ? key_password : "";
        config.guiVersion = "VPN-Splitter";
        config.compressionMode = "no";
        config.tunPersist = false;
        config.info = true;
        config.dco = false;
        config.enableNonPreferredDCAlgorithms = engine->allow_cbc = allow_cbc != 0;
        config.googleDnsFallback = false;
        engine->thread = std::thread([raw = engine.get()] { raw->run(); });
        return engine.release();
    } catch (const std::exception &) {
        return nullptr;
    }
}

void splitter_ovpn_open(splitter_ovpn *engine, uint64_t epoch) {
    const std::lock_guard<std::mutex> lock(engine->mutex);
    if (!engine->context) return;
    openvpn_io::post(*engine->context, [engine, epoch] {
        if (engine->tunnel && engine->epoch == epoch) engine->tunnel->open = true;
    });
}

void splitter_ovpn_send(splitter_ovpn *engine, const uint8_t *bytes, const int32_t *lengths, int32_t count) {
    std::unique_lock<std::mutex> lock(engine->mutex);
    if (!engine->context || count <= 0) return;
    bool done = false;
    ++engine->senders;
    // The handler reads the caller's memory: it runs before `done`, or never once `ended` is set.
    openvpn_io::post(*engine->context, [engine, bytes, lengths, count, &done] {
        if (engine->tunnel) engine->tunnel->take(bytes, lengths, count);
        {
            const std::lock_guard<std::mutex> guard(engine->mutex);
            done = true;
        }
        engine->idle.notify_all();
    });
    engine->idle.wait(lock, [&] { return done || engine->ended; });
    --engine->senders;
    engine->idle.notify_all();
}

int32_t splitter_ovpn_submit(splitter_ovpn *engine, const splitter_ovpn_batch *batch) {
    const std::lock_guard<std::mutex> lock(engine->mutex);
    if (!engine->context || engine->pending || batch->count <= 0) return 0;
    engine->pending = *batch;
    try {
        // Only the engine thread can take or clear a published batch. No
        // handler holds a pointer to caller storage after finish_batch().
        openvpn_io::post(*engine->context, [engine] {
            if (engine->tunnel) engine->tunnel->take(*engine->pending);
            engine->finish_batch();
        });
    } catch (const std::exception &) {
        engine->pending.reset();
        return 0;
    }
    return 1;
}

void splitter_ovpn_reconnect(splitter_ovpn *engine) { engine->reconnect(0); }
void splitter_ovpn_pause(splitter_ovpn *engine) { engine->pause(""); }

void splitter_ovpn_stop(splitter_ovpn *engine) {
    engine->halt();
    engine->thread.join();
    {
        std::unique_lock<std::mutex> lock(engine->mutex);
        engine->idle.wait(lock, [&] { return engine->senders == 0; });
    }
    delete engine;
}

const char *splitter_ovpn_version(void) { return OPENVPN_VERSION; }

} // extern "C"
