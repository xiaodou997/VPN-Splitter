// SPDX-License-Identifier: MIT
import Foundation

/// Decides, for each observation window, whether the in-process kernel read may
/// stand alone (ADR-EX-INT-15). It is trusted only for kinds of rows that agreed
/// with netstat in this very process, because different processes can see
/// different rows. A window with a new kind, or five minutes after the last
/// agreement, is read both ways and netstat is used. A disagreement ends native
/// reading until the process restarts.
public final class ExternalRouteSource: @unchecked Sendable {
    public typealias Read = @Sendable () throws -> Set<ExternalRoute>
    /// Fixed words for the log. `unreadable` carries the reader's own reason word.
    public enum Event: Equatable, Sendable {
        case verified, mismatch, unreadable(String)
        public var word: String {
            switch self {
            case .verified: "verified"
            case .mismatch: "mismatch"
            case .unreadable(let reason): "unreadable reason=\(reason)"
            }
        }
    }

    static let recheck: TimeInterval = 300

    /// What decides how a row is decoded. Contains no address or name.
    struct Shape: Hashable, Sendable {
        enum Gateway: Hashable { case address, link, colon, dotted }
        enum Span: Hashable { case all, network, host }
        let flags: String
        let gateway: Gateway
        let span: Span
        let expired: Bool
        init(_ row: ExternalRoute) {
            flags = row.flags
            let text = row.gateway.utf8
            if text.starts(with: "link#".utf8) { gateway = .link }
            else if text.contains(58) { gateway = .colon }
            else { gateway = text.count(where: { $0 == 46 }) == 3 ? .address : .dotted }
            span = row.destination.prefixLength == 0 ? .all : row.destination.prefixLength == 32 ? .host : .network
            expired = row.isExpired
        }
    }

    /// One bracket of two reads. Only `confirm` makes its rows usable.
    public struct Window: Sendable {
        public let routes: Set<ExternalRoute>
        fileprivate let native: Set<ExternalRoute>?
        fileprivate let usesSystem: Bool
    }

    private struct State {
        var verified: Set<Shape> = []
        var checkedAt: TimeInterval?
        var resumeAt: TimeInterval = 0
        var rejected = false
    }

    private let native: Read?
    private let system: Read
    private let report: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var state = State()

    /// Without a native reader every window uses `system` twice, as before.
    public init(native: Read?, system: @escaping Read, report: @escaping @Sendable (Event) -> Void = { _ in }) {
        self.native = native; self.system = system; self.report = report
    }

    public func open(now: TimeInterval) throws -> Window {
        let current = lock.withLock { state }
        var first: Set<ExternalRoute>?
        if let native, !current.rejected, now >= current.resumeAt {
            do { first = try native() } catch { pause(now, error) }
        }
        if let first, let checked = current.checkedAt, now >= checked, now - checked < Self.recheck,
           first.allSatisfy({ current.verified.contains(Shape($0)) }) {
            return Window(routes: first, native: first, usesSystem: false)
        }
        return Window(routes: try system(), native: first, usesSystem: true)
    }

    /// Second read of the same source. Compares semantic rows, excluding
    /// countdowns and cloned neighbor cache rows (ADR-EX-INT-11).
    public func confirm(_ window: Window, now: TimeInterval) throws {
        guard window.usesSystem else {
            guard let native else { throw ExternalError.readFailed }
            var last: Set<ExternalRoute>?
            do { last = try native() } catch { pause(now, error) }
            // A row that only this reader cannot read must not end a session. Every
            // kind in the first read has agreed with netstat, so netstat can confirm it.
            return try Self.compare(window.routes, last ?? system())
        }
        let second = try system()
        try Self.compare(window.routes, second)
        guard let native, let first = window.native else { return }
        let last: Set<ExternalRoute>
        do { last = try native() } catch { return pause(now, error) }
        // Any change inside the bracket leaves the comparison undecided.
        guard window.routes == second, first == last else { return }
        let agreed = first == second
        lock.withLock {
            if agreed {
                state.verified.formUnion(first.map(Shape.init))
                state.checkedAt = now
            } else { state.rejected = true }
        }
        report(agreed ? .verified : .mismatch)
    }

    private static func compare(_ first: Set<ExternalRoute>, _ second: Set<ExternalRoute>) throws {
        guard ExternalRouteEpoch.rows(first) == ExternalRouteEpoch.rows(second) else { throw ExternalError.changedDuringRead }
    }

    private func pause(_ now: TimeInterval, _ error: any Error) {
        lock.withLock { state.resumeAt = now + Self.recheck }
        report(.unreadable((error as? any RawRepresentable)?.rawValue as? String ?? "other"))
    }
}
