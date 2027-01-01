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
        let ipv4Protocols = [NSNumber(value: AF_INET)]
        let ipv6Protocols = [NSNumber(value: AF_INET6)]
        let count: @Sendable (Int, Int) -> Void
        let signal: @Sendable (Int, OpenVPNSignal) -> Void
        init(number: Int, flow: NEPacketTunnelFlow, count: @escaping @Sendable (Int, Int) -> Void, signal: @escaping @Sendable (Int, OpenVPNSignal) -> Void) {
            self.number = number; self.flow = flow; self.count = count; self.signal = signal
        }
        static func from(_ context: UnsafeMutableRawPointer?) -> Run { Unmanaged<Run>.fromOpaque(context!).takeUnretainedValue() }
    }
    /// An assignment is unique even when a replacement core starts again at epoch 1.
    private final class Assignment: Sendable {
        let epoch: UInt64
        let gate: ManagedIPv6Gate
        init(_ epoch: UInt64, _ gate: ManagedIPv6Gate) { self.epoch = epoch; self.gate = gate }
    }

    /// Retain the admitted packet array, never a borrowed pointer into Data.
    private final class Batch {
        let owner: OpenVPNEngine
        let packets: [Data]
        init(_ owner: OpenVPNEngine, _ packets: [Data]) { self.owner = owner; self.packets = packets }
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
    private var assignment = Assignment(0, ManagedIPv6Gate([]))
    private var readSequence: UInt64 = 0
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
                let protocols = bytes[0] >> 4 == 6 ? run.ipv6Protocols : run.ipv4Protocols
                _ = run.flow.writePackets([Data(bytes: bytes, count: Int(length))], withProtocols: protocols)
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
            splitter_ovpn_open(core, epoch)
            lock.withLock { self.assignment = Assignment(epoch, gate) }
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
        lock.lock()
        let old = core
        core = nil
        assignment = Assignment(0, assignment.gate)
        lock.unlock()
        guard let old else { return }
        sending.wait() // finish also runs if the event loop exits without taking the batch.
        splitter_ovpn_stop(old.handle)
        old.run.release()
    }

    /// The next batch is requested only after the core took this one or declined it.
    private func read() {
        lock.lock()
        guard !ended else { lock.unlock(); return }
        readSequence &+= 1
        let sequence = readSequence
        lock.unlock()
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.lock.lock()
            guard !self.ended, sequence == self.readSequence else { self.lock.unlock(); return }
            self.readSequence &+= 1 // consume this completion once
            let assignment = self.assignment
            self.lock.unlock()
            // Bound the work on the system's callback. Larger batches and
            // synchronous IPv6 refusals stay on the input queue.
            if packets.count <= 32, packets.count == protocols.count, protocols.allSatisfy({ $0.int32Value == AF_INET }) {
                self.forward(packets, protocols, assignment)
            } else {
                self.input.async { self.forward(packets, protocols, assignment) }
            }
        }
    }
    private func forward(_ packets: [Data], _ protocols: [NSNumber], _ source: Assignment) {
        let accepted = admitted(packets, protocols, source)
        if !submit(accepted, source) {
            // Avoid recursion even if the system completes a read inline.
            input.async { self.read() }
        }
    }

    /// The common case keeps the original batch. Only copy the prefix when
    /// a packet is answered here or dropped, without running any check twice.
    private func admitted(_ packets: [Data], _ protocols: [NSNumber], _ source: Assignment) -> [Data] {
        var filtered: [Data]?
        let paired = min(packets.count, protocols.count)
        for index in 0..<paired {
            let packet = packets[index]
            let keep = switch protocols[index].int32Value {
            case AF_INET: !takes(packet)
            case AF_INET6: admit(packet, source)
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
    private func admit(_ packet: Data, _ source: Assignment) -> Bool {
        guard let answer = source.gate.refusal(packet) else { return true }
        if !answer.isEmpty, lock.withLock({ !ended && assignment === source }) {
            _ = flow.writePackets([answer], withProtocols: [NSNumber(value: AF_INET6)])
        }
        return false
    }
    /// On acceptance the core calls finish exactly once, including on shutdown.
    private func submit(_ packets: [Data], _ source: Assignment) -> Bool {
        guard !packets.isEmpty, let size = Int32(exactly: packets.count) else { return false }
        lock.lock()
        guard !ended, let core, assignment === source else { lock.unlock(); return false }
        sending.enter()
        lock.unlock()
        count(packets.reduce(0) { $0 + $1.count }, 0)
        let retained = Unmanaged.passRetained(Batch(self, packets))
        var batch = splitter_ovpn_batch(context: retained.toOpaque(), epoch: source.epoch, count: size,
            copy: { context, index, destination, capacity in
                let batch = Unmanaged<Batch>.fromOpaque(context).takeUnretainedValue()
                let packet = batch.packets[Int(index)]
                guard packet.count <= capacity else { return 0 }
                packet.copyBytes(to: destination, count: packet.count)
                return Int32(packet.count)
            }, finish: { context in
                let owner = Unmanaged<Batch>.fromOpaque(context).takeRetainedValue().owner
                owner.sending.leave()
                // This is the core's long-lived C++ thread, outside GCD.
                autoreleasepool { owner.read() }
            })
        guard splitter_ovpn_submit(core.handle, &batch) != 0 else {
            retained.release()
            sending.leave()
            return false
        }
        return true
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
