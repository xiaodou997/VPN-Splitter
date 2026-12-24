// SPDX-License-Identifier: MIT
import ExternalFlowWire
import ExternalFlowCore
import Foundation
import XCTest
#if os(macOS)
@testable import ExternalFlowProvider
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
        for i in 1...64 { XCTAssertFalse(try overflow.submit(UInt32(i))) }
        XCTAssertThrowsError(try overflow.submit(65))
        XCTAssertThrowsError(try overflow.advance(granted: []))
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
        for _ in 0..<5 { cold.finish(.failed, delivered: false, at: now) }
        XCTAssertTrue(cold.stopped)
        cold.response(at: now)
        XCTAssertTrue(cold.stopped)
        var active = ApplicationRelayHealth()
        active.response(at: now)
        for t in [1, 2, 3, 5, 8, 11, 16, 24, 29] {
            active.finish(.failed, delivered: false, at: now + .seconds(t))
            XCTAssertFalse(active.stopped)
        }
        active.response(at: now + .seconds(29))
        for _ in 0..<4 { active.finish(.failed, delivered: false, at: now + .seconds(59)) }
        XCTAssertFalse(active.stopped)
        active.finish(.failed, delivered: false, at: now + .seconds(59))
        XCTAssertTrue(active.stopped)
    }

    func testApplicationFailuresLatchAcrossProtocolsAndResetOnlyInANewSession() throws {
        let c = ProbeCounters()
        let legacy = ProbeCounters()
        c.recordRulesLoaded(2, sources: 2)
        let policy = try ExternalFlowPolicy(rulesWire: plan.rules)
        let evaluation = policy.evaluateWithDiagnostics(
            .init(sourceAppSigningIdentifier: a.identifier, remoteHostname: nil, destinationIPv4: nil))
        func finish(_ outcome: ExternalFlowRelayOutcome, udp: Bool = false, delivered: Bool = false) {
            let flow = UUID()
            c.record(udp ? .udp : .tcp, source: a.identifier, hasHostname: false, evaluation: evaluation, slot: 0)
            if udp { c.recordRelayUDPStarted(id: flow) } else { c.recordRelayStarted(id: flow) }
            if delivered { c.responseHandler(slot: 0, id: flow)?() }
            if udp { c.recordRelayUDPEnded(outcome, id: flow, at: .now + .seconds(31)) } else { c.recordRelayEnded(outcome, id: flow) }
        }
        for _ in 0..<4 { finish(.failed) }
        finish(.failed, delivered: true)
        for _ in 0..<4 { finish(.failed, udp: true) }
        XCTAssertFalse(c.stoppedForFailures)
        finish(.completed)
        let closedID = UUID()
        c.record(.udp, source: a.identifier, hasHostname: false, evaluation: evaluation, slot: 0)
        c.recordRelayUDPStarted(id: closedID)
        let late = c.responseHandler(slot: 0, id: closedID)
        c.recordRelayUDPEnded(.cancelled, id: closedID)
        for _ in 0..<4 { finish(.failed) }
        late?()
        finish(.cancelled)
        XCTAssertFalse(c.stoppedForFailures)
        finish(.failed, udp: true)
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
        for counters in [old, next] {
            counters.recordRulesLoaded(2, sources: 2)
            for source in [a.sources[0], b.sources[0], b.sources[0]] {
                let match = index.match(identifier: source.identifier, code: source.code)
                let evaluation = match.owner.map { owner in
                    policy.evaluateWithDiagnostics(.init(sourceAppSigningIdentifier: owner, remoteHostname: nil, destinationIPv4: nil))
                }
                counters.record(.tcp, source: source.identifier, hasHostname: false, evaluation: evaluation, slot: match.slot)
            }
            counters.recordRelayStarted()
        }
        let deliver = try XCTUnwrap(old.responseHandler(slot: 1))
        deliver()
        old.recordRelayEnded(.completed)
        let reply = try JSONDecoder().decode(ApplicationFlowReply.self, from: JSONEncoder().encode(old.reply(request)))
        XCTAssertEqual(try reply.verified(for: request, plan: plan).applicationMatches, 1)
        XCTAssertEqual(reply.sourceHits, [2, 1])
        XCTAssertEqual(reply.respondingFlows, [0, 1])
        XCTAssertEqual(next.reply(request).respondingFlows, [0, 0])
        XCTAssertNil(next.responseHandler(slot: nil))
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
