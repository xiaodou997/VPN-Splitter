// SPDX-License-Identifier: MIT
import ExternalFlowWire
import ExternalFlowCore
import Foundation
import XCTest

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
            let reply = ApplicationFlowReply(request: request, report: report, sourceHits: hits)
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
        let response = ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0])
        XCTAssertEqual(try response.verified(for: request, plan: plan), report)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains(a.identifier))
        XCTAssertThrowsError(try response.verified(for: request, plan: .init(applications: [a], interfaceIndex: 7)))
        XCTAssertThrowsError(try response.verified(for: .init(session: UUID(), sequence: 0), plan: plan))
        XCTAssertThrowsError(try response.verified(for: .init(session: id, sequence: 1), plan: plan))
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0], unverifiedSources: 1)
            .verified(for: request, plan: plan))
        report.relayPaused = true
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report, sourceHits: [0, 0]).verified(for: request, plan: plan))
    }
}
