// SPDX-License-Identifier: MIT
import Foundation

/// Explicit intent in the authenticated envelope. Legacy v1 messages are check-only.
public enum ManagedDeliveryPurpose: String, Sendable { case check, run }

/// Bytes of the packets that programs exchanged through the tunnel since the start.
public struct ManagedTraffic: Equatable, Sendable {
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public init(sent: UInt64 = 0, received: UInt64 = 0) { self.sent = sent; self.received = received }
}

/// What a running connection tells the app, without any name or address (ADR-MG-INFO-01):
/// whether the server has answered, its place in the list of the file where the run knows it,
/// the traffic, and one byte for each website in the order of the list. The app and its
/// extension always come from the same build, so there is one form of it.
public struct ManagedRunReport: Equatable, Sendable {
    public var answered: Bool
    public var server: Int?
    public var traffic: ManagedTraffic
    public var sites: [ManagedSiteState]
    public init(answered: Bool = false, server: Int? = nil, traffic: ManagedTraffic = .init(), sites: [ManagedSiteState] = []) {
        self.answered = answered; self.server = server; self.traffic = traffic; self.sites = sites
    }

    private static let head = 18
    var data: Data {
        func bytes(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.bigEndian, Array.init) }
        return Data([answered ? 1 : 0, server.map { UInt8(clamping: $0 + 1) } ?? 0] + bytes(traffic.sent) + bytes(traffic.received) + sites.map(\.byte))
    }
    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.head, bytes[0] <= 1 else { throw ManagedTransferError.invalidMessage }
        func number(_ start: Int) -> UInt64 { bytes[start..<start + 8].reduce(0) { $0 << 8 | UInt64($1) } }
        self.init(answered: bytes[0] == 1, server: bytes[1] == 0 ? nil : Int(bytes[1]) - 1,
                  traffic: .init(sent: number(2), received: number(10)), sites: bytes.dropFirst(Self.head).map(ManagedSiteState.init))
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
    public func recordServer(_ place: Int?) {
        lock.lock(); defer { lock.unlock() }
        if valid { report.server = place }
    }
    /// Called for every batch of packets, from the queues that carry them.
    public func count(sent: Int, received: Int) {
        lock.lock(); defer { lock.unlock() }
        report.traffic.sent &+= UInt64(sent); report.traffic.received &+= UInt64(received)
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
