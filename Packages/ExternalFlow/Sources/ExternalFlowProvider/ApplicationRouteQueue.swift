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
    private var refusals: [UInt32: ContinuousClock.Instant] = [:]
    /// Always held by the session, so it counts toward the service limit of 192
    /// addresses even when no flow uses it.
    private static let handshake: UInt32 = 0xdf050505
    static let capacity = 191
    /// Addresses that wait for the service. It gives out 8 at a time.
    static let waitingLimit = 128
    /// From here on quiet connections give their address back.
    static let pressure = 160

    /// No address became free in time. Not evidence about the direct path.
    struct Busy: Error {}
    /// The service cannot give this address a direct route. Ends only the flow that
    /// needs it, and says nothing about the direct path (ADR-EX-FLOW-16).
    struct Refused: Error {}
    /// Until then a flow for the same address ends at once instead of asking again.
    private static let memory: Duration = .seconds(60)

    /// Counts addresses that live flows use or wait for, not idle ones. Starts
    /// early enough to reclaim quiet connections before a new flow gives up.
    var underPressure: Bool { lock.withLock { owners.count >= Self.pressure } }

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

    func advance(granted: [UInt32], refused: [UInt32] = [], now: ContinuousClock.Instant = .now) throws -> Update {
        let (update, ready, ended, previous) = try lock.withLock {
            guard !closed, granted == (refused.isEmpty ? issued : issued.filter { !refused.contains($0) }),
                  granted.count + refused.count == issued.count else { throw ApplicationFlowError.wrongOrder }
            approved.formUnion(granted)
            refusals = refusals.filter { now - $0.value < Self.memory }
            for address in refused {
                refusals[address] = now
                owners[address] = nil
                idle[address] = nil
            }
            var ready = [CheckedContinuation<Void, any Error>]()
            var ended = [CheckedContinuation<Void, any Error>]()
            if !issued.isEmpty {
                var completed = [UUID]()
                for (id, waiter) in waiters {
                    if approved.contains(waiter.address) { ready.append(waiter.continuation) }
                    else if refused.contains(waiter.address) { ended.append(waiter.continuation) }
                    else { continue }
                    completed.append(id)
                }
                for id in completed { waiters[id] = nil }
            }
            defer { held = nil }
            return (collect(now: now), ready, ended, held?.answer)
        }
        for flow in ready { flow.resume() }
        for flow in ended { flow.resume(throwing: Refused()) }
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
        let room = Self.capacity - approved.count + (approved.contains(Self.handshake) ? 1 : 0)
        let count = min(8, pending.count, room)
        issued = Array(pending.prefix(count))
        pending.removeFirst(count)
        // The handshake doesn't consume a slot. If it was in the prefix we
        // can take one more host. At capacity it alone can skip the queue.
        if issued.count < 8, !pending.isEmpty {
            if issued.contains(Self.handshake) { issued.append(pending.removeFirst()) }
            else if let i = pending.firstIndex(of: Self.handshake) { issued.append(pending.remove(at: i)) }
        }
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

    func submit(_ address: UInt32, flow: UUID? = nil, now: ContinuousClock.Instant = .now) throws -> Bool {
        let (granted, added) = try lock.withLock {
            guard !closed else { throw ApplicationFlowError.expired }
            if let last = refusals[address] {
                guard now - last >= Self.memory else { throw Refused() }
                // acquire() must only see a refusal that arrived after this submission.
                refusals[address] = nil
            }
            let known = approved.contains(address) || issued.contains(address) || pending.contains(address)
            guard known || pending.count + issued.count < Self.waitingLimit else { throw Busy() }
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

    static func address(of endpoint: NWEndpoint) -> UInt32? {
        guard case .hostPort(.ipv4(let ip), _) = endpoint else { return nil }
        return ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    func require(_ endpoint: NWEndpoint, flow: UUID, within limit: Duration = .seconds(6)) async throws {
        guard case .hostPort(_, let port) = endpoint, let raw = Self.address(of: endpoint),
              port.rawValue != 53, port.rawValue != 0 else { throw ApplicationFlowError.invalid }
        let address = PolicyCore.IPv4Address(rawValue: raw)
        // No privilege request for local destinations. Non-routable and
        // fake-IP destinations must never acquire a public route.
        switch ExternalPlanner.applicationHost(address) {
        case .unroutable: throw ApplicationFlowError.unavailable
        case .nonPublic: return
        case .publicHost: try await acquire(raw, flow: flow, within: limit)
        }
    }

    /// False for a region that this address gets no direct route for, or not soon. Then the
    /// connection goes on through the VPN, which is where it would be without the list. A selected
    /// application asked for the direct path alone, so its connection ends instead.
    func gives(_ endpoint: NWEndpoint, flow: UUID, region: Bool) async throws -> Bool {
        guard region else { try await require(endpoint, flow: flow); return true }
        do { try await require(endpoint, flow: flow, within: .milliseconds(1_500)); return true }
        catch is Busy { return false } catch is Refused { return false }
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
                        if refusals[address] != nil { return .failure(Refused()) } // Since `submit`.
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
