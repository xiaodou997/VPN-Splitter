// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import ExternalFlowWire
import ExternalCore
import PolicyCore

/// One per verified session. Only a direct grant reaches this queue. An
/// acknowledgement is valid for exactly the last issued, ordered batch.
final class ApplicationRouteQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt32] = []
    private var issued: [UInt32] = []
    private var approved: Set<UInt32> = []
    private var closed = false
    private var owners: [UInt32: Set<UUID>] = [:]
    private var idle: [UInt32: ContinuousClock.Instant] = [:]
    private static let handshake: UInt32 = 0xdf050505

    struct Update {
        var requested: [UInt32] = []
        var released: [UInt32] = []
    }

    /// A UDP flow can hold several addresses. Shared addresses must survive
    /// until the last TCP or UDP user has closed.
    func finished(_ flow: UUID, now: ContinuousClock.Instant = .now) {
        lock.withLock {
            for address in Array(owners.keys) where owners[address]?.remove(flow) != nil && owners[address]?.isEmpty == true {
                owners[address] = nil
                if pending.contains(address) {
                    pending.removeAll { $0 == address }
                } else if address != Self.handshake {
                    idle[address] = now
                }
            }
        }
    }

    func stop() { lock.withLock { closed = true } }

    func advance(granted: [UInt32], now: ContinuousClock.Instant = .now) throws -> Update {
        try lock.withLock {
            guard !closed, granted == issued else { throw ApplicationFlowError.wrongOrder }
            approved.formUnion(granted)
            let pressure = approved.count + pending.count >= 47
            let candidates = idle.filter { approved.contains($0.key) && (pressure || now - $0.value >= .seconds(15)) }
            let retired = candidates.sorted { $0.value < $1.value }.prefix(8).map(\.key)
            for address in retired {
                approved.remove(address)
                idle.removeValue(forKey: address)
            }
            // The caller completes withdrawals before returning any grants.
            // A new flow for a retired address must re-enter the queue.
            let room = 47 - approved.subtracting([Self.handshake]).count
            issued = Array(pending.prefix(min(8, max(1, room))))
            pending.removeFirst(issued.count)
            return Update(requested: issued, released: retired)
        }
    }

    func submit(_ address: UInt32, flow: UUID? = nil) throws -> Bool {
        try lock.withLock {
            guard !closed else { throw ApplicationFlowError.expired }
            if let flow {
                owners[address, default: []].insert(flow)
                idle[address] = nil
            }
            if approved.contains(address) { return true }
            if !issued.contains(address), !pending.contains(address) {
                guard pending.count + issued.count < 64 else {
                    closed = true
                    throw ApplicationFlowError.unavailable
                }
                pending.append(address)
            }
            return false
        }
    }

    func require(_ endpoint: NWEndpoint, flow: UUID) async throws {
        guard case .hostPort(.ipv4(let ip), let port) = endpoint, port.rawValue != 53, port.rawValue != 0 else {
            throw ApplicationFlowError.invalid
        }
        let raw = ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let address = PolicyCore.IPv4Address(rawValue: raw)
        // No privilege request for local destinations. Non-routable and
        // fake-IP destinations must never acquire a public route.
        guard !ExternalPlanner.isUnroutableForDirect(address) else { throw ApplicationFlowError.unavailable }
        guard ExternalPlanner.publicApplicationHost(address) else { return }
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if try submit(raw, flow: flow) { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ApplicationFlowError.unavailable
    }
}
#endif
