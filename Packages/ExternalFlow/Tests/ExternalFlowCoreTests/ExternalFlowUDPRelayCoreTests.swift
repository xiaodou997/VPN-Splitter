// SPDX-License-Identifier: MIT
import XCTest
@testable import ExternalFlowCore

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

private struct FakeFailure: Error {}

/// Scripted in-memory datagram source. Reads follow the script; when it is
/// exhausted the read parks until `push`, `endReads` or `close`.
private final class FakeDatagramSource: ExternalFlowUDPDatagramSource, @unchecked Sendable {
    enum Step { case batch([ExternalFlowUDPDatagram]), end, fail, emptyForever }
    typealias Waiter = CheckedContinuation<[ExternalFlowUDPDatagram]?, Error>

    private struct State {
        var script: [Step]
        var waiters: [Waiter] = []
        var written: [ExternalFlowUDPDatagram] = []
        var closed = false
    }
    private let state: LockedBox<State>

    init(_ script: [Step]) { state = LockedBox(State(script: script)) }

    var written: [ExternalFlowUDPDatagram] { state.withLock { $0.written } }
    var closed: Bool { state.withLock { $0.closed } }

    func push(_ batch: [ExternalFlowUDPDatagram]) {
        let waiter = state.withLock { s -> Waiter? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.batch(batch)); return nil
        }
        waiter?.resume(returning: batch)
    }
    func endReads() {
        let waiter = state.withLock { s -> Waiter? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.end); return nil
        }
        waiter?.resume(returning: nil)
    }

    func readDatagrams() async throws -> [ExternalFlowUDPDatagram]? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum Action { case resume([ExternalFlowUDPDatagram]?), fail, park }
                let action = state.withLock { s -> Action in
                    if s.closed { return .resume(nil) }
                    if !s.script.isEmpty {
                        switch s.script.removeFirst() {
                        case .emptyForever: s.script = [.emptyForever]; return .resume([])
                        case .batch(let batch): return .resume(batch)
                        case .end: return .resume(nil)
                        case .fail: return .fail
                        }
                    }
                    s.waiters.append(continuation); return .park
                }
                switch action {
                case .resume(let batch): continuation.resume(returning: batch)
                case .fail: continuation.resume(throwing: FakeFailure())
                case .park: break
                }
            }
        } onCancel: {
            let pending = state.withLock { s -> [Waiter] in
                let pending = s.waiters; s.waiters.removeAll(); return pending
            }
            for waiter in pending { waiter.resume(throwing: CancellationError()) }
        }
    }
    func writeDatagrams(_ datagrams: [ExternalFlowUDPDatagram]) async throws {
        try state.withLock { s in
            if s.closed { throw FakeFailure() }
            s.written.append(contentsOf: datagrams)
        }
    }
    func close() async {
        let pending = state.withLock { s -> [Waiter] in
            s.closed = true
            let pending = s.waiters; s.waiters.removeAll(); return pending
        }
        for waiter in pending { waiter.resume(returning: nil) }
    }
}

/// Scripted in-memory upstream link. Receives park until `push`, `failReceive`
/// or `close`.
private final class FakeLink: ExternalFlowUDPLink, @unchecked Sendable {
    enum Step { case data(Data), fail }
    typealias Waiter = CheckedContinuation<Data?, Error>

    private struct State {
        var script: [Step] = []
        var waiters: [Waiter] = []
        var sent: [Data] = []
        var closed = false
    }
    private let state = LockedBox(State())

    let replyOnCancel = LockedBox<Data?>(nil)
    var sent: [Data] { state.withLock { $0.sent } }
    var closed: Bool { state.withLock { $0.closed } }

