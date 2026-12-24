// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import ExternalFlowWire
import ExternalCore
import PolicyCore

/// One per verified session. Only a direct grant reaches this queue. An
/// acknowledgement is valid for exactly the last issued, ordered batch. A full
/// table delays or refuses only the flow that needs a new address; it never
/// ends the session or takes an address from a flow in use (ADR-EX-FLOW-12).
/// Nothing here polls: a flow sleeps until its address is granted, and the
/// app's pending message is answered when there is something to do (ADR-EX-FLOW-14).
final class ApplicationRouteQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt32] = []
    private var issued: [UInt32] = []
    private var approved: Set<UInt32> = []
    private var closed = false
    private struct Waiter {
        let address: UInt32
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var waiters: [UUID: Waiter] = [:]
    private var held: (id: UUID, answer: @Sendable (Update?) -> Void)?
    private var owners: [UInt32: Set<UUID>] = [:]
    private var idle: [UInt32: ContinuousClock.Instant] = [:]
    /// Always held by the session, so it counts toward the service limit of 48
    /// addresses even when no flow uses it.
    private static let handshake: UInt32 = 0xdf050505
    private static let capacity = 47

    /// No address became free in time. Not evidence about the direct path.
    struct Busy: Error {}

    /// Counts addresses that live flows use or wait for, not idle ones. Starts
    /// early enough to reclaim quiet connections before a new flow gives up.
    var underPressure: Bool { lock.withLock { owners.count >= 40 } }

    struct Update {
        var requested: [UInt32] = []
        var released: [UInt32] = []
        var isEmpty: Bool { requested.isEmpty && released.isEmpty }
    }

    /// `flow` is a TCP flow or one endpoint of a UDP flow. Shared addresses must
    /// survive until the last user has closed.
    func finished(_ flow: UUID, address only: UInt32? = nil, now: ContinuousClock.Instant = .now) {
        let waiting = lock.withLock {
            for address in only.map({ [$0] }) ?? Array(owners.keys)
            where owners[address]?.remove(flow) != nil && owners[address]?.isEmpty == true {
                owners[address] = nil
                if pending.contains(address) {
                    pending.removeAll { $0 == address }
                } else if address != Self.handshake {
                    idle[address] = now
                }
            }
            return !pending.isEmpty
        }
        // A quiet address may be what a waiting flow needs.
        if waiting { signal(now: now) }
    }

    func stop() {
        let (flows, message) = lock.withLock {
            closed = true
            defer { waiters = [:]; held = nil }
            return (waiters.values.map(\.continuation), held?.answer)
        }
        for flow in flows { flow.resume(throwing: ApplicationFlowError.expired) }
        message?(nil)
    }

    func advance(granted: [UInt32], now: ContinuousClock.Instant = .now) throws -> Update {
        let (update, ready, previous) = try lock.withLock {
            guard !closed, granted == issued else { throw ApplicationFlowError.wrongOrder }
            approved.formUnion(granted)
            let ready = waiters.filter { approved.contains($0.value.address) }
            for id in ready.keys { waiters[id] = nil }
            defer { held = nil }
            return (collect(now: now), ready.values.map(\.continuation), held?.answer)
        }
        for flow in ready { flow.resume() }
        previous?(nil) // The app sends one message at a time and has given this one up.
        return update
    }

    /// Requires the lock and no unacknowledged batch.
    private func collect(now: ContinuousClock.Instant) -> Update {
        let pressure = approved.count + pending.count >= Self.capacity
        let candidates = idle.filter { approved.contains($0.key) && (pressure || now - $0.value >= .seconds(15)) }
        let retired = candidates.sorted { $0.value < $1.value }.prefix(8).map(\.key)
        for address in retired {
            approved.remove(address)
            idle.removeValue(forKey: address)
        }
        // The caller completes withdrawals before returning any grants.
        // A new flow for a retired address must re-enter the queue.
        var room = Self.capacity - approved.subtracting([Self.handshake]).count
        issued = []
        for address in pending where issued.count < 8 {
            if address != Self.handshake {
                guard room > 0 else { continue }
                room -= 1
            }
            issued.append(address)
        }
        pending.removeAll(where: issued.contains)
        return Update(requested: issued, released: retired)
    }

    /// Keep the message that `advance` had nothing for. It is answered once: when
    /// an address is needed, on `wake`, on `stop` (nil) or after `limit`.
    func hold(for limit: Duration, _ answer: @escaping @Sendable (Update?) -> Void) {
        let id = UUID()
        let stopped = lock.withLock {
            if !closed { held = (id, answer) }
            return closed
        }
        if stopped { answer(nil); return }
        signal() // Whatever came in since `advance`.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit.seconds) { [weak self] in
            self?.wake(only: id)
        }
    }

    /// Answer the held message now, even with nothing to do.
    func wake(only id: UUID? = nil) { signal(always: true, only: id) }

    private func signal(always: Bool = false, only id: UUID? = nil, now: ContinuousClock.Instant = .now) {
        let ready: (@Sendable (Update?) -> Void, Update)? = lock.withLock {
            guard !closed, let held, id == nil || held.id == id else { return nil }
            let update = collect(now: now)
            guard always || !update.isEmpty else { return nil }
            self.held = nil
            return (held.answer, update)
        }
        if let (answer, update) = ready { answer(update) }
    }

    func submit(_ address: UInt32, flow: UUID? = nil) throws -> Bool {
        let (granted, added) = try lock.withLock {
            guard !closed else { throw ApplicationFlowError.expired }
            let known = approved.contains(address) || issued.contains(address) || pending.contains(address)
            guard known || pending.count + issued.count < 64 else { throw Busy() }
            if let flow {
                owners[address, default: []].insert(flow)
                idle[address] = nil
            }
            if !known { pending.append(address) }
            return (approved.contains(address), !known)
        }
        if added { signal() }
        return granted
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
        try await acquire(raw, flow: flow)
    }

    /// Throws `Busy` when no address is free within the limit. The flow then no
    /// longer holds or waits for the address; its other addresses stay.
    func acquire(_ address: UInt32, flow: UUID, within limit: Duration = .seconds(6)) async throws {
        try Task.checkCancellation()
        if try submit(address, flow: flow) { return }
        let id = UUID()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let result: Result<Void, any Error>? = lock.withLock {
                        // Cancellation that came earlier found nothing to end.
                        if Task.isCancelled { return .failure(CancellationError()) }
                        if closed { return .failure(ApplicationFlowError.expired) }
                        if approved.contains(address) { return .success(()) }
                        waiters[id] = Waiter(address: address, continuation: continuation)
                        return nil
                    }
                    if let result { continuation.resume(with: result); return }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit.seconds) { [weak self] in
                        self?.end(id, Busy())
                    }
                }
            } onCancel: { end(id, CancellationError()) }
        } catch let error as Busy {
            finished(flow, address: address)
            throw error
        }
    }

    private func end(_ id: UUID, _ error: any Error) {
        lock.withLock { waiters.removeValue(forKey: id) }?.continuation.resume(throwing: error)
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
#endif
