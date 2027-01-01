// SPDX-License-Identifier: MIT
import Foundation

/// One byte-stream side of a relayed TCP flow. Implementations must be
/// cancellation-safe: after `close()` every pending and future read fails or
/// returns EOF. No payload may be logged or persisted by implementations.
public protocol ExternalFlowPipe: Sendable {
    /// Returns nil on clean EOF.
    func readChunk(maxBytes: Int) async throws -> Data?
    func writeChunk(_ data: Data) async throws
    /// Best-effort half-close of the write direction; the read side stays open.
    func closeWrite() async
    func close() async
}

public enum ExternalFlowRelayOutcome: String, Sendable, Equatable {
    case completed, failed, cancelled
}

public struct ExternalFlowRelayLimits: Sendable, Equatable {
    public var maxConcurrent: Int
    public var chunkBytes: Int
    /// UDP: normal end of a quiet flow. TCP: bound for a half-closed
    /// connection, and the minimum quiet time before an open one may be
    /// reclaimed under pressure (ADR-EX-FLOW-12).
    public var idleTimeout: TimeInterval
    /// A browser alone may keep 256 TCP connections open, and UDP flows beside them
    /// (ADR-EX-FLOW-17).
    public static let `default` = Self(maxConcurrent: 512, chunkBytes: 65_536, idleTimeout: 75)
    public init(maxConcurrent: Int, chunkBytes: Int, idleTimeout: TimeInterval) {
        self.maxConcurrent = maxConcurrent
        self.chunkBytes = chunkBytes
        self.idleTimeout = idleTimeout
    }
}

/// Tells the owner that data from the network reached the app: for the first
/// time at once, then at most every five seconds while more arrives. A long
/// transfer stays visible to the path health without a callback per chunk.
struct ExternalFlowResponseNotice {
    static let interval: Duration = .seconds(5)
    private let notify: (@Sendable (ContinuousClock.Instant) -> Void)?
    private var last: ContinuousClock.Instant?

    init(_ notify: (@Sendable (ContinuousClock.Instant) -> Void)?) { self.notify = notify }

    mutating func delivered(at now: ContinuousClock.Instant) {
        guard let notify else { return }
        if let last, now - last < Self.interval { return }
        last = now
        notify(now)
    }
}

/// Bidirectional byte copy between two pipes. On any read/write error both
/// sides are closed; on one side's EOF the other side's write is half-closed.
/// The relay finishes only when both directions end (or an error/cancel/timeout
/// closes everything first). A quiet connection that is open in both directions
/// has no time limit; its transport reports a dead peer. It gives up its slot
/// only while `underPressure` says that new connections run out of room.
public actor ExternalFlowRelay {
    private let local: any ExternalFlowPipe
    private let remote: any ExternalFlowPipe
    private let limits: ExternalFlowRelayLimits
    private var lastActivity: ContinuousClock.Instant
    private var cancelRequested = false
    private var closeStarted = false
    private var halfClosed = false
    private let underPressure: @Sendable () async -> Bool
    private var response: ExternalFlowResponseNotice

    public init(local: any ExternalFlowPipe, remote: any ExternalFlowPipe,
                limits: ExternalFlowRelayLimits = .default,
                underPressure: @escaping @Sendable () async -> Bool = { false },
                onResponse: (@Sendable (ContinuousClock.Instant) -> Void)? = nil) {
        self.response = ExternalFlowResponseNotice(onResponse)
        self.underPressure = underPressure
        self.local = local
        self.remote = remote
        self.limits = limits
        self.lastActivity = .now
    }

    private enum StageResult: Sendable {
        case direction(Bool)
        case watchdog(Bool)
    }

    public func run() async -> ExternalFlowRelayOutcome {
        let healthy = await withTaskGroup(of: StageResult.self, returning: Bool.self) { group in
            group.addTask { await .direction(self.copy(from: self.local, to: self.remote)) }
            group.addTask { await .direction(self.copy(from: self.remote, to: self.local, inbound: true)) }
            group.addTask { await .watchdog(self.watchdog()) }
            var healthy = true
            var directions = 0
            for await result in group {
                switch result {
                case .direction(let directionHealthy):
                    directions += 1
                    if !directionHealthy { healthy = false }
                case .watchdog(let watchdogHealthy):
                    if !watchdogHealthy { healthy = false }
                }
                if directions == 2 || !healthy || cancelRequested || Task.isCancelled {
                    group.cancelAll()
                    // NE/NW completions may need close() before the other copy
                    // can return. Waiting for the group first can deadlock.
                    await closePipes()
                    break
                }
            }
            return healthy
        }
        if cancelRequested || Task.isCancelled { return .cancelled }
        return healthy ? .completed : .failed
    }

    /// Unblocks in-flight reads by closing both pipes; `run()` then returns
    /// `.cancelled`. Safe to call more than once.
    public func cancel() async {
        cancelRequested = true
        await closePipes()
    }

    private func closePipes() async {
        guard !closeStarted else { return }
        closeStarted = true
        await local.close()
        await remote.close()
    }

    private func noteActivity() { lastActivity = .now }
    private var quiet: Bool { ContinuousClock.now - lastActivity >= .seconds(limits.idleTimeout) }

    /// true = direction ended cleanly (EOF), false = error, cancel or timeout.
    private func copy(from source: any ExternalFlowPipe, to sink: any ExternalFlowPipe, inbound: Bool = false) async -> Bool {
        do {
            while true {
                try Task.checkCancellation()
                if cancelRequested { return false }
                guard let chunk = try await source.readChunk(maxBytes: limits.chunkBytes) else {
                    guard !closeStarted, !Task.isCancelled else { return false }
                    halfClosed = true
                    noteActivity()
                    await sink.closeWrite()
                    return true
                }
                guard !closeStarted else { return false }
                noteActivity()
                try Task.checkCancellation()
                try await sink.writeChunk(chunk)
                noteActivity()
                if inbound, !chunk.isEmpty { response.delivered(at: lastActivity) }
            }
        } catch {
            return false
        }
    }

    /// true = cancelled as part of normal teardown, or reclaimed (reported as
    /// `.cancelled`); false = a half-closed connection stayed idle.
    private func watchdog() async -> Bool {
        let interval = max(0.05, min(5, limits.idleTimeout / 2))
        while !Task.isCancelled && !cancelRequested {
            try? await Task.sleep(for: .seconds(interval))
            if Task.isCancelled || cancelRequested { return true }
            guard quiet else { continue }
            if halfClosed { return false }
            if await underPressure(), quiet, !closeStarted {
                cancelRequested = true
                return true
            }
        }
        return true
    }
}

/// Bounded registry: at most `limits.maxConcurrent` live relays; excess refused.
public actor ExternalFlowRelayRegistry {
    public enum AdmitError: String, Error, Sendable { case limitReached }
    private let limits: ExternalFlowRelayLimits
    private var active = 0
    public init(limits: ExternalFlowRelayLimits = .default) { self.limits = limits }

    /// Keep the slot through cleanup, including cancellation and early returns.
    /// The nonisolated body can suspend without blocking other admissions.
    package func withSlot(_ relay: @Sendable () async -> Void) async throws {
        try admit()
        defer { release() }
        await relay()
    }

    public func admit() throws {
        guard active < limits.maxConcurrent else { throw AdmitError.limitReached }
        active += 1
    }
    public func release() { active = max(0, active - 1) }
    public var activeCount: Int { active }
    /// Three quarters full: time to reclaim quiet connections.
    public var underPressure: Bool { active * 4 >= limits.maxConcurrent * 3 }
}
