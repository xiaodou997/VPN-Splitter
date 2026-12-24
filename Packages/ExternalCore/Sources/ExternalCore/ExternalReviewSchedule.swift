// SPDX-License-Identifier: MIT

/// Counts changes that may concern a snapshot. A higher count only asks for a new
/// capture; the event itself is never evidence and never authorizes anything.
public protocol ExternalChangeCounting: AnyObject, Sendable {
    /// Nil while changes cannot be observed. Callers then fall back to a timer.
    var count: UInt64? { get }
    func start()
    func stop()
}

/// When to repeat a full, read-only capture. A change is reviewed at the next
/// opportunity, without a change the capture is repeated every `rest`, and without
/// a change source it runs every `interval`, as before ADR-EX-INT-17.
public struct ExternalReviewSchedule: Sendable {
    private let interval: Duration
    private let rest: Duration
    private var last: (at: ContinuousClock.Instant, count: UInt64?)?

    public init(interval: Duration, rest: Duration = .seconds(15)) {
        self.interval = interval
        self.rest = rest
    }

    public func due(at now: ContinuousClock.Instant, count: UInt64?) -> Bool {
        guard let last else { return true }
        let elapsed = now - last.at
        // The continuous clock also moves during sleep, so a wake is a long rest.
        guard elapsed >= interval else { return false }
        guard let count, let seen = last.count else { return true }
        return count != seen || elapsed >= rest
    }

    /// `count` must be read before the capture starts. A change during the capture
    /// then still counts as new.
    public mutating func reviewed(at now: ContinuousClock.Instant, count: UInt64?) { last = (now, count) }
}
