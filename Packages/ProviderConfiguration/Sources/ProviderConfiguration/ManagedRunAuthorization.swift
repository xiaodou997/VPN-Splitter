// SPDX-License-Identifier: MIT
import Foundation

/// Explicit intent in the authenticated envelope. Legacy v1 messages are check-only.
public enum ManagedDeliveryPurpose: String, Sendable { case check, run }

/// What a running connection tells the app: whether the server has answered, and how each
/// website of the list is doing. One byte each, in the order of the list.
public struct ManagedRunReport: Equatable, Sendable {
    public var answered = false
    public var sites: [ManagedSiteState] = []
    public init(answered: Bool = false, sites: [ManagedSiteState] = []) { self.answered = answered; self.sites = sites }

    var data: Data { Data([answered ? 1 : 0] + sites.map(\.byte)) }
    init(_ data: Data) throws {
        guard let first = data.first, first <= 1 else { throw ManagedTransferError.invalidMessage }
        self.init(answered: first == 1, sites: data.dropFirst().map(ManagedSiteState.init))
    }
}

/// Process-local runtime permission derived from a consumed authenticated connection.
/// Not a serializable token, identity proof, or secret. Closing the XPC channel revokes
/// isCurrent immediately, even before the actor processes its invalidation notification.
public final class ManagedRunAuthorization: @unchecked Sendable,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let lock = NSLock()
    private var valid = true
    private var report = ManagedRunReport()
    private var onEnd: (@Sendable () -> Void)?
    public func recordHandshake() {
        lock.lock(); defer { lock.unlock() }
        if valid { report.answered = true }
    }
    public func recordSites(_ sites: [ManagedSiteState]) {
        lock.lock(); defer { lock.unlock() }
        if valid { report.sites = sites }
    }
    var current: ManagedRunReport {
        lock.lock(); defer { lock.unlock() }
        return valid ? report : .init()
    }
    private let connectionIsLive: @Sendable () -> Bool
    init(connectionIsLive: @escaping @Sendable () -> Bool) { self.connectionIsLive = connectionIsLive }
    public func isCurrent() -> Bool {
        lock.lock(); let permitted = valid; lock.unlock()
        return permitted && connectionIsLive()
    }
    public func invalidate() {
        lock.lock()
        valid = false
        let ended = onEnd; onEnd = nil
        lock.unlock()
        ended?()
    }
    /// Called once, when the app closed its channel or quit. At once if that was before.
    public func whenEnded(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        let now = !valid
        if !now { onEnd = action }
        lock.unlock()
        if now { action() }
    }
    public var description: String { "ManagedRunAuthorization(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}
