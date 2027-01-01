// SPDX-License-Identifier: MIT
// The real listener runs with an in-memory channel and a counting owner.
// No Mach listener, identity checks, privileged operations or real leases.
import Foundation
import Synchronization

private func consoleUser(_ uid: uid_t) -> Bool { uid == 501 }
private protocol NSXPCListenerDelegate {}
private enum ExternalHelperXPC {}
private final class NSXPCListener {}
private final class NSXPCInterface { init(with: Any.Type) {} }
private final class NSXPCConnection: Sendable {
    let effectiveUserIdentifier: uid_t
    init(uid: uid_t = 501) { effectiveUserIdentifier = uid }
    private let invalidations = Mutex(0)
    var closed: Int { invalidations.withLock { $0 } }
    func invalidate() { invalidations.withLock { $0 += 1 } }
    func setCodeSigningRequirement(_ requirement: String) {}
    func resume() {}
    var exportedInterface: NSXPCInterface? { get { nil } set {} }
    private let object = Mutex<RouteEndpoint?>(nil)
    var exportedObject: RouteEndpoint? {
        get { object.withLock { $0 } }
        set { object.withLock { $0 = newValue } }
    }
    private let interrupted = Mutex<(@Sendable () -> Void)?>(nil)
    private let invalidated = Mutex<(@Sendable () -> Void)?>(nil)
    var interruptionHandler: (@Sendable () -> Void)? {
        get { interrupted.withLock { $0 } }
        set { interrupted.withLock { $0 = newValue } }
    }
    var invalidationHandler: (@Sendable () -> Void)? {
        get { invalidated.withLock { $0 } }
        set { invalidated.withLock { $0 = newValue } }
    }
}

private actor Owner {
    private(set) var checks = 0
    private(set) var stopped = false
    private var expired = false
    func expire() { expired = true }
    func tick(_ peer: RoutePeer) -> Bool {
        checks += 1
        return !expired && !peer.cancellation.isCancelled
    }
    func stop() { stopped = true }
}

private final class RouteEndpoint: Sendable {
    let peer: RoutePeer
    let owner = Owner()
    init(uid: uid_t) { peer = RoutePeer(uid: uid) }
}

#if !SERVICE
@main private enum TestListener {
    static func waitFor(_ condition: @Sendable () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !(await condition()) {
            precondition(ContinuousClock.now < limit)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func main() async throws {
        let delegate = RouteListener(requirement: "fixture")
        let listener = NSXPCListener()
        func accept(_ channel: NSXPCConnection) -> Bool {
            delegate.listener(listener, shouldAcceptNewConnection: channel)
        }
        let a = NSXPCConnection(), b = NSXPCConnection(), c = NSXPCConnection()
        precondition(!accept(NSXPCConnection(uid: 502)))
        let accepted = ContinuousClock.now
        precondition(accept(a) && !accept(b))
        let old = a.exportedObject!
        // Silent peers still need checks, even before sending a first message.
        try await waitFor { await old.owner.checks >= 2 }
        precondition(ContinuousClock.now - accepted >= .milliseconds(950))
        precondition(a.invalidationHandler != nil)
        a.interruptionHandler?()
        try await waitFor { a.closed == 1 }
        let stopped = await old.owner.stopped
        precondition(stopped && old.peer.cancellation.isCancelled)
        let count = await old.owner.checks
        precondition(accept(b))
        a.invalidationHandler?() // Late notification from a previous connection.
        let next = b.exportedObject!
        try await waitFor { await next.owner.checks >= 2 }
        let final = await old.owner.checks
        precondition(final == count && a.closed == 1 && b.closed == 0)
        await next.owner.expire()
        try await waitFor { b.closed == 1 }
        let ended = await next.owner.stopped
        precondition(ended && next.peer.cancellation.isCancelled && accept(c))
        await delegate.shutdown()
        let done = await c.exportedObject!.owner.stopped
        precondition(done && c.closed == 1 && !accept(NSXPCConnection()))
    }
}
#endif
