// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore

final class DisconnectProtectionTests: XCTestCase {
    func testPrelockSurvivesArchiveDirectOffAndMasterPause() throws {
        var list = SplitList(rules: [.init(target: "203.0.113.0/24")])
        let id = list.rules[0].id
        var choice = DisconnectProtection(planID: list.id)
        try choice.setLocked(true, ruleID: id, in: list, way: .only)
        choice = try JSONDecoder().decode(DisconnectProtection.self, from: JSONEncoder().encode(choice))
        func demand(_ master: Bool = true) -> DisconnectProtection.Requirement {
            choice.requirement(firstMatch: list.rules.first(where: { $0.enabled }), in: list,
                               way: .only, masterEnabled: master)
        }
        XCTAssertEqual(demand(), .requireProtectedPath)
        XCTAssertEqual(demand(false), .inactive)
        list.rules[0].routing = .init(.direct)
        XCTAssertEqual(demand(), .inactive)
        list.rules[0].enabled = false
        list.rules[0].routing = .init(.vpn)
        XCTAssertEqual(demand(), .inactive)
        list.rules[0].enabled = true
        XCTAssertEqual(demand(), .requireProtectedPath)
        try choice.setLocked(false, ruleID: id, in: list, way: .only)
        XCTAssertEqual(demand(), .inactive)
    }

    func testFirstMatchAndStalePlan() throws {
        let app = RuleApplication(name: "Chat", identifier: "org.example.chat").rule(UUID())
        let direct = ExternalSavedRule(target: "203.0.113.4/32")
        var list = SplitList(rules: [direct, app])
        list.rules[1].routing = .init(.vpn)
        var choice = DisconnectProtection(planID: list.id)
        XCTAssertThrowsError(try choice.setLocked(true, ruleID: direct.id, in: list, way: .except))
        try choice.setLocked(true, ruleID: app.id, in: list, way: .except)
        XCTAssertEqual(choice.requirement(firstMatch: direct, in: list, way: .except, masterEnabled: true), .inactive)
        XCTAssertEqual(choice.requirement(firstMatch: list.rules[1], in: list, way: .except, masterEnabled: true), .requireProtectedPath)
        XCTAssertEqual(choice.requirement(firstMatch: app, in: list, way: .except, masterEnabled: true), .refuseUnsupported)
        XCTAssertEqual(choice.requirement(firstMatch: direct, in: SplitList(rules: list.rules), way: .except, masterEnabled: true), .refuseUnsupported)
    }

    func testUnsupportedEditCannotSilentlyDropLock() throws {
        var list = SplitList(rules: [.init(target: "203.0.113.1/32")])
        var choice = DisconnectProtection(planID: list.id)
        let id = list.rules[0].id
        try choice.setLocked(true, ruleID: id, in: list, way: .only)
        list.rules[0] = .init(id: id, kind: .domain, target: "example.org")
        XCTAssertThrowsError(try choice.setLocked(true, ruleID: id, in: list, way: .only))
        XCTAssertEqual(choice.requirement(firstMatch: list.rules[0], in: list, way: .only, masterEnabled: true), .refuseUnsupported)
    }

    func testNoOrangeOrGreenWithoutCurrentAcknowledgement() {
        let token = UUID()
        func status(_ ack: ProtectionAcknowledgement, connected: Bool = false) -> ProtectionAcknowledgement.Status {
            ack.status(generation: token, vpnConnected: connected)
        }
        XCTAssertEqual(status(.pending), .waiting)
        XCTAssertEqual(status(.unavailable), .unknown)
        XCTAssertEqual(status(.blocked(UUID())), .unknown)
        XCTAssertEqual(status(.blocked(token)), .blocked)
        XCTAssertEqual(status(.constrained(token)), .unknown)
        XCTAssertEqual(status(.constrained(UUID()), connected: true), .unknown)
        XCTAssertEqual(status(.constrained(token), connected: true), .protected)
    }
}
