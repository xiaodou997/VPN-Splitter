// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import ProviderConfiguration
import SplitterOpenVPN

/// The OpenVPN core behind its C bridge, joined to the provider's public packet flow. No
/// second network interface and no routes: the core sees packets, never the system.
/// Control calls run one after the other on a queue of their own, because ending a session
/// waits for the core's thread.
final class OpenVPNEngine: @unchecked Sendable {
    /// One start of the core. Its signals carry its number, so late ones can be told apart.
    private final class Run {
        let number: Int
        let flow: NEPacketTunnelFlow
        let count: @Sendable (Int, Int) -> Void
        let signal: @Sendable (Int, OpenVPNSignal) -> Void
        init(number: Int, flow: NEPacketTunnelFlow, count: @escaping @Sendable (Int, Int) -> Void, signal: @escaping @Sendable (Int, OpenVPNSignal) -> Void) {
            self.number = number; self.flow = flow; self.count = count; self.signal = signal
        }
        static func from(_ context: UnsafeMutableRawPointer?) -> Run { Unmanaged<Run>.fromOpaque(context!).takeUnretainedValue() }
    }
    private let flow: NEPacketTunnelFlow
    /// Whether a packet is answered here instead of going into the core.
    private let takes: @Sendable (Data) -> Bool
    private let count: @Sendable (Int, Int) -> Void
    private let signal: @Sendable (Int, OpenVPNSignal) -> Void
    private let control = DispatchQueue(label: "vpnsplitter.openvpn.control")
    private let input = DispatchQueue(label: "vpnsplitter.openvpn.input")
    private let lock = NSLock()
    private let sending = DispatchGroup()
    private var core: (handle: OpaquePointer, run: Unmanaged<Run>)?
    /// What the current session carries of IPv6. Until the first one, nothing.
    private var gate = ManagedIPv6Gate([])
    private var reading = false
    private var ended = false

    /// `count` gets the bytes of the packets that went into and came out of the core.
    init(provider: NEPacketTunnelProvider, takes: @escaping @Sendable (Data) -> Bool, count: @escaping @Sendable (_ sent: Int, _ received: Int) -> Void,
         signal: @escaping @Sendable (Int, OpenVPNSignal) -> Void) {
        flow = provider.packetFlow; self.takes = takes; self.count = count; self.signal = signal
    }

    /// Replaces a running core, for instance when the server moved to another address.
    func start(_ number: Int, _ request: OpenVPNRequest) {
        control.async { [self] in
            close()
            guard !ended else { return }
            let run = Unmanaged.passRetained(Run(number: number, flow: flow, count: count, signal: signal))
            var callbacks = splitter_ovpn_callbacks(context: run.toOpaque(), network: { context, epoch, network in
                let run = Run.from(context), value = network.pointee
                func texts(_ list: UnsafePointer<UnsafePointer<CChar>?>?, _ count: Int32) -> [String] {
                    (0..<Int(count)).compactMap { list?[$0].map { String(cString: $0) } }
                }
                run.signal(run.number, .assigned(epoch, .init(address: String(cString: value.address), prefix: Int(value.prefix),
                    server: String(cString: value.server), mtu: Int(value.mtu), dns: texts(value.dns, value.dns_count),
                    routes: Int(value.routes), defaultRoute: value.default_route != 0,
                    address6: value.address6.map { String(cString: $0) }, routes6: texts(value.routes6, value.routes6_count))))
            }, packet: { context, bytes, length in
                // A packet the system does not take is lost like on any other link.
                let run = Run.from(context)
                run.count(0, Int(length))
                _ = run.flow.writePackets([Data(bytes: bytes, count: Int(length))], withProtocols: [NSNumber(value: bytes[0] >> 4 == 6 ? AF_INET6 : AF_INET)])
            }, event: { context, event in
                let run = Run.from(context)
                run.signal(run.number, event == SPLITTER_OVPN_RECONNECTING ? .reconnecting : .ended(OpenVPNEngine.failure(event)))
            }, log: nil)
            guard let handle = splitter_ovpn_start(request.profile, request.username, request.password, request.keyPassword,
                                                   request.allowsCBC ? 1 : 0, &callbacks) else {
                run.release(); signal(number, .ended(.engine))
                return
            }
            lock.lock(); core = (handle, run); lock.unlock()
        }
    }
    /// The system took the settings of this assignment.
    func open(_ epoch: UInt64, _ gate: ManagedIPv6Gate) {
        control.async { [self] in
            guard let core = current() else { return }
            lock.lock(); self.gate = gate; lock.unlock()
            splitter_ovpn_open(core, epoch)
            if !reading { reading = true; input.async { self.read() } }
        }
    }
    func reconnect() { control.async { [self] in if let core = current() { splitter_ovpn_reconnect(core) } } }
    func pause() { control.async { [self] in if let core = current() { splitter_ovpn_pause(core) } } }
    func stop(_ done: @escaping @Sendable () -> Void) {
        control.async { [self] in lock.lock(); ended = true; lock.unlock(); close(); done() }
    }

