// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore

final class RuleTransferTests: XCTestCase {
    func testWhatAPersonTypes() throws {
        for text in [" EXAMPLE.org. ", "https://example.org/a?b=c#d", "http://user@example.org:8080", "example.org/file", "example.org:80"] {
            let rule = try ExternalRuleTransfer.target(text)
            XCTAssertEqual(rule.target, "example.org", text); XCTAssertEqual(rule.kind, .domain, text)
        }
        XCTAssertEqual(try ExternalRuleTransfer.target("192.0.2.1").target, "192.0.2.1/32")
        XCTAssertEqual(try ExternalRuleTransfer.target("http://192.0.2.1:80/x").target, "192.0.2.1/32")
        XCTAssertEqual(try ExternalRuleTransfer.target("192.0.2.0/24").kind, .ipCIDR)
        for value in ["", "192.0.2.300", "010.0.0.1", "203.0.113", "::1", "one", ".com", "me@test.org", "1.2.3.4/33", "example.org..", "a..b",
                      "1.2.3.4.", "1.2.3.400/24", "file:///etc/hosts", "https://", "https://[2001:db8::1]/"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.target(value), value)
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.target("192.0.2.123/24")) { XCTAssertEqual($0 as? RuleInputError, .normalized("192.0.2.0/24")) }
    }

    /// A pattern must not be saved as something else than what it says.
    func testAPatternIsRefusedWithAReason() {
        for text in ["*example*", "*example.org", "www.*.org", "*.*.example.org", "https://a*.example.org/a", "192.0.2.*", "*", "example.*"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.target(text), text) {
                guard case .wildcard? = $0 as? RuleInputError else { return XCTFail("\(text) \($0)") }
                XCTAssertTrue(($0 as? RuleInputError)?.message.contains("*.example.com") == true)
            }
        }
        for text in ["*.org", "*.cn"] { XCTAssertThrowsError(try ExternalRuleTransfer.target(text)) { XCTAssertEqual($0 as? RuleInputError, .broad(text)) } }
        for text in ["*.", "*.192.0.2.1", "*.a..b", "*.-a.org"] { XCTAssertThrowsError(try ExternalRuleTransfer.target(text), text) }
    }

    func testEverythingBelowAName() throws {
        for text in ["*.example.org", " *.Example.ORG ", "https://*.example.org/a", "*.example.org."] {
            let rule = try ExternalRuleTransfer.target(text)
            XCTAssertEqual(rule.kind, .domainSuffix, text); XCTAssertEqual(rule.target, "example.org", text); XCTAssertEqual(rule.text, "*.example.org")
        }
        // Next to the name alone, which means something else.
        let rules = try ExternalRuleTransfer.targets("example.org *.example.org\n*.example.org")
        XCTAssertEqual(rules.map(\.kind), [.domain, .domainSuffix])
        let data = try ExternalRuleTransfer.encode(.init(rules: rules), way: .except), back = try ExternalRuleTransfer.decode(data, plainText: false)
        XCTAssertEqual(back.rules.map(\.text), ["example.org", "*.example.org"])
        XCTAssertNoThrow(try SplitList(rules: rules).validated())
        for target in ["org", "*.example.org", "192.0.2.1"] { XCTAssertThrowsError(try SplitList(rules: [.init(kind: .domainSuffix, target: target)]).validated(), target) }
    }

    /// Chosen from a list and not typed, and kept in a file like everything else.
    func testACountryIsSavedByItsLetters() throws {
        let rules = [ExternalSavedRule(kind: .region, target: "CN"), .init(kind: .region, target: "JP", enabled: false)]
        XCTAssertEqual(rules.map(\.text), ["中国大陆", "日本"])
        XCTAssertEqual(try ExternalSavedRule(kind: .region, target: " hk ").validated().target, "HK")
        let back = try ExternalRuleTransfer.decode(ExternalRuleTransfer.encode(.init(rules: rules), way: .only), plainText: false)
        XCTAssertEqual(back.rules.map(\.target), ["CN", "JP"]); XCTAssertEqual(back.rules.map(\.enabled), [true, false]); XCTAssertEqual(back.rules.map(\.kind), [.region, .region])
        XCTAssertNoThrow(try SplitList(rules: rules).validated())
        for code in ["", "C", "CHN", "C1", "中国", "ZZ"] { XCTAssertThrowsError(try ExternalSavedRule(kind: .region, target: code).validated(), code) }
        XCTAssertThrowsError(try ExternalRuleTransfer.target("CN"))
    }

    func testSeveralAtOnceOrNone() throws {
        let text = "\u{feff}# test, not read\r\n WWW.example.org \r\n198.51.100.4, https://a.example/x；b.example\n\nwww.example.org"
        let list = try ExternalRuleTransfer.decode(Data(text.utf8), plainText: true)
        XCTAssertNil(list.way)
        XCTAssertEqual(list.rules.map(\.target), ["www.example.org", "198.51.100.4/32", "a.example", "b.example"])
        XCTAssertThrowsError(try ExternalRuleTransfer.targets("192.0.2.3\nnot-a-name")) { XCTAssertEqual($0 as? RuleInputError, .invalid("not-a-name")) }
        XCTAssertThrowsError(try ExternalRuleTransfer.targets("# empty")) { XCTAssertEqual($0 as? RuleInputError, .empty) }
        for data in [Data([255, 254]), Data("[Interface]".utf8), Data(repeating: 65, count: PrivateFolder.maximumBytes + 1)] {
            XCTAssertThrowsError(try ExternalRuleTransfer.decode(data, plainText: true))
        }
        let many = (0..<SplitList.maximumRules).map { "10.0.\($0 / 256).\($0 % 256)" }.joined(separator: "\n")
        XCTAssertEqual(try ExternalRuleTransfer.targets(many).count, SplitList.maximumRules)
        XCTAssertThrowsError(try ExternalRuleTransfer.targets(many + "\nexample.org")) { XCTAssertEqual($0 as? RuleInputError, .tooMany) }
    }

    func testAFileKeepsTheListAndTheSwitches() throws {
        let list = SplitList(rules: [.init(kind: .domain, target: "media.example"),
                                     .init(kind: .application, target: "Sample", applicationIdentifier: "com.example.app", enabled: false),
                                     .init(kind: .ipCIDR, target: "192.0.2.1/32")])
        for way in SplitWay.allCases {
            let data = try ExternalRuleTransfer.encode(list, way: way), back = try ExternalRuleTransfer.decode(data, plainText: false)
            XCTAssertEqual(back.way, way); XCTAssertEqual(back.rules.map(\.target), list.rules.map(\.target))
            XCTAssertEqual(back.rules.map(\.enabled), [true, false, true]); XCTAssertEqual(back.rules[1].applicationIdentifier, "com.example.app")
            XCTAssertTrue(Set(back.rules.map(\.id)).isDisjoint(with: list.rules.map(\.id)))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(list.id.uuidString))
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.encode(SplitList(), way: .only))
    }

    func testFilesOfEarlierVersions() throws {
        func file(_ format: String, _ kind: String = "DOMAIN-SUFFIX") -> Data {
            Data(#"{"format":"\#(format)","name":"Old","rules":[{"kind":"\#(kind)","target":"example.org","enabled":true}]}"#.utf8)
        }
        for (format, way) in [("vpn-splitter-rules-v1", SplitWay.except), ("vpn-splitter-wireguard-bypass-v1", .except),
                              ("vpn-splitter-wireguard-include-v1", .only), ("vpn-splitter-wireguard-applications-v1", .only)] {
            let list = try ExternalRuleTransfer.decode(file(format), plainText: false)
            XCTAssertEqual(list.way, way, format); XCTAssertEqual(list.rules.map(\.kind), [.domain], format)
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(file("vpn-splitter-rules-v1", "DOMAIN-KEYWORD"), plainText: false))
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(file("vpn-splitter-rules-v1", "APPLICATION"), plainText: false)) // Without an identity.
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(file("vpn-splitter-list-v9"), plainText: false))
    }

    func testUnknownFieldsAreRefused() throws {
        let data = try ExternalRuleTransfer.encode(.init(rules: [.init(kind: .ipCIDR, target: "192.0.2.1/32")]), way: .except)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(document.keys), ["format", "list", "rules"])
        func refuses(_ fields: [String: Any]) throws {
            XCTAssertThrowsError(try ExternalRuleTransfer.decode(JSONSerialization.data(withJSONObject: fields), plainText: false))
        }
        try refuses(document.merging(["secret": true]) { $1 }); try refuses(document.merging(["list": "both"]) { $1 })
        var rules = try XCTUnwrap(document["rules"] as? [[String: Any]])
        rules[0]["action"] = "REJECT"; document["rules"] = rules
        try refuses(document)
        rules[0]["action"] = nil; rules[0]["target"] = "192.0.2.1"; document["rules"] = rules // Not in the form that is written.
        try refuses(document)
    }
}
