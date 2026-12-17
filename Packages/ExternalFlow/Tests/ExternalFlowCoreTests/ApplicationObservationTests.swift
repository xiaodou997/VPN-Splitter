// SPDX-License-Identifier: MIT
import XCTest
import ExternalCore
import PolicyCore
import ExternalFlowWire
@testable import ExternalFlowCore

final class ApplicationObservationTests: XCTestCase {
    private let app = ExternalSavedRule(kind: .application, target: "Sample", applicationIdentifier: "org.example.sample")
    private let domain = ExternalSavedRule(kind: .domain, target: "media.example")
    private let ip = ExternalSavedRule(kind: .ipCIDR, target: "192.0.2.0/24")
    func testOnlyVisitedMissingDomainCountsOnceWithoutChangingFirstMatch() throws {
        let flow = ExternalFlowDescriptor(sourceAppSigningIdentifier: "org.example.sample",
                                          remoteHostname: nil, destinationIPv4: try IPv4Address("192.0.2.11"))
        let suffix = ExternalSavedRule(kind: .domainSuffix, target: "example.org")
        let keyword = ExternalSavedRule(kind: .domainKeyword, target: "media")
        for (rules, origin, skipped) in [([app, domain], app, false), ([ip, domain], ip, false),
                                          ([domain, suffix, keyword, app], app, true), ([keyword, ip], ip, true)] {
            let policy = try ExternalFlowPolicy(profile: .init(name: "test", rules: rules))
            let result = policy.evaluateWithDiagnostics(flow)
            XCTAssertEqual(result.decision, .direct(ruleID: origin.id))
            XCTAssertEqual(result.skippedDomain, skipped)
            XCTAssertEqual(result.matchedApplication, origin.id == app.id)
            XCTAssertEqual(result.decision, policy.evaluate(flow))
            XCTAssertEqual(ExternalFlowRelayGate.decide(match: result.decision, paused: true, hasInterface: true), .closedPaused)
            XCTAssertEqual(ExternalFlowRelayGate.decide(match: result.decision, paused: false, hasInterface: false), .refusedInterface)
        }
    }

    func testSignedApplicationWireMatchesOnlyExactIdentityForBothTransports() throws {
        let wire = ExternalFlowRulesWire(profileName: "test", rules: [
            .init(kind: .application, target: app.target, applicationIdentifier: app.applicationIdentifier)])
        let policy = try ExternalFlowPolicy(rulesWire: wire)
        for host in [nil, "192.0.2.8"] as [String?] {
            for source in ["org.example.sample", "org.example.sample.helper", "org.example.Sample", nil] as [String?] {
                let flow = ExternalFlowDescriptor(sourceAppSigningIdentifier: source, remoteHostname: nil, remoteEndpointHost: host)
                let result = policy.evaluateWithDiagnostics(flow)
                let matches = source == app.applicationIdentifier
                XCTAssertEqual(result.matchedApplication, matches)
                XCTAssertFalse(result.skippedDomain)
                XCTAssertEqual(ExternalFlowRelayGate.decide(match: result.decision, paused: false, hasInterface: true),
                               matches ? .relay : .passThrough)
            }
        }
    }

    func testHostnameMissingNeverManufacturesDomainMatch() throws {
        let policy = try ExternalFlowPolicy(profile: .init(name: "test", rules: [domain]))
        let absent = policy.evaluateWithDiagnostics(.init(sourceAppSigningIdentifier: nil, remoteHostname: nil, destinationIPv4: nil))
        XCTAssertEqual(absent.decision, .systemDefault)
        XCTAssertTrue(absent.skippedDomain)
        let present = policy.evaluateWithDiagnostics(.init(sourceAppSigningIdentifier: nil, remoteHostname: "MEDIA.Example.", destinationIPv4: nil))
        XCTAssertEqual(present.decision, .direct(ruleID: domain.id))
        XCTAssertFalse(present.skippedDomain)
        XCTAssertFalse(present.matchedApplication)
    }
}