    private func current() -> OpaquePointer? { lock.lock(); defer { lock.unlock() }; return core?.handle }
    private func close() {
        lock.lock(); let old = core; core = nil; lock.unlock()
        guard let old else { return }
        sending.wait() // A send ends as soon as the core's thread took the packets.
        splitter_ovpn_stop(old.handle)
        old.run.release()
    }

    /// The next batch is requested only after the core took this one.
    private func read() {
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.input.async {
                lazy var stopped: Bool = { self.lock.lock(); defer { self.lock.unlock() }; return self.ended }()
                self.send(self.admitted(packets, protocols))
                if !stopped { self.read() }
            }
        }
    }
    /// The common case keeps the original batch. Only copy the prefix when
    /// a packet is answered here or dropped, without running any check twice.
    private func admitted(_ packets: [Data], _ protocols: [NSNumber]) -> [Data] {
        var filtered: [Data]?
        let paired = min(packets.count, protocols.count)
        for index in 0..<paired {
            let packet = packets[index]
            let keep = switch protocols[index].int32Value {
            case AF_INET: !takes(packet)
            case AF_INET6: admit(packet)
            default: false
            }
            if keep && !packet.isEmpty {
                filtered?.append(packet)
            } else if filtered == nil {
                filtered = Array(packets.prefix(index))
            }
        }
        return filtered ?? (paired == packets.count ? packets : Array(packets.prefix(paired)))
    }
    /// Also between two sessions a program that uses IPv6 in vain learns it at once.
    private func admit(_ packet: Data) -> Bool {
        lock.lock(); let gate = gate, ended = ended; lock.unlock()
        guard let answer = gate.refusal(packet) else { return true }
        if !answer.isEmpty, !ended { _ = flow.writePackets([answer], withProtocols: [NSNumber(value: AF_INET6)]) }
        return false
    }
    private func send(_ packets: [Data]) {
        guard !packets.isEmpty else { return }
        lock.lock()
        guard let core else { lock.unlock(); return } // Between two sessions: lost, never sent outside.
        sending.enter()
        lock.unlock()
        defer { sending.leave() }
        if packets.count == 1 {
            // The bridge waits for the core to finish reading both borrowed
            // pointers. Neither may be saved for a later asynchronous send.
            let packet = packets[0]
            var length = Int32(packet.count)
            count(packet.count, 0)
            packet.withUnsafeBytes { splitter_ovpn_send(core.handle, $0.bindMemory(to: UInt8.self).baseAddress!, &length, 1) }
            return
        }
        var bytes = Data(capacity: packets.reduce(0) { $0 + $1.count })
        for packet in packets { bytes.append(packet) }
        let lengths = packets.map { Int32($0.count) }
        count(bytes.count, 0)
        bytes.withUnsafeBytes { splitter_ovpn_send(core.handle, $0.bindMemory(to: UInt8.self).baseAddress!, lengths, Int32(lengths.count)) }
    }

    private static func failure(_ event: Int32) -> ManagedRunFailure {
        switch Int(event) {
        case SPLITTER_OVPN_CONFIGURATION: .configuration
        case SPLITTER_OVPN_CREDENTIALS: .credentials
        case SPLITTER_OVPN_CHALLENGE: .oneTimeCode
        case SPLITTER_OVPN_SERVER_IDENTITY: .serverIdentity
        case SPLITTER_OVPN_CLIENT_IDENTITY: .clientIdentity
        case SPLITTER_OVPN_REFUSED: .refused
        case SPLITTER_OVPN_KEY_PASSWORD: .keyPassword
        case SPLITTER_OVPN_ADDRESS: .noAddress
        case SPLITTER_OVPN_PROTOCOL: .encryption
        default: .engine
        }
    }
}
