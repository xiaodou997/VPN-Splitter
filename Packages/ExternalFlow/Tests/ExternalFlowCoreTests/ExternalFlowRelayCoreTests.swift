// SPDX-License-Identifier: MIT
import XCTest
import PolicyCore
import ExternalCore
import ExternalFlowWire
@testable import ExternalFlowCore

/// Scripted in-memory pipe. Reads follow the script; when the script is
/// exhausted the read suspends until `push`, `finishReads` or `close`.
private struct FakeFailure: Error {}

/// NSLock is unavailable directly inside async contexts; this box confines all
/// locking to synchronous helpers.
private final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}

private final class FakePipe: ExternalFlowPipe, @unchecked Sendable {
    enum Step { case data(Data), eof, fail }

    private struct State {
        var script: [Step]
        var waiters: [CheckedContinuation<Data?, Error>] = []
        var written: [Data] = []
        var writeClosed = false
        var closed = false
        var closes = 0
        var writeError: (any Error)?
    }
    private let state: LockedBox<State>

    init(_ script: [Step]) { state = LockedBox(State(script: script)) }

    var written: [Data] { state.withLock { $0.written } }
    var pending: Bool { state.withLock { !$0.waiters.isEmpty } }
    var closes: Int { state.withLock { $0.closes } }
    var writeClosed: Bool { state.withLock { $0.writeClosed } }
    var closed: Bool { state.withLock { $0.closed } }
    var writeError: (any Error)? {
        get { state.withLock { $0.writeError } }
        set { state.withLock { $0.writeError = newValue } }
    }

    func push(_ data: Data) {
        let waiter = state.withLock { s -> CheckedContinuation<Data?, Error>? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.data(data)); return nil
        }
        waiter?.resume(returning: data)
    }
    func finishReads() {
        let waiter = state.withLock { s -> CheckedContinuation<Data?, Error>? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.eof); return nil
        }
        waiter?.resume(returning: nil)
    }

    func readChunk(maxBytes: Int) async throws -> Data? {
        // As with an NE/NW callback, cancellation of the Swift task alone
        // cannot resume this continuation. The owner has to close the pipe.
        try await withCheckedThrowingContinuation { continuation in
            enum Action { case resume(Data?), fail, park }
            let action = state.withLock { s -> Action in
                if s.closed { return .resume(nil) }
                if !s.script.isEmpty {
                    switch s.script.removeFirst() {
                    case .data(let data): return .resume(data)
                    case .eof: return .resume(nil)
                    case .fail: return .fail
                    }
                }
                s.waiters.append(continuation); return .park
            }
            switch action {
            case .resume(let data): continuation.resume(returning: data)
            case .fail: continuation.resume(throwing: FakeFailure())
            case .park: break
            }
        }
    }
    func writeChunk(_ data: Data) async throws {
        try state.withLock { s in
            if s.closed { throw FakeFailure() }
            if let error = s.writeError { throw error }
            s.written.append(data)
        }
    }
    func closeWrite() async { state.withLock { $0.writeClosed = true } }
    func close() async {
        let pending = state.withLock { s -> [CheckedContinuation<Data?, Error>] in
            s.closes += 1
            s.closed = true
            let pending = s.waiters; s.waiters.removeAll(); return pending
        }
        for waiter in pending { waiter.resume(returning: nil) }
    }
}

/// Bound failures even if the relay waits for callbacks before closing.
private func boundedRun(_ relay: ExternalFlowRelay) async -> ExternalFlowRelayOutcome {
    let rescue = Task {
        try await Task.sleep(for: .seconds(2))
        await relay.cancel()
    }
    defer { rescue.cancel() }
    return await relay.run()
}

final class ExternalFlowRelayCoreTests: XCTestCase {
    func testTCPResponseRequiresSuccessfulWriteBackAndCountsOnce() async {
        for (chunks, failWrite) in [(0, false), (2, false), (1, true)] {
            let count = LockedBox(0)
            let local = FakePipe([.data(Data([1])), .eof])
            if failWrite { local.writeError = FakeFailure() }
            let remote = FakePipe(Array(repeating: .data(Data([2])), count: chunks) + [.eof])
            let relay = ExternalFlowRelay(local: local, remote: remote, onResponse: { _ in
                count.withLock { $0 += 1 }
            })
            let outcome = await boundedRun(relay)
            XCTAssertEqual(outcome, failWrite ? .failed : .completed)
            XCTAssertEqual(count.withLock { $0 }, chunks > 0 && !failWrite ? 1 : 0)
        }
    }

