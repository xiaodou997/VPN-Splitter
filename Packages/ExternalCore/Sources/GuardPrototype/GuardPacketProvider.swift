// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation
import Network
import NetworkExtension
import Synchronization

/// Only read the fixed fields needed to enforce egress. No payload copies or logs.
struct GuardPacket {
    enum Frame { case other, invalid, ip(UInt32?, UInt32?) }
    static func portKey(_ proto: Int32, _ port: UInt16) -> UInt32? {
        guard port != 0, proto == 6 || proto == 17 else { return nil }
        return UInt32(proto) << 16 | UInt32(port)
    }

    static func parse(_ bytes: UnsafeRawBufferPointer, ethernet: Bool) -> Frame {
        func word(_ i: Int) -> UInt16 { UInt16(bytes[i]) << 8 | UInt16(bytes[i+1]) }
        var start = 0
        if ethernet {
            guard bytes.count >= 14 else { return .invalid }
            start = 14
            var type = word(12)
            for _ in 0..<2 where type == 0x8100 || type == 0x88a8 {
                guard bytes.count >= start + 4 else { return .invalid }
                type = word(start + 2)
                start += 4
            }
            if type == 0x0806 { return .other } // ARP
            guard bytes.count > start, (type == 0x0800 && bytes[start] >> 4 == 4) ||
                    (type == 0x86dd && bytes[start] >> 4 == 6) else { return .invalid }
        }
        guard bytes.count > start else { return .invalid }
        switch bytes[start] >> 4 {
        case 4:
            let header = Int(bytes[start] & 15) * 4
            guard header >= 20, bytes.count >= start + header else { return .invalid }
            let size = Int(word(start + 2))
            guard size >= header, size <= bytes.count - start else { return .invalid }
            let target = UInt32(word(start + 16)) << 16 | UInt32(word(start + 18))
            let proto = Int32(bytes[start + 9])
            guard proto == 6 || proto == 17 else { return .ip(target, 0) }
            guard word(start + 6) & 0x3fff == 0, size >= header + 4 else { return .ip(target, nil) }
            return .ip(target, portKey(proto, word(start + header)))
        case 6:
            guard bytes.count >= start + 40 else { return .invalid }
            let proto = Int32(bytes[start + 6])
            if proto == 58 { return .ip(nil, 0) } // neighbour discovery
            guard bytes.count >= start + 44 else { return .ip(nil, nil) }
            return .ip(nil, portKey(proto, word(start + 40)))
        default: return .invalid
        }
    }
}

