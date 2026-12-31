// SPDX-License-Identifier: MIT
import ExternalFlowWire
import ExternalFlowCore
import Foundation
import XCTest
#if os(macOS)
@testable import ExternalFlowProvider
import Network
import PolicyCore
#endif

final class ApplicationFlowTests: XCTestCase {
    private let id = UUID()
    private let aCode = Data(repeating: 2, count: 20)
    private let bCode = Data(repeating: 1, count: 20)
    private var a: ApplicationFlowPlan.Identity { .init(identifier: "example.Browser", code: aCode) }
    private var b: ApplicationFlowPlan.Identity { .init(identifier: "example.Music", code: bCode) }
    private var plan: ApplicationFlowPlan { .init(applications: [a, b], interfaceIndex: 7) }

    func testDistinctHelpersMapToOwnerAfterRoundTripAndPreserveOrder() throws {
        let owner = "org.example.Suite"
        let helper = "org.othername.tool"
        let first = Data(repeating: 3, count: 20)
        let second = Data(repeating: 4, count: 20)
        let suite = ApplicationFlowPlan.Identity(identifier: owner, sources: [
            .init(identifier: helper, code: first), .init(identifier: helper, code: second),
            .init(identifier: "media", code: bCode)])
        let request = ApplicationFlowRequest(session: id, sequence: 0,
            plan: .init(applications: [a, suite], interfaceIndex: 7))
        let now = ContinuousClock.now
        var lease = ApplicationFlowLease(session: id, now: now)
        try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(request)), now: now)
        let loaded = try XCTUnwrap(lease.plan)
        let index = try XCTUnwrap(lease.sources)
        XCTAssertEqual(loaded.rules.rules.map(\.applicationIdentifier), [a.identifier, owner])
        let policy = try ExternalFlowPolicy(rulesWire: loaded.rules)
        for (offset, item) in suite.sources.enumerated() {
            let match = index.match(identifier: item.identifier, code: item.code)
            XCTAssertEqual(match, .verified(owner: owner, slot: 1 + offset))
            let descriptor = ExternalFlowDescriptor(sourceAppSigningIdentifier: match.owner, remoteHostname: nil, destinationIPv4: nil)
            XCTAssertNotEqual(policy.evaluate(descriptor), .systemDefault)
        }
        XCTAssertEqual(index.match(identifier: owner, code: first), .unselected)
        XCTAssertEqual(index.match(identifier: "media", code: first), .unverified)
        XCTAssertEqual(index.match(identifier: helper, code: Data()), .unverified)
        XCTAssertEqual(index.match(identifier: helper, code: bCode), .unverified)
        XCTAssertEqual(index.match(identifier: helper + ".other", code: first), .unselected)
    }

    /// Next to this app's own tunnel (ADR-MG-APP-01) the plan names no network at all.
    func testAPlanBesideATunnelNamesOnlyTheDirection() throws {
        for tunnel in [ApplicationFlowPlan.Tunnel.around, .through] {
            let plan = ApplicationFlowPlan(applications: [a, b], tunnel: tunnel)
            let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
            var lease = ApplicationFlowLease(session: id, now: .now)
            try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(request)), now: .now)
            XCTAssertEqual(lease.plan?.tunnel, tunnel); XCTAssertEqual(lease.plan?.interfaceIndex, 0); XCTAssertEqual(lease.plan?.scoped, false)
        }
        XCTAssertNil(plan.tunnel) // Next to the VPN of another application.
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [a], interfaceIndex: 0).validated())
        // Neither a network of its own nor routes on request.
        func message(_ change: (inout [String: Any]) -> Void) throws -> Data {
            let good = ApplicationFlowRequest(session: id, sequence: 0, plan: .init(applications: [a], tunnel: .around))
            var top = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as? [String: Any])
            var plan = try XCTUnwrap(top["plan"] as? [String: Any])
            change(&plan); top["plan"] = plan
            return try JSONSerialization.data(withJSONObject: top)
        }
        func accept(_ data: Data) throws {
            var lease = ApplicationFlowLease(session: id, now: .now)
            try lease.accept(ApplicationFlowRequest.read(data), now: .now)
        }
        XCTAssertNoThrow(try accept(message { _ in }))
        for change: (inout [String: Any]) -> Void in [{ $0["interfaceIndex"] = 7 }, { $0["scoped"] = true }, { $0["tunnel"] = "elsewhere" }] {
            XCTAssertThrowsError(try accept(message(change)))
        }
        XCTAssertNotEqual(ApplicationFlowRequest.preference, ApplicationFlowRequest.tunnelPreference)
    }

    #if os(macOS)
    func testWhereAConnectionOfASelectedApplicationGoes() throws {
        typealias Admission = RelayAdmission
        let physical = RelayTunnel.Paths(physical: "en0", tunnel: nil)
        let narrow = try RelayTunnel.Paths(physical: "en0", tunnel: nil, outside: [.init("192.168.1.0/24"), .init("198.51.100.9/32")],
                                           ranges: [.init("10.0.0.0/8"), .init("192.168.0.0/16")])
        func decide(_ host: String, _ tunnel: ApplicationFlowPlan.Tunnel?, _ paths: RelayTunnel.Paths?, _ port: NWEndpoint.Port = 443) -> Admission {
            .decide(.hostPort(host: .init(host), port: port), tunnel, paths)
        }
        // Next to another VPN: IPv4 alone, as before.
        XCTAssertEqual(decide("9.9.9.9", nil, nil), .relay); XCTAssertEqual(decide("2001:db8::1", nil, nil), .refuse)
        // Out of the tunnel: both families, whatever the VPN accepts.
        XCTAssertEqual(decide("9.9.9.9", .around, physical), .relay); XCTAssertEqual(decide("2001:db8::1", .around, physical), .relay)
        XCTAssertEqual(decide("9.9.9.9", .around, narrow), .relay)
        // Into it: only what it accepts and what is not next door. IPv6 is refused, so that the program takes IPv4.
        XCTAssertEqual(decide("9.9.9.9", .through, physical), .relay); XCTAssertEqual(decide("9.9.9.9", .through, narrow), .leave)
        XCTAssertEqual(decide("10.1.2.3", .through, narrow), .relay); XCTAssertEqual(decide("192.168.2.1", .through, narrow), .relay)
        XCTAssertEqual(decide("192.168.1.20", .through, narrow), .leave); XCTAssertEqual(decide("198.51.100.9", .through, narrow), .leave)
        XCTAssertEqual(decide("2001:db8::1", .through, physical), .refuse); XCTAssertEqual(decide("9.9.9.9", .through, nil), .refuse)
        // Names are looked up as for everything else, and a socket without a destination is taken.
        for tunnel in [ApplicationFlowPlan.Tunnel.around, .through, nil] {
            XCTAssertEqual(decide("9.9.9.9", tunnel, physical, 53), .refuse); XCTAssertEqual(Admission.decide(nil, tunnel, physical), .relay)
            XCTAssertEqual(decide("9.9.9.9", tunnel, physical, 0), .refuse)
        }
    }
    #endif

    func testRejectsAmbiguousOrUnboundedGrantsAndLegacyMessages() throws {
        typealias Source = ApplicationFlowPlan.Source
        let item = Source(identifier: "tool", code: bCode)
        func validate(_ sources: [Source]) throws {
            let app = ApplicationFlowPlan.Identity(identifier: b.identifier, sources: sources)
            _ = try ApplicationFlowPlan(applications: [a, app], interfaceIndex: 7).validated()
        }
        try validate([item])
        for invalid: [Source] in [[], [item, item], [.init(identifier: a.identifier, code: bCode)],
            [.init(identifier: "bad name", code: bCode)], [.init(identifier: "tool", code: Data())],
            [.init(identifier: "io.github.xiaodou997.VPNSplitter.Tool", code: bCode)]] {
            XCTAssertThrowsError(try validate(invalid))
        }
        let shared = ["A", "B"].map { ApplicationFlowPlan.Identity(identifier: $0, sources: [item]) }
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: shared, interfaceIndex: 7).validated())
        let many = (0..<5).map { number in
            ApplicationFlowPlan.Identity(identifier: "app\(number)", sources: (0..<64).map {
                Source(identifier: "tool\(number).\($0)", code: bCode)
            })
        }
        XCTAssertThrowsError(try validate(many[0].sources + [item]))
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: many, interfaceIndex: 7).validated())
        let legacy = """
        {"session":"\(id.uuidString)","sequence":0,"plan":{"interfaceIndex":7,
        "applications":[{"identifier":"org.example.Browser","code":"\(aCode.base64EncodedString())","helperCodes":[]}]}}
        """
        XCTAssertThrowsError(try ApplicationFlowRequest.read(Data(legacy.utf8)))
    }

    func testSystemAssignmentIsCountedButNeverAuthorizedEvenAfterSwap() throws {
        for swap in [false, true] {
            let assigned = [a, b].enumerated().map { offset, item in
                ApplicationFlowPlan.Identity(identifier: item.identifier, sources: item.sources,
                    delivery: ((offset == 0) != swap) ? .direct : .system)
            }
            let plan = ApplicationFlowPlan(applications: assigned, interfaceIndex: 7)
            let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
            var lease = ApplicationFlowLease(session: id, now: .now)
            try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(request)), now: .now)
            let index = try XCTUnwrap(lease.sources)
            let policy = try ExternalFlowPolicy(rulesWire: plan.rules)
            XCTAssertEqual(plan.rules.rules.map(\.applicationIdentifier), [swap ? b.identifier : a.identifier])
            for (slot, app) in assigned.enumerated() {
                let source = app.sources[0]
                let result = index.match(identifier: source.identifier, code: source.code)
                XCTAssertEqual(result.slot, slot)
                let direct = app.delivery == .direct
                XCTAssertEqual(result.owner, direct ? app.identifier : nil)
                for endpoint: String? in ["192.0.2.1", nil] {
                    let descriptor = ExternalFlowDescriptor(sourceAppSigningIdentifier: result.owner ?? source.identifier,
                        remoteHostname: nil, remoteEndpointHost: endpoint)
                    XCTAssertEqual(ExternalFlowRelayGate.decide(policy: result.owner == nil ? nil : policy,
                        paused: false, descriptor: descriptor, hasInterface: true), direct ? .relay : .passThrough)
                    if !direct { XCTAssertEqual(policy.evaluate(descriptor), .systemDefault) }
                }
                XCTAssertNil(index.match(identifier: source.identifier, code: Data()).slot)
            }
            XCTAssertEqual(index.match(identifier: "not.selected", code: aCode), .unselected)
        }
        let observe = ApplicationFlowPlan.Identity(identifier: a.identifier, sources: a.sources, delivery: .system)
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [observe], interfaceIndex: 7).validated())
    }

    func testResolversAreBoundedAndOnlyForScopedSessions() throws {
        func plan(_ resolvers: [UInt32], scoped: Bool = true) -> ApplicationFlowPlan {
            .init(applications: [a], interfaceIndex: 7, scoped: scoped, resolvers: resolvers)
        }
        for good in [[], [1], Array(1...16)] as [[UInt32]] { XCTAssertNoThrow(try plan(good).validated()) }
        XCTAssertThrowsError(try plan(Array(1...17)).validated())
        XCTAssertThrowsError(try plan([1, 1]).validated())
        XCTAssertThrowsError(try plan([1], scoped: false).validated())
        // Each side of a mixed update refuses the other instead of ignoring the list.
        let text = String(decoding: try JSONEncoder().encode(ApplicationFlowRequest(session: id, sequence: 0, plan: plan([1]))), as: UTF8.self)
        for key in ["resolvers", "refused"] {
            XCTAssertThrowsError(try ApplicationFlowRequest.read(Data(text.replacingOccurrences(of: key, with: "older").utf8)))
        }
    }

    func testRefusalsAreBoundedTogetherWithGrants() throws {
        func accept(_ granted: [UInt32], _ refused: [UInt32], scoped: Bool = true) throws {
            var lease = ApplicationFlowLease(session: id, now: .now)
            try lease.accept(.init(session: id, sequence: 0, plan: .init(applications: [a], interfaceIndex: 7, scoped: scoped)), now: .now)
            try lease.accept(.init(session: id, sequence: 1, granted: granted, refused: refused), now: .now)
        }
        XCTAssertNoThrow(try accept([1, 2, 3], [4, 5, 6, 7, 8]))
        XCTAssertNoThrow(try accept([], [1]))
        XCTAssertThrowsError(try accept([1, 2, 3, 4], [5, 6, 7, 8, 9]))
        XCTAssertThrowsError(try accept([1], [1]))
        XCTAssertThrowsError(try accept([], [1], scoped: false))
    }

    func testV5DoesNotDecodeImplicitDirectOrAcceptSystemResponses() throws {
        let other = ApplicationFlowPlan.Identity(identifier: b.identifier, sources: b.sources, delivery: .system)
        let plan = ApplicationFlowPlan(applications: [a, other], interfaceIndex: 7)
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        let encoded = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        for broken in [encoded.replacingOccurrences(of: "assignments", with: "applications"),
                       encoded.replacingOccurrences(of: "delivery", with: "obsolete"),
                       encoded.replacingOccurrences(of: "system", with: "unknown")] {
            XCTAssertThrowsError(try ApplicationFlowRequest.read(Data(broken.utf8)))
        }
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = 2
        report.record(transport: .tcp, category: .other, hasSource: true, hasHostname: false, applicationMatched: true)
        report.record(transport: .udp, category: .other, hasSource: true, hasHostname: false)
        func verify(_ hits: [Int], _ responses: [Int]) throws {
            let reply = ApplicationFlowReply(request: request, report: report, sourceHits: hits, respondingFlows: responses)
            _ = try reply.verified(for: request, plan: plan)
        }
        XCTAssertThrowsError(try verify([1, 1], [1, 0]))
        report.relayStarted = 1
        try verify([1, 1], [1, 0])
        for responses in [[1], [0, 1], [2, 0], [-1, 0], [Int.max, Int.max]] {
            XCTAssertThrowsError(try verify([1, 1], responses))
        }
        XCTAssertThrowsError(try verify([1, 2], [1, 0]))
        XCTAssertThrowsError(try verify([0, 1], [0, 0]))
    }

    #if os(macOS)
    func testSingleAddressReleaseKeepsOtherOwnersAndPendingRequests() throws {
        let queue = ApplicationRouteQueue(), now = ContinuousClock.now
        let shared = UUID(), other = UUID(), pending = UUID()
        XCTAssertFalse(try queue.submit(1, flow: shared, now: now))
        XCTAssertFalse(try queue.submit(1, flow: other, now: now))
        XCTAssertFalse(try queue.submit(2, flow: other, now: now))
        XCTAssertEqual(try queue.advance(granted: [], now: now).requested, [1, 2])
        _ = try queue.advance(granted: [1, 2], now: now)
        XCTAssertFalse(try queue.submit(3, flow: pending, now: now))
        queue.finished(pending, address: 3, now: now)
        queue.finished(other, address: 1, now: now)
        queue.finished(other, address: 1, now: now)
        XCTAssertTrue(try queue.advance(granted: [], now: now + .seconds(16)).isEmpty)
        queue.finished(shared, address: 1, now: now + .seconds(17))
        XCTAssertEqual(try queue.advance(granted: [], now: now + .seconds(33)).released, [1])
        queue.finished(other, now: now + .seconds(34))
        XCTAssertEqual(try queue.advance(granted: [], now: now + .seconds(50)).released, [2])
    }

    func testLocalAndUnusableAddressesDoNotRequestGrants() async throws {
        let queue = ApplicationRouteQueue()
        try await queue.require(.hostPort(host: "192.168.1.1", port: 443), flow: UUID())
        for ip in ["127.0.0.1", "198.18.0.1", "224.0.0.1"] {
            do {
                try await queue.require(.hostPort(host: NWEndpoint.Host(ip), port: 443), flow: UUID())
                XCTFail("Unroutable address accepted")
            } catch ApplicationFlowError.unavailable {}
        }
        XCTAssertTrue(try queue.advance(granted: []).isEmpty)
    }

    func testApplicationScopeBatchesAreOrderedDeduplicatedAndBounded() throws {
        let queue = ApplicationRouteQueue()
        for i in 1...10 { XCTAssertFalse(try queue.submit(UInt32(i))) }
        XCTAssertFalse(try queue.submit(2))
        let first = try queue.advance(granted: []).requested
        XCTAssertEqual(first, Array(1...8))
        XCTAssertThrowsError(try queue.advance(granted: first.reversed()))
        XCTAssertFalse(try queue.submit(3))
        XCTAssertEqual(try queue.advance(granted: first).requested, [9, 10])
        XCTAssertTrue(try queue.submit(3))
        XCTAssertThrowsError(try queue.advance(granted: first))
        queue.stop()
        XCTAssertThrowsError(try queue.submit(3))
        let overflow = ApplicationRouteQueue()
        let waiting = UInt32(ApplicationRouteQueue.waitingLimit)
        for i in 1...waiting { XCTAssertFalse(try overflow.submit(i)) }
        let refused = UUID()
        XCTAssertThrowsError(try overflow.submit(waiting + 1, flow: refused)) { XCTAssertTrue($0 is ApplicationRouteQueue.Busy) }
        // One refused flow leaves the session and every waiting flow intact.
        XCTAssertFalse(try overflow.submit(waiting))
        XCTAssertEqual(try overflow.advance(granted: []).requested, Array(1...8))
        overflow.finished(refused)
        XCTAssertEqual(try overflow.advance(granted: Array(1...8)).requested, Array(9...16))
    }

    private let capacity = UInt32(ApplicationRouteQueue.capacity)
    private var extra: UInt32 { capacity + 1 }

    /// Fill every address beside the pinned handshake, all in use. More of them than
    /// may wait at once, so they are requested in turn.
    private func fullQueue(_ flows: [UInt32: UUID]) throws -> ApplicationRouteQueue {
        let queue = ApplicationRouteQueue()
        var granted: [UInt32] = []
        for (address, flow) in flows {
            XCTAssertFalse(try queue.submit(address, flow: flow))
            granted = try queue.advance(granted: granted).requested
        }
        granted = try queue.advance(granted: granted).requested
        XCTAssertTrue(granted.isEmpty)
        XCTAssertTrue(try flows.keys.allSatisfy { try queue.submit($0) })
        return queue
    }

    func testPinnedAddressCanUseTheLastBatchWithoutDisplacingAnotherHost() throws {
        let pinned: UInt32 = 0xdf050505
        for position in 0...5 {
            let flows = Dictionary(uniqueKeysWithValues: (1...(capacity - 2)).map { ($0, UUID()) })
            let queue = try fullQueue(flows)
            var pending = Array((extra + 1)...(extra + 5))
            pending.insert(pinned, at: position)
            for ip in pending { XCTAssertFalse(try queue.submit(ip, flow: UUID())) }
            let batch = try queue.advance(granted: [])
            XCTAssertEqual(batch.requested, pending.filter { $0 == pinned || $0 <= extra + 2 })
            XCTAssertTrue(try queue.advance(granted: batch.requested).isEmpty)
            for ip in 1...3 { queue.finished(try XCTUnwrap(flows[UInt32(ip)]), address: UInt32(ip)) }
            let next = try queue.advance(granted: [])
            XCTAssertEqual(next.requested, [extra + 3, extra + 4, extra + 5])
            XCTAssertEqual(Set(next.released), [1, 2, 3])
        }
    }

    func testExpiredRefusalDoesNotRejectTheNextWaiterBeforeAReply() async throws {
        let queue = ApplicationRouteQueue(), old = ContinuousClock.now - .seconds(61)
        _ = try queue.submit(7, now: old)
        XCTAssertEqual(try queue.advance(granted: [], now: old).requested, [7])
        _ = try queue.advance(granted: [], refused: [7], now: old)
        let answers = Answers()
        queue.hold(for: .seconds(1)) { answers.add($0) }
        let flow = Task { try await queue.acquire(7, flow: UUID(), within: .seconds(2)) }
        let requests = await answers.wait(1)
        XCTAssertEqual(requests.compactMap { $0?.requested }, [[7]])
        _ = try queue.advance(granted: [7])
        try await flow.value
    }

    func testFullTableMakesOnlyTheNewFlowWait() throws {
        let flows = Dictionary(uniqueKeysWithValues: (1...capacity).map { ($0, UUID()) })
        let queue = try fullQueue(flows)
        let late = UUID()
        XCTAssertFalse(try queue.submit(extra, flow: late))
        for _ in 0..<3 {
            let update = try queue.advance(granted: [])
            XCTAssertTrue(update.requested.isEmpty && update.released.isEmpty)
        }
        // The handshake address is already held, so it needs no free slot.
        XCTAssertFalse(try queue.submit(0xdf050505, flow: late))
        XCTAssertEqual(try queue.advance(granted: []).requested, [0xdf050505])
        XCTAssertTrue(try queue.advance(granted: [0xdf050505]).requested.isEmpty)
        queue.finished(try XCTUnwrap(flows[7]))
        let update = try queue.advance(granted: [])
        XCTAssertEqual(update.released, [7])
        XCTAssertEqual(update.requested, [extra])
        XCTAssertTrue(try queue.advance(granted: [extra]).requested.isEmpty)
        XCTAssertTrue(try queue.submit(extra, flow: late))
    }

    func testAddressPressureStartsBeforeTheTableIsFull() throws {
        let queue = ApplicationRouteQueue()
        let last = UUID()
        let pressure = UInt32(ApplicationRouteQueue.pressure)
        XCTAssertLessThan(pressure, capacity)
        var granted: [UInt32] = []
        for address in 1..<pressure {
            XCTAssertFalse(try queue.submit(address, flow: UUID()))
            granted = try queue.advance(granted: granted).requested
        }
        XCTAssertFalse(queue.underPressure)
        XCTAssertFalse(try queue.submit(pressure, flow: last))
        XCTAssertTrue(queue.underPressure)
        for _ in 0..<2 { granted = try queue.advance(granted: granted).requested }
        XCTAssertTrue(queue.underPressure)
        // An address without users is free to withdraw and is no pressure.
        queue.finished(last)
        XCTAssertFalse(queue.underPressure)
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ApplicationRouteQueue.Update?] = []
        var all: [ApplicationRouteQueue.Update?] { lock.withLock { list } }
        func add(_ update: ApplicationRouteQueue.Update?) { lock.withLock { list.append(update) } }
        func wait(_ count: Int) async -> [ApplicationRouteQueue.Update?] {
            for _ in 0..<400 where all.count < count { try? await Task.sleep(for: .milliseconds(5)) }
            return all
        }
    }

    // ADR-EX-FLOW-14
    func testHeldMessageIsAnsweredOnceWhenAnAddressIsNeeded() throws {
        let queue = ApplicationRouteQueue(), answers = Answers()
        XCTAssertTrue(try queue.advance(granted: []).isEmpty)
        queue.hold(for: .seconds(60), answers.add)
        XCTAssertTrue(answers.all.isEmpty)
        XCTAssertFalse(try queue.submit(9))
        // Synchronous: the reply leaves with the request, not with the next poll.
        XCTAssertEqual(answers.all.map { $0?.requested }, [[9]])
        XCTAssertFalse(try queue.submit(10))
        queue.wake()
        XCTAssertEqual(answers.all.count, 1)
        // The batch in the answer is the one that must be acknowledged.
        XCTAssertThrowsError(try queue.advance(granted: [10]))
        XCTAssertEqual(try queue.advance(granted: [9]).requested, [10])
    }

    func testAddressThatArrivedBeforeTheHoldIsNotLeftWaiting() throws {
        let queue = ApplicationRouteQueue(), answers = Answers()
        _ = try queue.advance(granted: [])
        XCTAssertFalse(try queue.submit(9))
        queue.hold(for: .seconds(60), answers.add)
        XCTAssertEqual(answers.all.map { $0?.requested }, [[9]])
    }

    func testHeldMessageEndsAtItsLimitOnWakeAndOnStop() async throws {
        let queue = ApplicationRouteQueue(), answers = Answers()
        queue.hold(for: .milliseconds(30), answers.add)
        var all = await answers.wait(1)
        XCTAssertEqual(all.map { $0?.isEmpty }, [true])
        queue.hold(for: .seconds(60), answers.add)
        queue.wake()
        XCTAssertEqual(answers.all.count, 2)
        // A message the app gave up on gets no batch that nobody would grant.
        queue.hold(for: .seconds(60), answers.add)
        _ = try queue.advance(granted: [])
        XCTAssertEqual(answers.all.count, 3)
        XCTAssertNil(answers.all[2])
        queue.hold(for: .seconds(60), answers.add)
        queue.stop()
        queue.hold(for: .seconds(60), answers.add)
        try await Task.sleep(for: .milliseconds(60))
        all = answers.all
        XCTAssertEqual(all.count, 5)
        XCTAssertNil(all[3])
        XCTAssertNil(all[4])
    }

    func testQuietAddressIsHandedOverWhileAMessageIsHeld() throws {
        let flows = Dictionary(uniqueKeysWithValues: (1...capacity).map { ($0, UUID()) })
        let queue = try fullQueue(flows), answers = Answers()
        XCTAssertFalse(try queue.submit(extra, flow: UUID()))
        XCTAssertTrue(try queue.advance(granted: []).isEmpty)
        queue.hold(for: .seconds(60), answers.add)
        XCTAssertTrue(answers.all.isEmpty)
        queue.finished(try XCTUnwrap(flows[5]))
        XCTAssertEqual(answers.all.map { $0?.released }, [[5]])
        XCTAssertEqual(answers.all.map { $0?.requested }, [[extra]])
    }

    func testEveryWaiterOfAGrantedAddressContinuesAndOthersStay() async throws {
        let queue = ApplicationRouteQueue(), answers = Answers()
        queue.hold(for: .seconds(60), answers.add)
        let first = (0..<20).map { _ in Task { try await queue.acquire(7, flow: UUID()) } }
        let other = Task { try await queue.acquire(8, flow: UUID()) }
        let asked = await answers.wait(1)
        var update = try XCTUnwrap(asked.first ?? nil)
        for _ in 0..<200 {
            update = try queue.advance(granted: update.requested)
            if update.requested.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        for task in first { try await task.value }
        try await other.value
    }

    /// ADR-EX-FLOW-16: the service has no direct route for an address.
    func testARefusedAddressEndsOnlyItsOwnFlows() async throws {
        let queue = ApplicationRouteQueue(), began = ContinuousClock.now
        let bad = (0..<3).map { _ in Task { try await queue.acquire(7, flow: UUID(), within: .seconds(30)) } }
        let good = Task { try await queue.acquire(8, flow: UUID(), within: .seconds(30)) }
        var update = ApplicationRouteQueue.Update()
        for _ in 0..<200 {
            update = try queue.advance(granted: update.requested.filter { $0 != 7 }, refused: update.requested.filter { $0 == 7 })
            if update.requested.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        for task in bad {
            do { try await task.value; XCTFail("Refusal lost") } catch { XCTAssertTrue(error is ApplicationRouteQueue.Refused) }
        }
        try await good.value
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(5))
        // Answered from memory for a while, then the service is asked again.
        XCTAssertThrowsError(try queue.submit(7, flow: UUID())) { XCTAssertTrue($0 is ApplicationRouteQueue.Refused) }
        XCTAssertTrue(try queue.submit(8, flow: UUID()))
        XCTAssertFalse(try queue.submit(7, flow: UUID(), now: .now + .seconds(61)))
        XCTAssertEqual(try queue.advance(granted: []).requested, [7])
    }

    func testARefusalAnswersExactlyTheLastBatch() throws {
        let queue = ApplicationRouteQueue()
        for i in 1...3 { XCTAssertFalse(try queue.submit(UInt32(i))) }
        XCTAssertEqual(try queue.advance(granted: []).requested, [1, 2, 3])
        for (granted, refused) in [([1, 2], []), ([1, 2, 3], [3]), ([1, 2], [4]), ([2, 1], [3]), ([1], [2, 2])] as [([UInt32], [UInt32])] {
            XCTAssertThrowsError(try queue.advance(granted: granted, refused: refused))
        }
        XCTAssertTrue(try queue.advance(granted: [1, 3], refused: [2]).isEmpty)
        XCTAssertTrue(try queue.submit(3))
        XCTAssertThrowsError(try queue.submit(2))
    }

    func testResolverAddressIsReadFromTheEndpoint() {
        XCTAssertEqual(ApplicationRouteQueue.address(of: .hostPort(host: "8.8.8.8", port: 443)), 0x08080808)
        XCTAssertNil(ApplicationRouteQueue.address(of: .hostPort(host: "dns.google", port: 443)))
        XCTAssertNil(ApplicationRouteQueue.address(of: .hostPort(host: "::1", port: 443)))
    }

    func testCancelledStoppedAndRefusedWaitersEndAtOnce() async throws {
        for stop in [false, true] {
            let queue = ApplicationRouteQueue(), began = ContinuousClock.now
            let task = Task { try await queue.acquire(7, flow: UUID(), within: .seconds(30)) }
            try await Task.sleep(for: .milliseconds(20))
            if stop { queue.stop() } else { task.cancel() }
            do { try await task.value; XCTFail("No grant was given") }
            catch { XCTAssertEqual(error is CancellationError, !stop) }
            XCTAssertLessThan(ContinuousClock.now - began, .seconds(5))
        }
        let queue = ApplicationRouteQueue()
        let early = Task { withUnsafeCurrentTask { $0?.cancel() }; try await queue.acquire(7, flow: UUID()) }
        do { try await early.value; XCTFail("Cancelled before waiting") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testTimedOutAddressIsWithdrawnAndRefusedOnlyForItsFlow() async throws {
        let queue = try fullQueue(Dictionary(uniqueKeysWithValues: (1...capacity).map { ($0, UUID()) }))
        do {
            try await queue.acquire(extra, flow: UUID(), within: .milliseconds(100))
            XCTFail("No address was free")
        } catch { XCTAssertTrue(error is ApplicationRouteQueue.Busy) }
        // Nothing may be requested later for a flow that has given up.
        for i in 1...8 { queue.finished(UUID(), now: .now + .seconds(i)) }
        XCTAssertTrue(try queue.advance(granted: []).requested.isEmpty)
        try await queue.acquire(5, flow: UUID(), within: .milliseconds(100))
    }

    func testUnansweredUDPCompletionIsNeutralForPathHealth() {
        let c = ProbeCounters()
        c.recordRulesLoaded(1, slots: 1)
        func finish(_ outcome: ExternalFlowRelayOutcome, delivered: Bool = false) {
            let flow = UUID()
            c.record(.udp, source: "a", hasHostname: false, slot: 0)
            c.recordRelayUDPStarted(id: flow)
            if delivered { c.responseHandler(slot: 0, id: flow)?(.now) }
            c.recordRelayUDPEnded(outcome, id: flow, at: .now + .seconds(31))
        }
        for _ in 0..<4 { finish(.failed) }
        finish(.completed, delivered: true)
        for _ in 0..<4 { finish(.failed); finish(.completed) }
        XCTAssertFalse(c.pathQuestion())
        finish(.failed)
        XCTAssertTrue(c.pathQuestion())
        XCTAssertEqual(c.snapshot().relayUDPCompleted, 5)
    }

    func testIdleRemovalWaitsForLastFlowAndReentryNeedsNewGrant() throws {
        let queue = ApplicationRouteQueue()
        let a = UUID(), b = UUID(), time = ContinuousClock.now
        XCTAssertFalse(try queue.submit(10, flow: a))
        XCTAssertEqual(try queue.advance(granted: []).requested, [10])
        _ = try queue.advance(granted: [10])
        XCTAssertTrue(try queue.submit(10, flow: b))
        queue.finished(a, now: time)
        XCTAssertTrue(try queue.advance(granted: [], now: time + .seconds(90)).released.isEmpty)
        queue.finished(b, now: time + .seconds(91))
        XCTAssertTrue(try queue.advance(granted: [], now: time + .seconds(100)).released.isEmpty)
        XCTAssertEqual(try queue.advance(granted: [], now: time + .seconds(107)).released, [10])
        XCTAssertFalse(try queue.submit(10, flow: a))
        XCTAssertEqual(try queue.advance(granted: []).requested, [10])
    }

    func testNoImplicitScopedGrantsAndNoBatchInReport() throws {
        var lease = ApplicationFlowLease(session: id, now: .now)
        try lease.accept(.init(session: id, sequence: 0, plan: plan), now: .now)
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 1, granted: [1]), now: .now))
        let request = ApplicationFlowRequest(session: id, sequence: 1)
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = 2
        let reply = ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0],
                                         respondingFlows: [0, 0], requested: [123456789])
        XCTAssertThrowsError(try reply.verified(for: request, plan: plan))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(reply.report), as: UTF8.self).contains("123456789"))
    }

    func testPartialTimeoutsDoNotTripWhileOtherDestinationsRespond() {
        let now = ContinuousClock.now
        var cold = ApplicationRelayHealth()
        for _ in 0..<4 { cold.finish(.failed, delivered: false, at: now) }
        XCTAssertFalse(cold.take())
        for _ in 0..<6 { cold.finish(.failed, delivered: false, at: now) }
        XCTAssertTrue(cold.take())
        XCTAssertFalse(cold.take()) // One question, however many more fail meanwhile.
        XCTAssertFalse(cold.stopped)
        cold.path(answers: false, at: now)
        XCTAssertTrue(cold.stopped)
        cold.response(at: now)
        cold.path(answers: true, at: now)
        XCTAssertTrue(cold.stopped)
        var active = ApplicationRelayHealth()
        active.response(at: now)
        for t in [1, 2, 3, 5, 8, 11, 16, 24, 29] {
            active.finish(.failed, delivered: false, at: now + .seconds(t))
            XCTAssertFalse(active.take())
        }
        active.response(at: now + .seconds(29))
        for _ in 0..<4 { active.finish(.failed, delivered: false, at: now + .seconds(59)) }
        XCTAssertFalse(active.take())
        active.finish(.failed, delivered: false, at: now + .seconds(59))
        XCTAssertTrue(active.take())
    }

    /// ADR-EX-FLOW-15: a quiet session with a few unreachable sites goes on.
    func testPathThatAnswersKeepsAQuietSessionAndIsAskedAgainLater() {
        let now = ContinuousClock.now
        var health = ApplicationRelayHealth()
        func fail(_ count: Int, _ second: Double) {
            for _ in 0..<count { health.finish(.failed, delivered: false, at: now + .seconds(second)) }
        }
        fail(5, 0)
        XCTAssertTrue(health.take())
        health.path(answers: true, at: now + .seconds(1))
        XCTAssertFalse(health.stopped)
        // The answer counts like a response: no second question within 30 seconds.
        fail(40, 30.9)
        XCTAssertFalse(health.take())
        fail(1, 31)
        XCTAssertTrue(health.take())
        // A response during the question settles it, whatever the path says later.
        health.response(at: now + .seconds(32))
        health.path(answers: false, at: now + .seconds(34))
        XCTAssertFalse(health.stopped)
        fail(5, 63)
        XCTAssertTrue(health.take())
        health.path(answers: false, at: now + .seconds(66))
        XCTAssertTrue(health.stopped)
    }

    /// Reproduced on the code before EX-FLOW-13: only the first response of a
    /// flow counted, so five failed background requests ended the session in the
    /// middle of a download.
    func testRunningTransferKeepsTheSessionWhileOtherConnectionsFail() throws {
        let c = ProbeCounters(), start = ContinuousClock.now
        c.recordRulesLoaded(1, slots: 1)
        func begin() -> UUID {
            let flow = UUID()
            c.record(.tcp, source: "a", hasHostname: false, slot: 0)
            c.recordRelayStarted(id: flow)
            return flow
        }
        let download = begin()
        let deliver = try XCTUnwrap(c.responseHandler(slot: 0, id: download))
        for t in stride(from: 0, through: 35, by: 5) { deliver(start + .seconds(t)) }
        for t in 35..<45 { c.recordRelayEnded(.failed, id: begin(), at: start + .seconds(t)) }
        XCTAssertFalse(c.pathQuestion())
        XCTAssertEqual(c.reply(.init(session: id, sequence: 1)).respondingFlows, [1])
        // Once nothing arrives any more, the same failures question the path.
        for t in 66..<71 { c.recordRelayEnded(.failed, id: begin(), at: start + .seconds(t)) }
        XCTAssertTrue(c.pathQuestion())
    }

    func testApplicationFailuresLatchAcrossProtocolsAndResetOnlyInANewSession() throws {
        let c = ProbeCounters()
        let legacy = ProbeCounters()
        c.recordRulesLoaded(2, slots: 2)
        let policy = try ExternalFlowPolicy(rulesWire: plan.rules)
        let evaluation = policy.evaluateWithDiagnostics(
            .init(sourceAppSigningIdentifier: a.identifier, remoteHostname: nil, destinationIPv4: nil))
        func finish(_ outcome: ExternalFlowRelayOutcome, udp: Bool = false, delivered: Bool = false) {
            let flow = UUID()
            c.record(udp ? .udp : .tcp, source: a.identifier, hasHostname: false, evaluation: evaluation, slot: 0)
            if udp { c.recordRelayUDPStarted(id: flow) } else { c.recordRelayStarted(id: flow) }
            if delivered { c.responseHandler(slot: 0, id: flow)?(.now) }
            if udp { c.recordRelayUDPEnded(outcome, id: flow, at: .now + .seconds(31)) } else { c.recordRelayEnded(outcome, id: flow) }
        }
        for _ in 0..<4 { finish(.failed) }
        finish(.failed, delivered: true)
        for _ in 0..<4 { finish(.failed, udp: true) }
        XCTAssertFalse(c.pathQuestion())
        finish(.completed)
        let closedID = UUID()
        c.record(.udp, source: a.identifier, hasHostname: false, evaluation: evaluation, slot: 0)
        c.recordRelayUDPStarted(id: closedID)
        let late = c.responseHandler(slot: 0, id: closedID)
        c.recordRelayUDPEnded(.cancelled, id: closedID)
        for _ in 0..<4 { finish(.failed) }
        late?(.now)
        finish(.cancelled)
        XCTAssertFalse(c.pathQuestion())
        finish(.failed, udp: true)
        XCTAssertTrue(c.pathQuestion())
        XCTAssertFalse(c.stoppedForFailures)
        c.path(answers: false)
        XCTAssertTrue(c.stoppedForFailures)
        finish(.completed, delivered: true)
        XCTAssertTrue(c.stoppedForFailures)
        let request = ApplicationFlowRequest(session: id, sequence: 1)
        let reply = c.reply(request)
        XCTAssertTrue(reply.stoppedForFailures)
        XCTAssertNoThrow(try reply.verified(for: request, plan: plan))
        for _ in 0..<10 {
            let flow = UUID()
            legacy.recordRelayStarted(id: flow)
            legacy.recordRelayEnded(.failed, id: flow)
        }
        XCTAssertFalse(legacy.pathQuestion())
        XCTAssertFalse(legacy.stoppedForFailures)
        XCTAssertFalse(ProbeCounters().stoppedForFailures)
    }

    func testProviderCountersSeparateObservedAndDirectSlotsAcrossSessions() throws {
        let control = ApplicationFlowPlan.Identity(identifier: b.identifier, sources: b.sources, delivery: .system)
        let plan = ApplicationFlowPlan(applications: [control, a], interfaceIndex: 7)
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        let index = try plan.sourceIndex()
        let policy = try ExternalFlowPolicy(rulesWire: plan.rules)
        let old = ProbeCounters()
        let next = ProbeCounters()
        let flow = UUID()
        for counters in [old, next] {
            counters.recordRulesLoaded(2, slots: 2)
            for source in [a.sources[0], b.sources[0], b.sources[0]] {
                let match = index.match(identifier: source.identifier, code: source.code)
                let evaluation = match.owner.map { owner in
                    policy.evaluateWithDiagnostics(.init(sourceAppSigningIdentifier: owner, remoteHostname: nil, destinationIPv4: nil))
                }
                counters.record(.tcp, source: source.identifier, hasHostname: false, evaluation: evaluation, slot: match.slot)
            }
            counters.recordRelayStarted(id: flow)
        }
        let deliver = try XCTUnwrap(old.responseHandler(slot: 1, id: flow))
        deliver(.now)
        deliver(.now)
        old.recordRelayEnded(.completed, id: flow)
        let reply = try JSONDecoder().decode(ApplicationFlowReply.self, from: JSONEncoder().encode(old.reply(request)))
        XCTAssertEqual(try reply.verified(for: request, plan: plan).applicationMatches, 1)
        XCTAssertEqual(reply.sourceHits, [2, 1])
        XCTAssertEqual(reply.respondingFlows, [0, 1])
        XCTAssertEqual(next.reply(request).respondingFlows, [0, 0])
        XCTAssertNil(next.responseHandler(slot: nil, id: flow))
    }
    #endif

    func testIPv4ProxyPrefixesAreAlignedAndDoNotOverlap() {
        for byte in 0...255 {
            let matches = ApplicationFlowPlan.ipv4Networks.filter { first, prefix in
                let span = 1 << (8 - prefix)
                XCTAssertGreaterThan(first, 0)
                XCTAssertEqual(first % span, 0)
                return (first..<(first + span)).contains(byte)
            }
            XCTAssertEqual(matches.count, byte == 0 || byte == 127 || byte >= 224 ? 0 : 1)
        }
    }

    func testSameDestinationDifferentApplicationsAndChangedBinary() throws {
        let policy = try ExternalFlowPolicy(rulesWire: plan.validated().rules)
        let index = try plan.sourceIndex()
        func gate(_ identity: ApplicationFlowPlan.Source, endpoint: String?) -> ExternalFlowRelayGate.Decision {
            let descriptor = ExternalFlowDescriptor(sourceAppSigningIdentifier: identity.identifier,
                remoteHostname: nil, remoteEndpointHost: endpoint)
            return ExternalFlowRelayGate.decide(
                policy: index.match(identifier: identity.identifier, code: identity.code).owner != nil ? policy : nil,
                paused: false, descriptor: descriptor, hasInterface: true)
        }
        for endpoint: String? in ["192.0.2.4", nil] {
            XCTAssertEqual(gate(a.sources[0], endpoint: endpoint), .relay)
            XCTAssertEqual(gate(b.sources[0], endpoint: endpoint), .relay)
            XCTAssertEqual(gate(.init(identifier: a.identifier, code: bCode), endpoint: endpoint), .passThrough)
            XCTAssertEqual(gate(.init(identifier: "example.Browser.child", code: aCode), endpoint: endpoint), .passThrough)
            XCTAssertEqual(gate(.init(identifier: "", code: Data()), endpoint: endpoint), .passThrough)
        }
    }

    func testEveryBindingIsRequiredAndInputIsBounded() throws {
        let bad: [ApplicationFlowPlan.Identity] = [
            .init(identifier: "io.github.xiaodou997.VPNSplitter.FlowProbe", code: aCode),
            .init(identifier: "bad\nID", code: aCode), .init(identifier: "ok", code: Data()), a]
        for item in bad {
            XCTAssertThrowsError(try ApplicationFlowPlan(applications: [a, item], interfaceIndex: 7).validated())
        }
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [a], interfaceIndex: 0).validated())
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [], interfaceIndex: 7).validated())
        let large = (0..<65).map { ApplicationFlowPlan.Identity(identifier: "app\($0)", code: aCode) }
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: large, interfaceIndex: 7).validated())
        XCTAssertThrowsError(try ApplicationFlowRequest.read(Data(repeating: 1, count: 32_769)))
        XCTAssertThrowsError(try ApplicationFlowRequest.read(Data("relay-resume-v1".utf8)))
    }

    func testOnlyFirstMessageInstallsAndExpiryCannotBeReversed() throws {
        let t = ContinuousClock.now
        var lease = ApplicationFlowLease(session: id, now: t)
        let begin = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 0), now: t))
        XCTAssertThrowsError(try lease.accept(.init(session: UUID(), sequence: 0, plan: plan), now: t))
        XCTAssertNil(lease.plan)
        try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(begin)), now: t)
        XCTAssertEqual(lease.plan, plan)
        XCTAssertThrowsError(try lease.accept(begin, now: t))
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 2), now: t))
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 1, plan: plan), now: t))
        try lease.accept(.init(session: id, sequence: 1), now: t + .seconds(8))
        XCTAssertFalse(lease.expired(at: t + .seconds(17)))
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 2), now: t + .seconds(18)))
        var waiting = ApplicationFlowLease(session: id, now: t)
        XCTAssertThrowsError(try waiting.accept(begin, now: t + .seconds(15)))
    }

    func testComponentHitsUseVerifiedPositionsAndMatchAggregateAcrossRenewals() throws {
        let request = ApplicationFlowRequest(session: id, sequence: 1)
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = 2
        report.record(transport: .udp, category: .other, hasSource: true, hasHostname: false, applicationMatched: true)
        func check(_ hits: [Int]) throws {
            let reply = ApplicationFlowReply(request: request, report: report, sourceHits: hits, respondingFlows: [0, 0])
            _ = try reply.verified(for: request, plan: plan)
        }
        try check([0, 1])
        for bad in [[1], [0, 0], [-1, 2], [1, 1], [Int.max, Int.max]] {
            XCTAssertThrowsError(try check(bad))
        }
    }

    func testReceiptIsBoundToRequestAndDoesNotExportSelections() throws {
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = 2
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        let response = ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0], respondingFlows: [0, 0])
        XCTAssertEqual(try response.verified(for: request, plan: plan), report)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains(a.identifier))
        XCTAssertThrowsError(try response.verified(for: request, plan: .init(applications: [a], interfaceIndex: 7)))
        XCTAssertThrowsError(try response.verified(for: .init(session: UUID(), sequence: 0), plan: plan))
        XCTAssertThrowsError(try response.verified(for: .init(session: id, sequence: 1), plan: plan))
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0], respondingFlows: [0, 0], unverifiedSources: 1)
            .verified(for: request, plan: plan))
        report.relayPaused = true
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0], respondingFlows: [0, 0]).verified(for: request, plan: plan))
    }
}