    func testResponseNoticeRepeatsWhileDataArrives() {
        let seen = LockedBox<[ContinuousClock.Instant]>([])
        var notice = ExternalFlowResponseNotice { now in seen.withLock { $0.append(now) } }
        let start = ContinuousClock.now
        for t in [0, 1, 4, 5, 6, 9, 40] { notice.delivered(at: start + .seconds(t)) }
        XCTAssertEqual(seen.withLock { $0 }, [0, 5, 40].map { start + .seconds($0) })
    }

    func testBidirectionalCopyCompletes() async {
        let local = FakePipe([.data(Data("GET / HTTP/1.1\r\n\r\n".utf8)), .eof])
        let remote = FakePipe([.data(Data("HTTP/1.1 200 OK\r\n\r\n".utf8)), .eof])
        let relay = ExternalFlowRelay(local: local, remote: remote,
                                      limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 30))
        let outcome = await boundedRun(relay)
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(remote.written, [Data("GET / HTTP/1.1\r\n\r\n".utf8)])
        XCTAssertEqual(local.written, [Data("HTTP/1.1 200 OK\r\n\r\n".utf8)])
        XCTAssertTrue(remote.writeClosed); XCTAssertTrue(local.writeClosed)
        XCTAssertTrue(local.closed); XCTAssertTrue(remote.closed)
    }

    func testReadErrorFailsAndClosesBothSides() async {
        let local = FakePipe([.fail])
        let remote = FakePipe([.data(Data("x".utf8))])
        let relay = ExternalFlowRelay(local: local, remote: remote,
                                      limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 30))
        let outcome = await boundedRun(relay)
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(local.closed); XCTAssertTrue(remote.closed)
    }

    func testWriteFailureFailsAndClosesBothSides() async {
        let local = FakePipe([.data(Data("ping".utf8))])
        let remote = FakePipe([])
        remote.writeError = ExternalFlowRelayRegistry.AdmitError.limitReached
        let relay = ExternalFlowRelay(local: local, remote: remote,
                                      limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 30))
        let outcome = await boundedRun(relay)
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(local.closed); XCTAssertTrue(remote.closed)
    }

    func testCancelUnblocksPendingRead() async {
        let local = FakePipe([])
        let remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote,
                                      limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 30))
        let task = Task { await relay.run() }
        try? await Task.sleep(for: .milliseconds(100))
        await relay.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(local.closed); XCTAssertTrue(remote.closed)
    }

    func testParentCancellationWhileBothCallbacksArePending() async {
        let local = FakePipe([]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote)
        let run = Task { await relay.run() }
        let deadline = ContinuousClock.now + .seconds(1)
        while (!local.pending || !remote.pending) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(local.pending && remote.pending)
        run.cancel()
        let rescue = Task {
            try await Task.sleep(for: .seconds(2))
            XCTFail("Parent cancellation did not unblock pending callbacks")
            await relay.cancel()
        }
        defer { rescue.cancel() }
        let result = await run.value
        XCTAssertEqual(result, .cancelled)
        await relay.cancel()
        XCTAssertEqual(local.closes, 1)
        XCTAssertEqual(remote.closes, 1)
    }

    func testHalfCloseAllowsDelayedReverseData() async {
        let local = FakePipe([.eof]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote)
        let run = Task { await relay.run() }
        let deadline = ContinuousClock.now + .seconds(1)
        while !remote.writeClosed && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(remote.writeClosed)
        XCTAssertFalse(remote.closed)
        remote.push(Data([7, 8]))
        remote.finishReads()
        let result = await run.value
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(local.written, [Data([7, 8])])
        XCTAssertEqual(local.closes, 1)
        XCTAssertEqual(remote.closes, 1)
    }

    private let short = ExternalFlowRelayLimits(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 0.2)

    func testQuietOpenConnectionOutlivesIdleLimit() async {
        let local = FakePipe([]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote, limits: short)
        let run = Task { await boundedRun(relay) }
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(local.closed || remote.closed)
        remote.push(Data([1]))
        remote.finishReads(); local.finishReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(local.written, [Data([1])])
    }

    func testQuietConnectionIsReclaimedOnlyUnderPressure() async {
        let pressure = LockedBox(false)
        let local = FakePipe([]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote, limits: short,
                                      underPressure: { pressure.withLock { $0 } })
        let run = Task { await boundedRun(relay) }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(local.closed || remote.closed)
        pressure.withLock { $0 = true }
        let started = ContinuousClock.now
        // Not `.failed`: giving up a slot says nothing about the path.
        let outcome = await run.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        XCTAssertTrue(local.closed && remote.closed)
    }

    func testRecentTrafficIsNeverReclaimed() async {
        let local = FakePipe([]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote,
                                      limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 1),
                                      underPressure: { true })
        let run = Task { await boundedRun(relay) }
        for _ in 0..<30 {
            remote.push(Data([1]))
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(local.closed || remote.closed)
        await relay.cancel()
        _ = await run.value
    }

    /// The limit runs from the half-close, not from the last data before it.
    func testHalfClosedConnectionStaysBounded() async {
        let local = FakePipe([]), remote = FakePipe([])
        let relay = ExternalFlowRelay(local: local, remote: remote, limits: short)
        let run = Task { await boundedRun(relay) }
        try? await Task.sleep(for: .milliseconds(450))
        let started = ContinuousClock.now
        local.finishReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - started, .milliseconds(200))
        XCTAssertTrue(local.closed && remote.closed)
    }

    /// ADR-EX-FLOW-17: Chrome keeps up to 256 TCP connections, and relays that are
    /// quiet but in use must not be reclaimed before a browser reaches that.
    func testDefaultLimitLeavesRoomForABrowser() async throws {
        let registry = ExternalFlowRelayRegistry()
        for _ in 0..<256 { try await registry.admit() }
        let pressure = await registry.underPressure
        XCTAssertFalse(pressure)
    }

    func testRegistryReportsPressureBeforeItIsFull() async throws {
        let registry = ExternalFlowRelayRegistry(limits: .init(maxConcurrent: 4, chunkBytes: 1024, idleTimeout: 1))
        try await registry.admit(); try await registry.admit()
        var pressure = await registry.underPressure
        XCTAssertFalse(pressure)
        try await registry.admit()
        pressure = await registry.underPressure
        XCTAssertTrue(pressure)
        await registry.release()
        pressure = await registry.underPressure
        XCTAssertFalse(pressure)
    }

    func testLimitDoesNotRunBodyOrReleaseSomeoneElsesSlot() async throws {
        let registry = ExternalFlowRelayRegistry(limits: .init(maxConcurrent: 1, chunkBytes: 1024, idleTimeout: 1))
        try await registry.withSlot {
            do {
                try await registry.withSlot { XCTFail("Full registry admitted a second relay") }
                XCTFail("Missing refusal")
            } catch {
                XCTAssertEqual(error as? ExternalFlowRelayRegistry.AdmitError, .limitReached)
            }
            let count = await registry.activeCount
            XCTAssertEqual(count, 1)
        }
        try await registry.withSlot {}
        let count = await registry.activeCount
        XCTAssertEqual(count, 0)
    }

    func testCancelledRelaysGiveSlotsBackBeforeReturning() async throws {
        let registry = ExternalFlowRelayRegistry()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<128 {
                group.addTask {
                    try await registry.withSlot {
                        withUnsafeCurrentTask { $0?.cancel() }
                        await Task.yield()
                        XCTAssertTrue(Task.isCancelled)
                    }
                }
            }
            try await group.waitForAll()
        }
        let count = await registry.activeCount
        XCTAssertEqual(count, 0)
    }

    func testLastSlotCanBeReusedAtEveryReturn() async throws {
        let registry = ExternalFlowRelayRegistry()
        let limit = ExternalFlowRelayLimits.default.maxConcurrent
        for _ in 1..<limit { try await registry.admit() }
        for _ in 0..<128 {
            try await registry.withSlot {
                let count = await registry.activeCount
                XCTAssertEqual(count, limit)
            }
            let count = await registry.activeCount
            XCTAssertEqual(count, limit - 1)
        }
    }

    func testRegistryAdmitsUpToLimit() async {
        let registry = ExternalFlowRelayRegistry(limits: .init(maxConcurrent: 2, chunkBytes: 1024, idleTimeout: 1))
        try? await registry.admit(); try? await registry.admit()
        do {
            try await registry.admit()
            XCTFail("expected limitReached")
        } catch {}
        await registry.release()
        try? await registry.admit()
        let count = await registry.activeCount
        XCTAssertEqual(count, 2)
    }
}