    func push(_ data: Data) {
        let waiter = state.withLock { s -> Waiter? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.data(data)); return nil
        }
        waiter?.resume(returning: data)
    }
    func failReceive() {
        let waiter = state.withLock { s -> Waiter? in
            if !s.waiters.isEmpty { return s.waiters.removeFirst() }
            s.script.append(.fail); return nil
        }
        waiter?.resume(throwing: FakeFailure())
    }

    func send(_ data: Data) async throws {
        try state.withLock { s in
            if s.closed { throw FakeFailure() }
            s.sent.append(data)
        }
    }
    func receive() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enum Action { case resume(Data?), fail, park }
                let action = state.withLock { s -> Action in
                    if s.closed { return .resume(nil) }
                    if !s.script.isEmpty {
                        switch s.script.removeFirst() {
                        case .data(let data): return .resume(data)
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
        } onCancel: {
            let pending = state.withLock { s -> [Waiter] in
                let pending = s.waiters; s.waiters.removeAll(); return pending
            }
            for waiter in pending {
                if let reply = replyOnCancel.withLock({ $0 }) { waiter.resume(returning: reply) }
                else { waiter.resume(throwing: CancellationError()) }
            }
        }
    }
    func close() async {
        let pending = state.withLock { s -> [Waiter] in
            s.closed = true
            let pending = s.waiters; s.waiters.removeAll(); return pending
        }
        for waiter in pending { waiter.resume(returning: nil) }
    }
}

/// Endpoints passed to `hold` stay unfinished until `resume`, like an address
/// that waits for a route or a connection that is slow to become ready.
private final class FakeLinkFactory: ExternalFlowUDPLinkFactory, @unchecked Sendable {
    private struct State {
        var endpoints: [ExternalFlowUDPEndpoint] = []
        var links: [ExternalFlowUDPEndpoint: FakeLink] = [:]
        var held: Set<ExternalFlowUDPEndpoint> = []
        var waiters: [ExternalFlowUDPEndpoint: CheckedContinuation<Void, Never>] = [:]
        var failOnMake = false
    }
    private let state = LockedBox(State())

    var made: [ExternalFlowUDPEndpoint] { state.withLock { $0.endpoints } }
    var links: [FakeLink] { state.withLock { Array($0.links.values) } }
    func link(_ endpoint: ExternalFlowUDPEndpoint) -> FakeLink? { state.withLock { $0.links[endpoint] } }
    var failOnMake: Bool {
        get { state.withLock { $0.failOnMake } }
        set { state.withLock { $0.failOnMake = newValue } }
    }
    func hold(_ endpoint: ExternalFlowUDPEndpoint) { state.withLock { _ = $0.held.insert(endpoint) } }
    func holding(_ endpoint: ExternalFlowUDPEndpoint) -> Bool { state.withLock { $0.waiters[endpoint] != nil } }
    func resume(_ endpoint: ExternalFlowUDPEndpoint) {
        state.withLock { s in
            s.held.remove(endpoint)
            return s.waiters.removeValue(forKey: endpoint)
        }?.resume()
    }

    func makeLink(endpoint: ExternalFlowUDPEndpoint) async throws -> any ExternalFlowUDPLink {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { s -> Bool in
                guard s.held.contains(endpoint) else { return true }
                s.waiters[endpoint] = continuation
                return false
            }
            if ready { continuation.resume() }
        }
        return try state.withLock { s in
            if s.failOnMake { throw FakeFailure() }
            let link = FakeLink()
            s.endpoints.append(endpoint)
            s.links[endpoint] = link
            return link
        }
    }
}

private let endpoint1 = ExternalFlowUDPEndpoint(host: "192.0.2.1", port: 443)
private let endpoint2 = ExternalFlowUDPEndpoint(host: "192.0.2.2", port: 443)

final class ExternalFlowUDPRelayCoreTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 2,
                           _ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testDatagramsRelayPerEndpointAndResponsesPreserveEndpoint() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data("a".utf8)),
            .init(endpoint: endpoint2, data: Data("b".utf8)),
            .init(endpoint: endpoint1, data: Data("c".utf8)),
        ])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 30))
        let run = Task { await relay.run() }
        let linksMade = await waitUntil { factory.made.count == 2 }
        XCTAssertTrue(linksMade)
        XCTAssertEqual(Set(factory.made), [endpoint1, endpoint2])
        let sent = await waitUntil {
            factory.link(endpoint1)?.sent == [Data("a".utf8), Data("c".utf8)] &&
                factory.link(endpoint2)?.sent == [Data("b".utf8)]
        }
        XCTAssertTrue(sent)
        factory.link(endpoint2)?.push(Data("r".utf8))
        let responseWritten = await waitUntil { source.written.count == 1 }
        XCTAssertTrue(responseWritten)
        XCTAssertEqual(source.written, [.init(endpoint: endpoint2, data: Data("r".utf8))])
        source.endReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
        XCTAssertTrue(source.closed)
        XCTAssertTrue(factory.links.allSatisfy { $0.closed })
    }

    func testMultipleUDPResponsesCountAsOneFlow() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data([1])), .init(endpoint: endpoint2, data: Data([2]))
        ])])
        let count = LockedBox(0)
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory, onResponse: { _ in
            count.withLock { $0 += 1 }
        })
        let run = Task { await relay.run() }
        guard await waitUntil(2, { factory.links.count == 2 }) else {
            await relay.cancel()
            return XCTFail("Two endpoints expected")
        }
        XCTAssertEqual(count.withLock { $0 }, 0)
        for link in factory.links { link.push(Data([3])); link.push(Data([4])) }
        let complete = await waitUntil { source.written.count == 4 }
        source.endReads()
        _ = await run.value
        XCTAssertTrue(complete)
        XCTAssertEqual(count.withLock { $0 }, 1)
    }

    func testFullFlowDropsOnlyTheNewEndpoint() async {
        let source = FakeDatagramSource([.batch([.init(endpoint: endpoint1, data: Data([1]))])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 1, idleTimeout: 30))
        let run = Task { await relay.run() }
        let sent = await waitUntil { factory.link(endpoint1)?.sent.count == 1 }
        XCTAssertTrue(sent)
        source.push([.init(endpoint: endpoint2, data: Data([2])), .init(endpoint: endpoint1, data: Data([3]))])
        let survived = await waitUntil { factory.link(endpoint1)?.sent == [Data([1]), Data([3])] }
        XCTAssertTrue(survived)
        factory.link(endpoint1)?.push(Data([4]))
        let answered = await waitUntil { source.written.count == 1 }
        XCTAssertTrue(answered)
        XCTAssertEqual(factory.made, [endpoint1])
        source.endReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
    }

    func testQuietEndpointGivesItsPlaceToANewOne() async {
        let endpoint3 = ExternalFlowUDPEndpoint(host: "192.0.2.3", port: 443)
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data([1])), .init(endpoint: endpoint2, data: Data([2]))
        ])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 2, endpointQuiet: 0.2, idleTimeout: 30))
        let run = Task { await relay.run() }
        let ready = await waitUntil { factory.links.count == 2 && factory.links.allSatisfy { $0.sent.count == 1 } }
        XCTAssertTrue(ready)
        let first = factory.link(endpoint1)
        // Simulate a successful receive racing retirement of this link.
        first?.replyOnCancel.withLock { $0 = Data([255]) }
        try? await Task.sleep(for: .milliseconds(300))
        // Received data keeps an endpoint in use as much as sent data does.
        factory.link(endpoint2)?.push(Data([5]))
        let answered = await waitUntil { source.written.count == 1 }
        XCTAssertTrue(answered)
        source.push([.init(endpoint: endpoint3, data: Data([3]))])
        let replaced = await waitUntil { factory.link(endpoint3)?.sent == [Data([3])] && first?.closed == true }
        XCTAssertTrue(replaced)
        XCTAssertEqual(factory.link(endpoint2)?.closed, false)
        // The end of the retired link is not a failure, and it may come back.
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(source.closed)
        source.push([.init(endpoint: endpoint1, data: Data([6]))])
        let back = await waitUntil { factory.link(endpoint1)?.sent == [Data([6])] }
        XCTAssertTrue(back)
        XCTAssertEqual(source.written, [.init(endpoint: endpoint2, data: Data([5]))])
        source.endReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
        XCTAssertTrue(factory.links.allSatisfy { $0.closed })
    }

    func testOversizedInboundDatagramFails() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data(repeating: 1, count: 5)),
        ])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 4, idleTimeout: 30))
        let outcome = await relay.run()
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(factory.made.isEmpty)
        XCTAssertTrue(source.closed)
    }

    func testOversizedResponseDatagramFails() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data("a".utf8)),
        ])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 4, idleTimeout: 30))
        let run = Task { await relay.run() }
        let linkMade = await waitUntil { factory.made.count == 1 }
        XCTAssertTrue(linkMade)
        factory.links[0].push(Data(repeating: 1, count: 5))
        let outcome = await run.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(source.closed)
    }

    func testIdleTimeoutIsNormalCompletion() async {
        let source = FakeDatagramSource([])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 0.2))
        let outcome = await relay.run()
        XCTAssertEqual(outcome, .completed)
        XCTAssertTrue(source.closed)
    }

    func testIdleWaitLeavesOneIntervalForTheFinalCheck() {
        let start = ContinuousClock.now
        let limits = ExternalFlowUDPRelayLimits.default
        let review = start + .seconds(75)
        XCTAssertEqual(limits.idleWait(since: start, now: start), .seconds(70))
        XCTAssertEqual(limits.idleWait(since: start, now: review - .seconds(5)), .seconds(5))
        XCTAssertEqual(limits.idleWait(since: start, now: review - .milliseconds(1)), .milliseconds(1))
        // Activity at second 40 invalidates the original expiry.
        XCTAssertEqual(limits.idleWait(since: start + .seconds(40), now: review), .seconds(35))
        XCTAssertEqual(ExternalFlowUDPRelayLimits(idleTimeout: 1).idleWait(since: start, now: start), .seconds(1))
    }

    func testReplyExtendsThePendingIdleDeadline() async {
        let source = FakeDatagramSource([.batch([.init(endpoint: endpoint1, data: Data([1]))])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory, limits: .init(idleTimeout: 0.4))
        let run = Task { await relay.run() }
        let rescue = Task { try await Task.sleep(for: .seconds(3)); await relay.cancel() }
        defer { rescue.cancel() }
        let sent = await waitUntil { factory.link(endpoint1)?.sent == [Data([1])] }
        XCTAssertTrue(sent)
        try? await Task.sleep(for: .milliseconds(200))
        let reply = ContinuousClock.now
        factory.link(endpoint1)?.push(Data([2]))
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - reply, .milliseconds(400))
        XCTAssertEqual(source.written, [.init(endpoint: endpoint1, data: Data([2]))])
        XCTAssertTrue(source.closed)
    }

    /// The provider maps the end of an app flow to nil. If a source keeps
    /// waking up without data anyway, that must not count as activity.
    func testEmptyBatchesDoNotExtendIdleTimeout() async {
        let source = FakeDatagramSource([.emptyForever])
        let relay = ExternalFlowUDPRelay(source: source, factory: FakeLinkFactory(),
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 0.2))
        let rescue = Task { try await Task.sleep(for: .seconds(2)); await relay.cancel() }
        defer { rescue.cancel() }
        let outcome = await relay.run()
        XCTAssertEqual(outcome, .completed)
    }

    func testSlowEndpointDoesNotBlockAnotherEndpoint() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data([1])), .init(endpoint: endpoint2, data: Data([2]))
        ])])
        let factory = FakeLinkFactory()
        factory.hold(endpoint1)
        let relay = ExternalFlowUDPRelay(source: source, factory: factory)
        let run = Task { await relay.run() }
        let healthy = await waitUntil { factory.link(endpoint2)?.sent == [Data([2])] }
        XCTAssertTrue(healthy)
        factory.link(endpoint2)?.push(Data([3]))
        let answered = await waitUntil { source.written == [.init(endpoint: endpoint2, data: Data([3]))] }
        XCTAssertTrue(answered)
        XCTAssertTrue(factory.holding(endpoint1))
        factory.resume(endpoint1)
        let late = await waitUntil { factory.link(endpoint1)?.sent == [Data([1])] }
        XCTAssertTrue(late)
        source.endReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
    }

    func testWaitingDatagramsKeepOrderAndAreBounded() async {
        let small = (0..<70).map { ExternalFlowUDPDatagram(endpoint: endpoint1, data: Data([UInt8($0)])) }
        let large = (0..<3).map { _ in ExternalFlowUDPDatagram(endpoint: endpoint2, data: Data(repeating: 9, count: 40)) }
        let source = FakeDatagramSource([.batch(small + large)])
        let factory = FakeLinkFactory()
        factory.hold(endpoint1); factory.hold(endpoint2)
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 100, idleTimeout: 30))
        let run = Task { await relay.run() }
        let waiting = await waitUntil { factory.holding(endpoint1) && factory.holding(endpoint2) }
        XCTAssertTrue(waiting)
        factory.resume(endpoint1); factory.resume(endpoint2)
        let flushed = await waitUntil {
            factory.link(endpoint1)?.sent.count == 64 && factory.link(endpoint2)?.sent.count == 2
        }
        XCTAssertTrue(flushed)
        source.push([.init(endpoint: endpoint1, data: Data([200]))])
        let next = await waitUntil { factory.link(endpoint1)?.sent.count == 65 }
        XCTAssertTrue(next)
        XCTAssertEqual(factory.link(endpoint1)?.sent, (0..<64).map { Data([UInt8($0)]) } + [Data([200])])
        source.endReads()
        _ = await run.value
    }

    func testFailedEndpointDoesNotCloseOthersAndMayRetry() async {
        let source = FakeDatagramSource([.batch([.init(endpoint: endpoint1, data: Data([1]))])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory)
        let run = Task { await relay.run() }
        let first = await waitUntil { factory.link(endpoint1)?.sent.count == 1 }
        XCTAssertTrue(first)
        factory.failOnMake = true
        source.push([.init(endpoint: endpoint2, data: Data([2]))])
        source.push([.init(endpoint: endpoint1, data: Data([3]))])
        let survived = await waitUntil { factory.link(endpoint1)?.sent == [Data([1]), Data([3])] }
        XCTAssertTrue(survived)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(source.closed)
        factory.failOnMake = false
        source.push([.init(endpoint: endpoint2, data: Data([4]))])
        let retried = await waitUntil { factory.link(endpoint2)?.sent == [Data([4])] }
        XCTAssertTrue(retried)
        source.endReads()
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
    }

    /// A link attempt can still ask for an address. The owner releases its
    /// addresses once `run` returns, so no attempt may outlive it.
    func testRunWaitsForUnfinishedLinksAndClosesThem() async {
        let source = FakeDatagramSource([.batch([.init(endpoint: endpoint1, data: Data([1]))])])
        let factory = FakeLinkFactory()
        factory.hold(endpoint1)
        let relay = ExternalFlowUDPRelay(source: source, factory: factory)
        let finished = LockedBox(false)
        let run = Task { () -> ExternalFlowRelayOutcome in
            let outcome = await relay.run()
            finished.withLock { $0 = true }
            return outcome
        }
        let waiting = await waitUntil { factory.holding(endpoint1) }
        XCTAssertTrue(waiting)
        source.endReads()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(source.closed)
        XCTAssertFalse(finished.withLock { $0 })
        factory.resume(endpoint1)
        let outcome = await run.value
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(factory.link(endpoint1)?.closed, true)
        XCTAssertEqual(factory.link(endpoint1)?.sent, [])
    }

    func testReadErrorFailsAndCloses() async {
        let source = FakeDatagramSource([.fail])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 30))
        let outcome = await relay.run()
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(source.closed)
    }

    func testLinkFailureFailsAndClosesEverything() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data("a".utf8)),
        ])])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 30))
        let run = Task { await relay.run() }
        let linkReady = await waitUntil { factory.made.count == 1 }
        XCTAssertTrue(linkReady)
        factory.links[0].failReceive()
        let outcome = await run.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(source.closed)
        XCTAssertTrue(factory.links[0].closed)
    }

    func testLinkFactoryFailureFails() async {
        let source = FakeDatagramSource([.batch([
            .init(endpoint: endpoint1, data: Data("a".utf8)),
        ])])
        let factory = FakeLinkFactory()
        factory.failOnMake = true
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 30))
        let outcome = await relay.run()
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(source.closed)
    }

    func testCancelUnblocksPendingReads() async {
        let source = FakeDatagramSource([])
        let factory = FakeLinkFactory()
        let relay = ExternalFlowUDPRelay(source: source, factory: factory,
            limits: .init(maxEndpointsPerFlow: 8, maxDatagramBytes: 65_535, idleTimeout: 30))
        let run = Task { await relay.run() }
        try? await Task.sleep(for: .milliseconds(100))
        await relay.cancel()
        let outcome = await run.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(source.closed)
    }

    func testDefaultLimitsMatchADR() {
        XCTAssertEqual(ExternalFlowUDPRelayLimits.default.maxEndpointsPerFlow, 8)
        XCTAssertEqual(ExternalFlowUDPRelayLimits.default.endpointQuiet, 10)
        XCTAssertEqual(ExternalFlowUDPRelayLimits.default.maxDatagramBytes, 65_535)
        XCTAssertEqual(ExternalFlowUDPRelayLimits.default.idleTimeout, 75)
    }
}
