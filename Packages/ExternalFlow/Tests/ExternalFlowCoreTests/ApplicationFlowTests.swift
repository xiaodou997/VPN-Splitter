// SPDX-License-Identifier: MIT
import ExternalFlowWire
import ExternalFlowCore
import Foundation
import XCTest

final class ApplicationFlowTests: XCTestCase {
    private let id = UUID()
    private let a = ApplicationFlowPlan.Identity(identifier: "example.Browser", code: Data(repeating: 2, count: 20))
    private let b = ApplicationFlowPlan.Identity(identifier: "example.Music", code: Data(repeating: 1, count: 20))
    private var plan: ApplicationFlowPlan { .init(applications: [a, b], interfaceIndex: 7) }

    func testChromeHelpersShareOneRuleOnlyAfterExactSourceMatch() throws {
        let chromeID = ApplicationFlowPlan.chrome
        let helperID = ApplicationFlowPlan.chromeHelper
        let first = Data(repeating: 3, count: 20)
        let second = Data(repeating: 4, count: 20)
        let chrome = ApplicationFlowPlan.Identity(identifier: chromeID, code: b.code, helperCodes: [first, second])
        let request = ApplicationFlowRequest(session: id, sequence: 0,
            plan: .init(applications: [a, chrome], interfaceIndex: 7))
        let now = ContinuousClock.now
        var lease = ApplicationFlowLease(session: id, now: now)
        try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(request)), now: now)
        let loaded = try XCTUnwrap(lease.plan)
        XCTAssertEqual(loaded.rules.rules.map(\.applicationIdentifier), [a.identifier, chromeID])
        let policy = try ExternalFlowPolicy(rulesWire: loaded.rules)
        for (identifier, hash) in [(chromeID, chrome.code), (helperID, first), (helperID, second)] {
            let source = loaded.match(identifier: identifier, code: hash)
            XCTAssertEqual(source, .verified(owner: chromeID))
            let descriptor = ExternalFlowDescriptor(sourceAppSigningIdentifier: source.owner, remoteHostname: nil, destinationIPv4: nil)
            XCTAssertNotEqual(policy.evaluate(descriptor), .systemDefault)
        }
        for hash in [chrome.code, a.code, Data(), Data(repeating: 5, count: 20)] {
            XCTAssertEqual(loaded.match(identifier: helperID, code: hash), .unverified)
        }
        XCTAssertEqual(loaded.match(identifier: chromeID, code: second), .unverified)
        XCTAssertEqual(plan.match(identifier: helperID, code: first), .unselected)
        for name in ["com.google.Chrome.helper.renderer", "com.google.GoogleUpdater", "com.apple.WebKit.Networking", "org.mozilla.firefox"] {
            XCTAssertEqual(loaded.match(identifier: name, code: second), .unselected)
        }
    }

    func testHelperGrantsAreBoundedAndExclusiveToChrome() throws {
        func validate(_ codes: [Data], for id: String = ApplicationFlowPlan.chrome) throws {
            let identity = ApplicationFlowPlan.Identity(identifier: id, code: a.code, helperCodes: codes)
            _ = try ApplicationFlowPlan(applications: [identity], interfaceIndex: 7).validated()
        }
        try validate([b.code])
        for codes in [[], [a.code], [b.code, b.code], [b.code, Data()], [Data(repeating: 0, count: 21)],
                      [b.code, Data(repeating: 3, count: 20), Data(repeating: 4, count: 20)]] {
            XCTAssertThrowsError(try validate(codes))
        }
        XCTAssertThrowsError(try validate([b.code], for: a.identifier))
        XCTAssertThrowsError(try validate([], for: ApplicationFlowPlan.chromeHelper))
        let legacy = """
        {"session":"\(id.uuidString)","sequence":0,"plan":{"interfaceIndex":7,
        "applications":[{"identifier":"com.google.Chrome","code":"\(a.code.base64EncodedString())"}],
        "chromeHelperCode":"\(b.code.base64EncodedString())"}}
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
        func gate(_ identity: ApplicationFlowPlan.Identity, endpoint: String?) -> ExternalFlowRelayGate.Decision {
            let descriptor = ExternalFlowDescriptor(sourceAppSigningIdentifier: identity.identifier,
                remoteHostname: nil, remoteEndpointHost: endpoint)
            return ExternalFlowRelayGate.decide(
                policy: plan.match(identifier: identity.identifier, code: identity.code).owner != nil ? policy : nil,
                paused: false, descriptor: descriptor, hasInterface: true)
        }
        for endpoint: String? in ["192.0.2.4", nil] {
            XCTAssertEqual(gate(a, endpoint: endpoint), .relay)
            XCTAssertEqual(gate(b, endpoint: endpoint), .relay)
            XCTAssertEqual(gate(.init(identifier: a.identifier, code: b.code), endpoint: endpoint), .passThrough)
            XCTAssertEqual(gate(.init(identifier: "example.Browser.child", code: a.code), endpoint: endpoint), .passThrough)
            XCTAssertEqual(gate(.init(identifier: "", code: Data()), endpoint: endpoint), .passThrough)
        }
    }

    func testEveryBindingIsRequiredAndInputIsBounded() throws {
        let bad: [ApplicationFlowPlan.Identity] = [
            .init(identifier: "io.github.xiaodou997.VPNSplitter.FlowProbe", code: a.code),
            .init(identifier: "bad\nID", code: a.code), .init(identifier: "ok", code: Data()), a]
        for item in bad {
            XCTAssertThrowsError(try ApplicationFlowPlan(applications: [a, item], interfaceIndex: 7).validated())
        }
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [a], interfaceIndex: 0).validated())
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [], interfaceIndex: 7).validated())
        let large = (0..<65).map { ApplicationFlowPlan.Identity(identifier: "app\($0)", code: a.code) }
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

    func testReceiptIsBoundToRequestAndDoesNotExportSelections() throws {
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = 2
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        let response = ApplicationFlowReply(request: request, report: report)
        XCTAssertEqual(try response.verified(for: request, count: 2), report)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains(a.identifier))
        XCTAssertThrowsError(try response.verified(for: request, count: 1))
        XCTAssertThrowsError(try response.verified(for: .init(session: UUID(), sequence: 0), count: 2))
        XCTAssertThrowsError(try response.verified(for: .init(session: id, sequence: 1), count: 2))
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report, unverifiedSources: 1)
            .verified(for: request, count: 2))
        report.relayPaused = true
        XCTAssertThrowsError(try ApplicationFlowReply(request: request, report: report).verified(for: request, count: 2))
    }
}