public final class GuardGate: Sendable {
    public static let shared = GuardGate()
    struct Policy: Sendable {
        let id: UUID
        let owner: UInt32
        let filter: DisconnectedFilter
        let bytes: Data
    }
    struct State {
        var socket: UUID?
        var packet: UUID?
        var policy: Policy?
        var lease: GuardLease?
        var sequence: UInt64 = 0
        // Never forget a protected UDP socket just because it went idle.
        var ports = Set<UInt32>()
        var ready: Bool { socket != nil && packet != nil }
        mutating func install(_ config: GuardConfiguration, socket isSocket: Bool, instance: UUID) throws {
            if let policy, policy.id == config.generation {
                guard policy.owner == config.owner, policy.bytes == config.snapshot else { throw ExternalProfileError.invalidRules }
            } else {
                let filter = try DisconnectedFilter(config.snapshot)
                guard !filter.ambiguousPacketOrder else { throw ExternalProfileError.invalidRules }
                policy = Policy(id: config.generation, owner: config.owner, filter: filter, bytes: config.snapshot)
                socket = nil; packet = nil; sequence = 0
            }
            lease = nil
            if isSocket { socket = instance } else { packet = instance }
        }
        mutating func renew(_ value: GuardLease, uid: UInt32, now: UInt64) -> Bool {
            guard ready, let policy, policy.owner == uid, policy.id == value.generation,
                  value.sequence > sequence, value.valid(at: now) else { return false }
            sequence = value.sequence
            lease = value
            return true
        }
        func permits(_ frame: GuardPacket.Frame, interface: String, index: UInt32, now: UInt64) -> Bool {
            guard let policy else { return false }
            switch frame {
            case .other: return true
            case .invalid: return false
            case .ip(let address, let port):
                let selected = address.map(policy.filter.protectsAddress) == true
                let tracked = port.map { ports.contains($0) } ?? (policy.filter.needsSource || !ports.isEmpty)
                if !selected && !tracked { return true }
                guard ready, let lease, lease.valid(at: now), lease.interface == interface,
                      lease.index == index, address != nil else { return false }
                return true
            }
        }
    }
    private let state = Mutex(State())
    func start(_ configuration: NEFilterProviderConfiguration, socket: Bool, instance: UUID,
               completion: @escaping (Error?) -> Void) {
        do {
            guard let bytes = configuration.vendorConfiguration?[GuardConfiguration.key] as? Data else {
                throw ExternalProfileError.invalidDocument
            }
            let config = try GuardConfiguration.decode(bytes)
            try state.withLock { try $0.install(config, socket: socket, instance: instance) }
            completion(nil)
        } catch { completion(ExternalProfileError.invalidDocument) }
    }
    func stop(socket: Bool, instance: UUID) {
        state.withLock { s in
            guard (socket ? s.socket : s.packet) == instance else { return }
            if socket { s.socket = nil } else { s.packet = nil }
            s.lease = nil
            if s.socket == nil && s.packet == nil { s.policy = nil }
        }
    }
    func socketPolicy(_ id: UUID) -> Policy? { state.withLock { $0.socket == id ? $0.policy : nil } }
    public func exchange(_ data: Data, uid: UInt32) -> Data? {
        guard data.count <= 512, let request = try? JSONDecoder().decode(GuardLease.self, from: data) else { return nil }
        if let name = request.interface, if_nametoindex(name) != request.index { return nil }
        return state.withLock { $0.renew(request, uid: uid, now: GuardLease.now) ? data : nil }
    }
    func admit(_ id: UUID, proto: Int32, port: UInt16?) -> Bool {
        state.withLock { s in
            guard s.ready, let policy = s.policy, policy.id == id,
                  let lease = s.lease, lease.interface != nil, lease.valid(at: GuardLease.now) else { return false }
            if policy.filter.needsSource {
                guard let port, let key = GuardPacket.portKey(proto, port) else { return false }
                s.ports.insert(key)
            }
            return true
        }
    }
    func permit(_ instance: UUID, frame: GuardPacket.Frame, on interface: NWInterface) -> Bool {
        state.withLock { s in
            s.packet == instance && s.permits(frame, interface: interface.name, index: UInt32(clamping: interface.index), now: GuardLease.now)
        }
    }
}

public final class GuardPacketProvider: NEFilterPacketProvider {
    private let instance = UUID()
    public override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        handler = { [instance] _, interface, direction, bytes in
            if direction == .inbound { return .allow }
            guard direction == .outbound else { return .drop }
            // Some links present IP directly. Never use an ambiguous parse
            // to waive a restriction that applies to the other interpretation.
            let raw = GuardPacket.parse(bytes, ethernet: false)
            let link = GuardPacket.parse(bytes, ethernet: true)
            let gate = GuardGate.shared
            switch (raw, link) {
            case (.invalid, _): return gate.permit(instance, frame: link, on: interface) ? .allow : .drop
            case (_, .invalid): return gate.permit(instance, frame: raw, on: interface) ? .allow : .drop
            default:
                return gate.permit(instance, frame: raw, on: interface) &&
                    gate.permit(instance, frame: link, on: interface) ? .allow : .drop
            }
        }
        GuardGate.shared.start(filterConfiguration, socket: false, instance: instance, completion: completionHandler)
    }
    public override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        GuardGate.shared.stop(socket: false, instance: instance)
        completionHandler()
    }
}
#endif
