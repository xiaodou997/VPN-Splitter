// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore

final class RuleTransferTests: XCTestCase {
    func testClassifierRejectsURLsAndAmbiguousNumericInputs() throws {
        XCTAssertEqual(try ExternalRuleTransfer.target(" EXAMPLE.org. ").target, "example.org")
        XCTAssertEqual(try ExternalRuleTransfer.target("192.0.2.1").target, "192.0.2.1/32")
        XCTAssertEqual(try ExternalRuleTransfer.target("192.0.2.0/24").kind, .ipCIDR)
        for value in ["", "192.0.2.300", "010.0.0.1", "203.0.113", "::1", "one", ".com",
                      "http://example.org", "test.org/file", "example.org:80", "me@test.org", "*.example.org",
                      "1.2.3.4/33", "example.org..", "a..b", "1.2.3.4.", "1.2.3.400/24"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.target(value))
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.target("192.0.2.123/24")) {
            XCTAssertEqual($0 as? RuleInputError, .normalized("192.0.2.0/24"))
        }
    }

    func testTextBOMCommentsOrderAndWholeFileRejection() throws {
        let data = Data("\u{feff}# test\r\n WWW.example.org \r\n198.51.100.4\nDOMAIN-SUFFIX,*.example.org\nAPP,Sample".utf8)
        let profile = try ExternalRuleTransfer.decode(data, plainText: true)
        XCTAssertEqual(profile.rules.map(\.kind), [.domain, .ipCIDR, .domainSuffix, .application])
        XCTAssertEqual(profile.rules.map(\.target), ["www.example.org", "198.51.100.4/32", "example.org", "Sample"])
        XCTAssertThrowsError(try profile.routeExecutionRulesText())
        XCTAssertThrowsError(try ExternalRuleTransfer.textRules("# a\n\n192.0.2.3\nbad/url")) {
            XCTAssertEqual($0 as? RuleInputError, .invalid(4))
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(Data([255, 254]), plainText: true))
    }

    func testExchangeStripsIDsAndPreservesDisabledAndUnsupportedRules() throws {
        let original = try ExternalSavedProfile(name: "样本", rules: [
            .init(kind: .domain, target: "media.example"),
            .init(kind: .application, target: "Sample", applicationIdentifier: "com.example.app", enabled: false),
            .init(kind: .domainKeyword, target: "demo", enabled: false),
            .init(target: "192.0.2.1"), .init(kind: .domainSuffix, target: "example.org")
        ]).validated()
        let data = try ExternalRuleTransfer.encode(original)
        let decoded = try ExternalRuleTransfer.decode(data, plainText: false)
        XCTAssertEqual(try ExternalRuleTransfer.encode(decoded), data)
        XCTAssertNotEqual(original.id, decoded.id)
        XCTAssertTrue(Set(decoded.rules.map(\.id)).isDisjoint(with: original.rules.map(\.id)))
        XCTAssertEqual(try decoded.routeExecutionRulesText(), "DOMAIN,media.example\n192.0.2.1/32\nDOMAIN-SUFFIX,example.org")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(doc.keys), ["format", "name", "rules"])
        var changed = decoded
        changed.rules[1].enabled = true
        let saved = try ExternalRuleTransfer.decode(ExternalRuleTransfer.encode(changed), plainText: false)
        XCTAssertThrowsError(try saved.routeExecutionRulesText())
    }

    func testRejectUnknownOrUnstructuredDocuments() throws {
        let original = ExternalSavedProfile(name: "example", rules: [.init(target: "192.0.2.1")])
        let data = try ExternalRuleTransfer.encode(original)
        var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rules = try XCTUnwrap(doc["rules"] as? [[String: Any]])
        func reject(_ fields: [String: Any]) throws {
            let proposed = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertThrowsError(try ExternalRuleTransfer.decode(proposed, plainText: false))
        }
        try reject(doc.merging(["secret": true]) { $1 })
        try reject(doc.merging(["format": "future"]) { $1 })
        rules[0]["action"] = "REJECT"
        doc["rules"] = rules
        try reject(doc)
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(Data("[Interface]".utf8), plainText: true))
    }

    func testBoundedFileAndRuleCount() throws {
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(Data(repeating: 1,
            count: ExternalProfileStore.maximumBytes + 1), plainText: false))
        let valid = (0..<64).map { "192.0.2.\($0)" }.joined(separator: "\n")
        XCTAssertEqual(try ExternalRuleTransfer.textRules(valid).count, 64)
        XCTAssertThrowsError(try ExternalRuleTransfer.textRules(valid + "\n192.0.2.199"))
        XCTAssertThrowsError(try ExternalRuleTransfer.textRules("# empty"))
    }
}