final class ExternalFlowCompilationTests: XCTestCase {
    func testWireExportCompilesToPolicy() throws {
        let wire = try ExternalFlowRulesWire(profileName: "flow", rules: [
            .init(kind: .domainSuffix, target: "example.com"),
            .init(kind: .application, target: "Chrome", applicationIdentifier: "com.google.Chrome"),
            .init(kind: .ipCIDR, target: "203.0.113.0/24"),
        ]).validated()
        let policy = try ExternalFlowPolicy(rulesWire: wire)
        assertDirect(policy.evaluate(.init(sourceAppSigningIdentifier: nil,
                                           remoteHostname: "www.example.com", destinationIPv4: nil)))
        assertDirect(policy.evaluate(.init(sourceAppSigningIdentifier: "com.google.Chrome",
                                           remoteHostname: nil, destinationIPv4: nil)))
        assertDirect(policy.evaluate(.init(sourceAppSigningIdentifier: nil, remoteHostname: nil,
                                           destinationIPv4: try IPv4Address("203.0.113.9"))))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: nil, remoteHostname: "other.test",
                                             destinationIPv4: try IPv4Address("192.0.2.1"))), .systemDefault)
    }

    private func assertDirect(_ decision: ExternalFlowDecision, file: StaticString = #filePath,
                              line: UInt = #line) {
        guard case .direct = decision else {
            return XCTFail("expected direct, got \(decision)", file: file, line: line)
        }
    }

    func testInvalidRuleSetRejectedAsWhole() {
        let bad = ExternalFlowRulesWire(profileName: "flow", rules: [
            .init(kind: .domain, target: "ok.test"),
            .init(kind: .domain, target: "not a domain"),
        ])
        XCTAssertThrowsError(try ExternalFlowPolicy(rulesWire: bad))
        let unresolved = ExternalFlowRulesWire(profileName: "flow", rules: [
            .init(kind: .application, target: "Chrome"),
        ])
        XCTAssertThrowsError(try ExternalFlowPolicy(rulesWire: unresolved))
    }

    func testWireBoundsEnforced() {
        XCTAssertThrowsError(try ExternalFlowRulesWire(profileName: "", rules: [
            .init(kind: .domain, target: "a.test"),
        ]).validated())
        XCTAssertThrowsError(try ExternalFlowRulesWire(profileName: "flow",
            rules: (0...64).map { _ in .init(kind: .domain, target: "a.test") }).validated())
        XCTAssertThrowsError(try ExternalFlowRulesWire(profileName: "flow", rules: [
            .init(kind: .application, target: "Chrome", applicationIdentifier: "bad id"),
        ]).validated())
        XCTAssertThrowsError(try ExternalFlowRulesWire(profileName: "flow", rules: []).validated())
    }

    func testDescriptorEndpointParsing() throws {
        let ip = ExternalFlowDescriptor(sourceAppSigningIdentifier: nil, remoteHostname: nil,
                                        remoteEndpointHost: "81.69.116.102")
        XCTAssertEqual(ip.destinationIPv4, try IPv4Address("81.69.116.102"))
        let host = ExternalFlowDescriptor(sourceAppSigningIdentifier: nil, remoteHostname: "a.test",
                                          remoteEndpointHost: "a.test")
        XCTAssertNil(host.destinationIPv4)
        let empty = ExternalFlowDescriptor(sourceAppSigningIdentifier: nil, remoteHostname: nil,
                                           remoteEndpointHost: nil)
        XCTAssertNil(empty.destinationIPv4)
    }
}
