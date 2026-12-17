// SPDX-License-Identifier: MIT
import XCTest
import PolicyCore
import ExternalCore
import ExternalFlowWire
@testable import ExternalFlowCore

final class ExternalFlowCoreTests: XCTestCase {
    func testFirstMatchAcrossApplicationDomainAndIP() throws {
        let app = ExternalSavedRule(kind: .application, target: "Chrome")
        let domain = ExternalSavedRule(kind: .domainSuffix, target: "example.com")
        let ip = ExternalSavedRule(kind: .ipCIDR, target: "198.51.100.0/24")
        let profile = ExternalSavedProfile(name: "flow", rules: [app, domain, ip])
        let policy = try ExternalFlowPolicy(profile: profile,
            applicationBindings: [.init(ruleID: app.id, signingIdentifier: "com.google.Chrome")])
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: "com.google.Chrome",
                                             remoteHostname: "other.test",
                                             destinationIPv4: try IPv4Address("198.51.100.7"))),
                       .direct(ruleID: app.id))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: "com.other",
                                             remoteHostname: "a.example.com.",
                                             destinationIPv4: nil)),
                       .direct(ruleID: domain.id))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: nil,
                                             remoteHostname: nil,
                                             destinationIPv4: try IPv4Address("198.51.100.7"))),
                       .direct(ruleID: ip.id))
    }

    func testHostnameFastPathMatchesStringSemanticsAndRuleOrder() throws {
        let rules = [ExternalSavedRule(kind: .domainSuffix, target: "example.com"),
                     ExternalSavedRule(kind: .domainKeyword, target: "foo"),
                     ExternalSavedRule(kind: .domainKeyword, target: "oo")]
        let policy = try ExternalFlowPolicy(profile: .init(name: "bench", rules: rules))
        for raw in ["foo.example.com", "notexample.com", "fooEXAMPLE.com.", "foo", "ooo", "a.b.example.com",
                    " EXAMPLE.COM... ", "\u{a0}example.com.\u{3000}", "\tfoo.org\n", "FOO.test", "网.foo.test", "foo\u{301}.org", "foo\u{0}.org", ""] {
            var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while host.hasSuffix(".") { host.removeLast() }
            let expected = rules.first { rule in
                rule.kind == .domainSuffix ? host == rule.target || host.hasSuffix("." + rule.target)
                                           : host.contains(rule.target)
            }
            let decision = policy.evaluate(.init(sourceAppSigningIdentifier: nil, remoteHostname: raw, destinationIPv4: nil))
            XCTAssertEqual(decision, expected.map { .direct(ruleID: $0.id) } ?? .systemDefault)
        }
    }

    func testMissingHostnameDoesNotPretendDomainMatch() throws {
        let domain = ExternalSavedRule(kind: .domainKeyword, target: "google")
        let policy = try ExternalFlowPolicy(profile: .init(name: "x", rules: [domain]))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: nil,
                                             remoteHostname: nil, destinationIPv4: nil)), .systemDefault)
    }

    func testApplicationRequiresStableResolvedIdentity() throws {
        let app = ExternalSavedRule(kind: .application, target: "Telegram")
        XCTAssertThrowsError(try ExternalFlowPolicy(profile: .init(name: "x", rules: [app]))) {
            XCTAssertEqual($0 as? ExternalFlowCompileError, .unresolvedApplication(app.id))
        }
        XCTAssertThrowsError(try ExternalFlowPolicy(profile: .init(name: "x", rules: [app]),
            applicationBindings: [.init(ruleID: app.id, signingIdentifier: "bad id")]))
    }

    func testSavedApplicationIdentityCompilesWithoutExternalBinding() throws {
        let app = ExternalSavedRule(kind: .application, target: "Telegram",
                                    applicationIdentifier: "org.telegram.desktop")
        let policy = try ExternalFlowPolicy(profile: .init(name: "x", rules: [app]))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: "org.telegram.desktop",
                                             remoteHostname: nil, destinationIPv4: nil)),
                       .direct(ruleID: app.id))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: "com.other",
                                             remoteHostname: nil, destinationIPv4: nil)),
                       .systemDefault)
    }

    func testDisabledApplicationDoesNotRequireBinding() throws {
        let app = ExternalSavedRule(kind: .application, target: "Telegram", enabled: false)
        let policy = try ExternalFlowPolicy(profile: .init(name: "x", rules: [app]))
        XCTAssertEqual(policy.evaluate(.init(sourceAppSigningIdentifier: "org.telegram.desktop",
                                             remoteHostname: nil, destinationIPv4: nil)), .systemDefault)
    }

    func testProbeReportContainsCountsOnly() throws {
        var report = ExternalFlowProbeReport()
        report.record(transport: .tcp, category: .browser, hasSource: true, hasHostname: true)
        report.record(transport: .udp, category: .other, hasSource: false, hasHostname: false)
        let data = try JSONEncoder().encode(report)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(ExternalFlowProbeReport.schema))
        XCTAssertFalse(text.contains("example.com"))
        XCTAssertTrue(report.appIdentityObservable); XCTAssertTrue(report.hostnameObservable)
    }
}
