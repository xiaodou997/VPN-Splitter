// SPDX-License-Identifier: MIT
import Foundation
import Network
import NetworkExtension
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if SWIFT_PACKAGE
import WireGuardKitGo
#endif

public enum SplitterPacketFlowError: String, Error, Sendable {
    case invalidConfiguration, invalidMTU, stale, engineStart, packetRead, packetWrite
}

/// Protocol engine + the originating Provider's PUBLIC packetFlow, not a new utun.
/// Does not generate/apply NE routes or DNS. The host must first obtain a current
/// authorized plan and successful system-settings completion, then start on a worker.
/// Only resolved IPv4 servers and an interface without DNS are admitted. Every packet first goes
/// to `refuse`: nil means that the peers get it, anything else is the answer to its sender, and
/// an empty one means that there is none or that it follows later.
/// `count` gets the bytes of the packets that went into and came out of the engine.
public final class SplitterPacketFlowBackend: @unchecked Sendable,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let pump: PacketPump
    private init(pump: PacketPump) { self.pump = pump }

    public static func start(provider: NEPacketTunnelProvider, configuration: TunnelConfiguration,
                             mtu: Int, isCurrent: @escaping @Sendable () -> Bool,
                             refuse: @escaping @Sendable (Data) -> Data?,
                             count: @escaping @Sendable (_ sent: Int, _ received: Int) -> Void,
                             failure: @escaping @Sendable (SplitterPacketFlowError) -> Void) throws -> SplitterPacketFlowBackend {
        guard (576...65535).contains(mtu) else { throw SplitterPacketFlowError.invalidMTU }
        guard isCurrent() else { throw SplitterPacketFlowError.stale }
        let snapshot = TunnelConfiguration(name: nil, interface: configuration.interface, peers: configuration.peers)
        guard (1...64).contains(snapshot.peers.count), !snapshot.interface.addresses.isEmpty,
              snapshot.interface.addresses.allSatisfy({ $0.address is Network.IPv4Address }),
              snapshot.interface.dns.isEmpty, snapshot.interface.dnsSearch.isEmpty,
              snapshot.peers.allSatisfy({ peer in
                  guard let endpoint = peer.endpoint, case .ipv4 = endpoint.host, endpoint.port.rawValue > 0 else { return false }
                  return !peer.allowedIPs.isEmpty
              }),
              snapshot.interface.mtu.map({ Int($0) == mtu }) ?? true else {
            throw SplitterPacketFlowError.invalidConfiguration
        }
        // Only protocol serialization is reused, NEVER generateNetworkSettings().
        let generator = PacketTunnelSettingsGenerator(tunnelConfiguration: snapshot, resolvedEndpoints: snapshot.peers.map(\.endpoint))
        let (uapi, results) = generator.uapiConfiguration()
        guard results.count == snapshot.peers.count, zip(results, snapshot.peers).allSatisfy({ result, peer in
            guard case .success((_, let resolved))? = result else { return false }
            return resolved == peer.endpoint
        }) else { throw SplitterPacketFlowError.invalidConfiguration }
        guard isCurrent() else { throw SplitterPacketFlowError.stale }
        let handle = wgTurnOnPacketFlow(uapi, Int32(mtu)) // Also asks each server for a handshake.
        guard handle >= 0 else { throw SplitterPacketFlowError.engineStart }
        guard isCurrent() else {
            wgTurnOffPacketFlow(handle)
            throw SplitterPacketFlowError.stale
        }
        let pump = PacketPump(flow: provider.packetFlow, handle: handle, mtu: mtu,
                              isCurrent: isCurrent, refuse: refuse, count: count, failure: failure)
        let backend = SplitterPacketFlowBackend(pump: pump)
        pump.begin()
        return backend
    }

    /// After a change of network or waking up: the same peers at their current addresses,
    /// new sockets and a new handshake. The packet flow and its queues stay.
    public func refresh(_ configuration: TunnelConfiguration) {
        let generator = PacketTunnelSettingsGenerator(tunnelConfiguration: configuration,
                                                      resolvedEndpoints: configuration.peers.map(\.endpoint))
        pump.refresh(generator.endpointUapiConfiguration().0)
    }

    /// Ends protocol and packet work only. NOT evidence of NE settings/DNS restoration.
    /// Go shutdown may block; call off MainActor and retain until it settles.
    public func hasHandshake() -> Bool { pump.hasHandshake() }
    public func stop() { pump.close() }
    deinit { pump.close() }
    public var description: String { "SplitterPacketFlowBackend(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

// Workers retain this state, not the public owner. Releasing that owner closes the
// Go queues even if a read/producer is blocked. All handle claims are lock-guarded.
private final class PacketPump: @unchecked Sendable {
    private let flow: NEPacketTunnelFlow
    private let mtu: Int
    private let current: @Sendable () -> Bool
    private let refuse: @Sendable (Data) -> Data?
    private let count: @Sendable (Int, Int) -> Void
    private let failure: @Sendable (SplitterPacketFlowError) -> Void
    private let lock = NSLock()
    private let closing = DispatchGroup()
    private var handle: Int32?
    private var readSequence: UInt64 = 0
    private var pendingRead: UInt64?
    private var registering: UInt64?
    private let input = DispatchQueue(label: "vpnsplitter.packet-flow.input")
    private let output = DispatchQueue(label: "vpnsplitter.packet-flow.output")
    private let shutdown = DispatchQueue(label: "vpnsplitter.packet-flow.shutdown")

    init(flow: NEPacketTunnelFlow, handle: Int32, mtu: Int,
         isCurrent: @escaping @Sendable () -> Bool, refuse: @escaping @Sendable (Data) -> Data?,
         count: @escaping @Sendable (Int, Int) -> Void,
         failure: @escaping @Sendable (SplitterPacketFlowError) -> Void) {
        self.flow = flow; self.handle = handle; self.mtu = mtu
        current = isCurrent; self.refuse = refuse; self.count = count; self.failure = failure
    }
    func begin() {
        input.async { self.readNext() }
        output.async { self.writeLoop() }
    }
    private func active() -> Int32? {
        guard current() else { fail(.stale); return nil }
        lock.lock(); defer { lock.unlock() }
        return handle
    }
    func hasHandshake() -> Bool {
        guard let id = active(), wgPacketFlowHandshake(id) == 1 else { return false }
        return active() == id
    }
    func refresh(_ endpoints: String) {
        guard let id = active() else { return }
        guard wgRefreshPacketFlow(id, endpoints) == 0 else { fail(.engineStart); return }
    }
    private func readNext() {
        guard let expected = active() else { return }
        lock.lock()
        guard handle == expected, pendingRead == nil else { lock.unlock(); return }
        // The callback captures this pump. Its sequence never has to identify
        // a different pump, even when an old callback arrives after restart.
        guard readSequence < .max else { lock.unlock(); fail(.packetRead); return }
        readSequence += 1
        let token = readSequence
        pendingRead = token
        registering = token
        lock.unlock()
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.lock.lock()
            let accept = self.handle == expected && self.pendingRead == token
            let inline = self.registering == token
            if accept { self.pendingRead = nil }
            self.lock.unlock()
            guard accept else { return }
            let batch = Input(packets: packets, protocols: protocols, handle: expected)
            // A synchronous completion must never recurse into readPackets.
            // Keep IPv6 refusals and large reads off the system callback.
            if !inline, packets.count <= 32, packets.count == protocols.count,
               protocols.allSatisfy({ $0.int32Value == AF_INET }) {
                self.forward(batch, worker: false)
            } else {
                self.input.async { self.forward(batch, worker: true) }
            }
        }
        lock.lock()
        if registering == token { registering = nil }
        lock.unlock()
    }

    private struct Input: Sendable {
        let packets: [Data]
        let protocols: [NSNumber]
        let handle: Int32
    }

    private static let limit = 8

    /// A consecutive run already admitted by Swift, optionally followed by
    /// one local answer or drop. Never repeat a DNS lookup on backpressure.
    private struct Group: Sendable {
        let accepted: Range<Int>
        let next: Int
        let answer: Data?
    }

    private func prepare(_ batch: Input, from start: Int, until end: Int) -> Group? {
        let stop = min(start + Self.limit, end)
        for index in start..<stop {
            let packet = batch.packets[index], family = batch.protocols[index].int32Value
            guard family == AF_INET || family == AF_INET6, (20...mtu).contains(packet.count) else {
                return Group(accepted: start..<index, next: index + 1, answer: nil)
            }
            guard active() == batch.handle else { return nil }
            if let answer = refuse(packet) {
                return Group(accepted: start..<index, next: index + 1, answer: answer.isEmpty ? nil : answer)
            }
        }
        return Group(accepted: start..<stop, next: stop, answer: nil)
    }

    private func forward(_ batch: Input, worker: Bool, pending: Group? = nil, sent: Int = 0) {
        let end = min(batch.packets.count, batch.protocols.count)
        var next = pending?.accepted.lowerBound ?? 0, ready = pending, total = sent
        while next < end {
            guard let group = ready ?? prepare(batch, from: next, until: end) else { return }
            ready = nil
            guard active() == batch.handle else { return }
            let deferAnswer = !worker && group.answer != nil
            let written = deferAnswer || group.accepted.isEmpty ? 0 : tryWrite(batch, group.accepted)
            // Neither a local write nor waiting for queue space belongs on
            // the system callback. The whole group is still uncommitted.
            if !worker && (deferAnswer || written == -2) {
                input.async { [total] in self.forward(batch, worker: true, pending: group, sent: total) }
                return
            }
            if written == -2 {
                for index in group.accepted {
                    guard active() == batch.handle else { return }
                    let n = batch.packets[index].withUnsafeBytes { raw in
                        wgWritePacketFlow(batch.handle, raw.bindMemory(to: UInt8.self).baseAddress, Int32(raw.count))
                    }
                    guard n >= 0 else { fail(.packetWrite); return }
                    total += Int(n)
                }
            } else {
                guard written >= 0 else { fail(.packetWrite); return }
                total += Int(written)
            }
            if let answer = group.answer {
                guard active() == batch.handle,
                      deliver(answer, batch.protocols[group.next - 1].int32Value, batch.handle) else { return }
            }
            next = group.next
        }
        if total > 0 { count(total, 0) }
        readNext()
    }

    /// The single call at the bottom is inside every packet's withUnsafeBytes
    /// scope. Nesting is bounded by limit, including for very large NE reads.
    private func tryWrite(_ batch: Input, _ range: Range<Int>) -> Int32 {
        withUnsafeTemporaryAllocation(of: iovec.self, capacity: Self.limit) { views in
            func borrow(_ index: Int) -> Int32 {
                if index == range.upperBound {
                    return wgTryWritePacketFlowBatch(batch.handle, views.baseAddress, Int32(range.count))
                }
                return batch.packets[index].withUnsafeBytes { raw in
                    views[index - range.lowerBound] = iovec(iov_base: UnsafeMutableRawPointer(mutating: raw.baseAddress),
                                                          iov_len: raw.count)
                    return borrow(index + 1)
                }
            }
            return borrow(range.lowerBound)
        }
    }

    private func writeLoop() {
        var buffer = [UInt8](repeating: 0, count: mtu)
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 8) { sizes in
            while let expected = active() {
                let packets = buffer.withUnsafeMutableBufferPointer {
                    wgReadPacketFlowBatch(expected, $0.baseAddress, Int32($0.count), sizes.baseAddress, Int32(sizes.count))
                }
                guard packets > 0, packets <= sizes.count else { fail(.packetRead); return }
                var offset = 0
                for index in 0..<Int(packets) {
                    let length = Int(sizes[index])
                    guard length >= 20, length <= mtu - offset else { fail(.packetRead); return }
                    guard active() == expected else { return }
                    let family = buffer[offset] >> 4 == 6 ? AF_INET6 : AF_INET
                    let packet = Data(buffer[offset..<(offset + length)])
                    guard deliver(packet, family, expected) else { return }
                    count(0, length)
                    offset += length
                }
            }
        }
    }
    /// Serializes this synchronous write with handle revocation. Late readPackets
    /// completions have no cancellation API; their tokens are discarded instead.
    private func deliver(_ packet: Data, _ family: Int32, _ expected: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard handle == expected else { return false }
        // A packet the system does not take is lost like on any other link.
        _ = flow.writePackets([packet], withProtocols: [NSNumber(value: family)])
        return true
    }
    private func takeHandle() -> Int32? {
        lock.lock(); defer { lock.unlock() }
        let old = handle; handle = nil; pendingRead = nil
        if old != nil { closing.enter() }
        return old
    }
    func close() {
        if let old = takeHandle() {
            wgTurnOffPacketFlow(old)
            closing.leave()
        }
        // Also join a failure-triggered shutdown that already claimed the handle.
        closing.wait()
    }
    private func fail(_ reason: SplitterPacketFlowError) {
        guard let old = takeHandle() else { return }
        // Never wait for the engine from inside one of its own packet callbacks.
        shutdown.async {
            wgTurnOffPacketFlow(old)
            self.closing.leave()
            self.failure(reason)
        }
    }
}
