// SPDX-License-Identifier: MIT
import Foundation
import XCTest
import AppCore
import PolicyCore
@testable import ProviderConfiguration

final class ManagedTrafficRulesTests: XCTestCase {
    private func ip(_ text: String) -> IPv4Address { try! IPv4Address(text) }
    private func net(_ text: String) -> IPv4CIDR { try! IPv4CIDR(text) }
    private func rules(_ text: String, _ scope: ManagedTrafficScope = .listed) throws -> ManagedTrafficRules {
        try ManagedWireGuardInput.decode(ManagedWireGuardInput.encodePolicy(text, scope: scope))
    }
    private func fields(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
    private func written(_ policy: IPv4Policy) -> [String] {
        policy.rules.compactMap { if case .ipv4(let cidr) = $0.match { "\($0.action == .vpn ? "vpn" : "direct") \(cidr)" } else { nil } }
    }
    private func reject(_ expected: ManagedWireGuardInputError, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? ManagedWireGuardInputError, expected, line: line) }
    }

    func testAListWithoutWebsitesKeepsItsOldForm() throws {
        for (text, scope, schema, key) in [("10.0.0.0/8", ManagedTrafficScope.listed, "managed-ipv4-include-draft-v1", "vpnCIDRs"),
                                           ("", .unlisted, "managed-ipv4-bypass-draft-v1", "directCIDRs"), ("", .applications, "managed-applications-draft-v1", "directCIDRs")] {
            let value = try fields(ManagedWireGuardInput.encodePolicy(text, scope: scope))
            XCTAssertEqual(Set(value.keys), ["schema", "default", key])
            XCTAssertEqual(value["schema"] as? String, schema)
            XCTAssertEqual(try rules(text, scope).sites, [])
        }
    }
    func testWebsitesTravelInAFormThatAnOlderExtensionRefuses() throws {
        let archive = try ManagedWireGuardInput.encodePolicy("b.example.com\n10.1.2.3/24\nexample.com\nb.example.com", scope: .listed)
        let value = try fields(archive)
        XCTAssertEqual(value["schema"] as? String, "managed-include-draft-v2")
        XCTAssertEqual(value["sites"] as? [String], ["b.example.com", "example.com"])
        let list = try ManagedWireGuardInput.decode(archive)
        XCTAssertEqual(list.scope, .listed); XCTAssertEqual(list.sites, ["b.example.com", "example.com"])
        XCTAssertEqual(written(list.policy), ["vpn 10.1.2.0/24"]); XCTAssertEqual(list.policy.defaultAction, .direct)
        let others = try rules("example.com", .unlisted)
        XCTAssertEqual(others.policy.defaultAction, .vpn); XCTAssertEqual(others.sites, ["example.com"])
        XCTAssertEqual(try fields(ManagedWireGuardInput.encodePolicy("example.com", scope: .unlisted))["schema"] as? String, "managed-bypass-draft-v2")
    }
    func testOnlyNamesInOneSpellingAreWebsites() {
        for name in ["example.com", "a-b.c1.example", "xn--fiqs8s.example", "1.2.3.com"] { XCTAssertTrue(ManagedTrafficRules.isSite(name), name) }
        for text in ["", "localhost", "Example.com", "example.com.", ".example.com", "a..b", "-a.com", "a-.com", "10.0.0.1", "10.0.0.256", "1.2.3", "*.example.com",
                     "https://example.com", "example.com/x", "example.com:443", "exa mple.com", "例子.中国", String(repeating: "a", count: 64) + ".com",
                     Array(repeating: "abcdefg", count: 32).joined(separator: ".")] {
            XCTAssertFalse(ManagedTrafficRules.isSite(text), text)
        }
    }
    func testLimitsAndForgedArchivesAreRefused() throws {
        let many = (1...32).map { "s\($0).example.com" }
        XCTAssertEqual(try rules(many.joined(separator: "\n")).sites, many)
        reject(.siteLimit) { _ = try rules((many + ["one.more.example.com"]).joined(separator: "\n")) }
        reject(.policyLimit) { _ = try rules("example.com", .applications) }
        for text in ["https://example.com", "example", "10.0.0.256", "example.com."] { reject(.policy) { _ = try rules(text) } }
        let good: [String: Any] = ["schema": "managed-include-draft-v2", "default": "DIRECT", "vpnCIDRs": [String](), "sites": ["example.com"]]
        func decode(_ change: [String: Any?]) throws {
            var value = good
            for (key, new) in change { value[key] = new }
            _ = try ManagedWireGuardInput.decode(PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0))
        }
        XCTAssertNoThrow(try decode([:]))
        for change: [String: Any?] in [["sites": [String]()], ["sites": ["Example.com"]], ["sites": ["example.com", "example.com"]], ["sites": [1]], ["sites": nil as Any?],
                                       ["sites": many + ["x.example.com"]], ["schema": "managed-ipv4-include-draft-v1"], ["schema": "managed-bypass-draft-v2"], ["default": "VPN"], ["extra": 1]] {
            reject(.policy) { try decode(change) }
        }
    }
    func testAListOfWebsitesAloneIsEnoughForBothProtocols() throws {
        let whole = try WireGuardImport.parse(Data("""
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.77.0.2/24
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 203.0.113.9:51820
        AllowedIPs = 10.0.0.0/8
        """.utf8))
        XCTAssertEqual(try ManagedWireGuardInput.reviewDraft(whole, targets: "intranet.example.com"), 0)
        XCTAssertEqual(try ManagedWireGuardInput.reviewDraft(whole, targets: "intranet.example.com\n10.2.0.0/16"), 1)
        reject(.outsideAllowedIPs) { _ = try ManagedWireGuardInput.reviewDraft(whole, targets: "intranet.example.com\n192.0.2.1") }
        reject(.partialAllowedIPs) { _ = try ManagedWireGuardInput.reviewDraft(whole, targets: "intranet.example.com", scope: .unlisted) }
        reject(.policyLimit) { _ = try ManagedWireGuardInput.reviewDraft(whole, targets: "") }
    }

    func testResolversOfTheVPNAreUsedOnlyWhereTheTunnelReachesThem() throws {
        let direct = [net("192.168.1.0/24"), net("203.0.113.9/32")], offered = ["192.168.1.1", "10.0.0.53", "10.0.0.53", "203.0.113.9", "1.1.1.1", "0.0.0.0", "fd00::1"]
        XCTAssertEqual(try rules("10.0.0.0/8").resolvers(offered, direct: direct), []) // As before: the list names no website.
        XCTAssertEqual(try rules("example.com").resolvers(offered, direct: direct), [ip("10.0.0.53"), ip("1.1.1.1")])
        XCTAssertEqual(try rules("example.com").resolvers(offered, direct: direct, ranges: [net("10.0.0.0/8")]), [ip("10.0.0.53")])
        XCTAssertEqual(try rules("1.1.1.0/24\nexample.com", .unlisted).resolvers(offered, direct: direct), [ip("10.0.0.53")])
        XCTAssertEqual(try rules("1.1.1.0/24\nexample.com").resolvers(offered, direct: direct), [ip("10.0.0.53"), ip("1.1.1.1")])
        XCTAssertEqual(try rules("", .applications).resolvers(offered, direct: direct), [ip("10.0.0.53"), ip("1.1.1.1")])
    }
    func testAddressesOfWebsitesJoinTheWrittenOnes() throws {
        var answers = ManagedSiteAnswers()
        answers.record("a.example.com", .init(ipv4: [ip("198.51.100.1"), ip("10.0.0.7")]), at: 0)
        answers.record("shared.example.com", .init(ipv4: [ip("198.51.100.1")]), at: 0)
        answers.record("server.example.com", .init(ipv4: [ip("203.0.113.9")]), at: 0)
        answers.record("fake.example.com", .init(ipv4: [ip("198.18.0.4"), ip("127.0.0.1")]), at: 0)
        answers.record("gone.example.com", .init(ipv4: []), at: 0)
        let names = "a.example.com\nshared.example.com\nserver.example.com\nfake.example.com\ngone.example.com\nnew.example.com\n10.0.0.0/24"
        let direct = [net("203.0.113.9/32")]
        var (policy, _, states) = try rules(names).resolved(answers, filter: rules(names).filter(direct: direct, resolvers: []), ranges6: [])
        XCTAssertEqual(states, [.used(2), .used(1), .unusable, .unusable, .unanswered, .looking])
        XCTAssertEqual(written(policy), ["vpn 10.0.0.0/24", "vpn 198.51.100.1/32"]) // Once each, and nothing that is covered already.
        XCTAssertEqual(Set(policy.rules.map(\.id)).count, policy.rules.count)
        // A peer that accepts less.
        (policy, _, states) = try rules(names).resolved(answers, filter: rules(names).filter(direct: direct, resolvers: [], ranges: [net("10.0.0.0/8")]), ranges6: [])
        XCTAssertEqual(states.prefix(2), [.used(1), .unusable]); XCTAssertEqual(written(policy), ["vpn 10.0.0.0/24"])
        // The other way round the server is direct anyway, and the resolver in use stays on the VPN.
        (policy, _, states) = try rules(names, .unlisted).resolved(answers, filter: rules(names, .unlisted).filter(direct: direct, resolvers: [ip("198.51.100.1")]), ranges6: [])
        XCTAssertEqual(states, [.used(1), .unusable, .used(1), .unusable, .unanswered, .looking])
        XCTAssertEqual(written(policy), ["direct 10.0.0.0/24", "direct 203.0.113.9/32"])
        let plain = try rules("10.0.0.0/8")
        XCTAssertEqual(plain.resolved(answers, filter: plain.filter(direct: direct, resolvers: []), ranges6: []).policy, plain.policy)
    }
    func testIPv6OfWebsitesIsRoutedWhetherTheVPNCarriesItOrNot() throws {
        func ip6(_ text: String) -> IPv6Address { try! IPv6Address(text) }
        var answers = ManagedSiteAnswers()
        answers.record("both.example.com", .init(ipv4: [ip("198.51.100.1")], ipv6: [ip6("2001:db8::1"), ip6("2001:db8::2")]), at: 0)
        answers.record("six.example.com", .init(ipv6: [ip6("2001:db8::2"), ip6("64:ff9b::1")]), at: 0)
        answers.record("odd.example.com", .init(ipv6: [ip6("::1"), ip6("::"), ip6("fe80::1"), ip6("ff02::1"), ip6("::ffff:10.0.0.1")]), at: 0)
        answers.record("gone.example.com", .init(), at: 0)
        let names = "both.example.com\nsix.example.com\nodd.example.com\ngone.example.com\nnew.example.com"
        // The VPN has no IPv6: the addresses are routed to it all the same, but only IPv4 works.
        var result = try rules(names).resolved(answers, filter: rules(names).filter(direct: [], resolvers: []), ranges6: [])
        XCTAssertEqual(result.sites, [.used(1), .unusable, .unusable, .unanswered, .looking])
        XCTAssertEqual(result.sites6, [ip6("64:ff9b::1"), ip6("2001:db8::1"), ip6("2001:db8::2")]) // In order and once each.
        XCTAssertEqual(written(result.policy), ["vpn 198.51.100.1/32"])
        result = try rules(names).resolved(answers, filter: rules(names).filter(direct: [], resolvers: []), ranges6: [IPv6CIDR("2001:db8::/32")])
        XCTAssertEqual(result.sites, [.used(3), .used(1), .unusable, .unanswered, .looking]); XCTAssertEqual(result.sites6.count, 3)
        // The other way round they are reached directly, whatever the VPN carries.
        result = try rules(names, .unlisted).resolved(answers, filter: rules(names, .unlisted).filter(direct: [], resolvers: []), ranges6: [])
        XCTAssertEqual(result.sites, [.used(3), .used(2), .unusable, .unanswered, .looking]); XCTAssertEqual(result.sites6.count, 3)
        XCTAssertTrue(answers.knows("six.example.com")); XCTAssertFalse(answers.knows("gone.example.com")); XCTAssertFalse(answers.knows("new.example.com"))
    }
    func testNamesBelowAWildcard() throws {
        func ip6(_ text: String) -> IPv6Address { try! IPv6Address(text) }
        let value = try rules("a.example.org\n*.example.com\n*.cdn.example.com\n10.0.0.0/24")
        XCTAssertEqual(value.sites, ["a.example.org"]); XCTAssertEqual(value.wildcards, ["example.com", "cdn.example.com"])
        XCTAssertEqual(value.entries, ["a.example.org", "*.example.com", "*.cdn.example.com"]); XCTAssertEqual(value.domains, ["a.example.org", "example.com", "cdn.example.com"])
        for wrong in ["*.com", "*example.com", "www.*.com", "*.*.example.com", "*", "*.", "*.10.0.0.1", "*.Example.com"] { reject(.policy) { _ = try rules(wrong) } }
        reject(.wildcardLimit) { _ = try rules((0...16).map { "*.n\($0).example.com" }.joined(separator: "\n")) }
        XCTAssertNoThrow(try rules(((0..<16).map { "*.n\($0).example.com" } + (0..<32).map { "n\($0).example.com" }).joined(separator: "\n")))
        XCTAssertEqual(try rules("*.example.com").resolvers(["10.0.0.53"], direct: []), [ip("10.0.0.53")])

        let filter = value.filter(direct: [net("192.168.1.0/24")], resolvers: [])
        var wild = ManagedWildcardAnswers()
        func give(_ name: String, _ found: ManagedSiteAddresses) -> ManagedSiteAddresses { wild.give(name, found, filter, wildcards: value.wildcards, at: 1) }
        let both = ManagedSiteAddresses(ipv4: [ip("198.51.100.1"), ip("192.168.1.5")], ipv6: [ip6("2001:db8::1"), ip6("fe80::1")])
        XCTAssertEqual(give("www.example.com", both), .init(ipv4: [ip("198.51.100.1")], ipv6: [ip6("2001:db8::1")]))
        XCTAssertEqual(give("x.cdn.example.com", .init(ipv4: [ip("192.168.1.5")])), .init(ipv4: [ip("192.168.1.5")])) // As it is.
        XCTAssertEqual(give("www.example.net", both), both)
        XCTAssertTrue(wild.holds("www.example.com", .init(ipv4: [ip("198.51.100.1")]))); XCTAssertFalse(wild.holds("m.example.com", .init(ipv4: [ip("198.51.100.1")])))
        var result = value.resolved(.init(), wild: wild, filter: filter, ranges6: [])
        XCTAssertEqual(result.sites, [.looking, .used(1), .unusable]); XCTAssertEqual(result.sites6, [ip6("2001:db8::1")])
        XCTAssertEqual(written(result.policy), ["vpn 10.0.0.0/24", "vpn 198.51.100.1/32"])
        // The same address for two names, one of them below the closer entry.
        _ = give("m.example.com", .init(ipv4: [ip("198.51.100.1")])); _ = give("y.cdn.example.com", .init(ipv4: [ip("10.0.0.9")]))
        result = value.resolved(.init(), wild: wild, filter: filter, ranges6: [])
        XCTAssertEqual(result.sites, [.looking, .used(2), .used(1)]); XCTAssertEqual(written(result.policy), ["vpn 10.0.0.0/24", "vpn 198.51.100.1/32"])
        // On a network where it cannot be used any more it is left out, and the names with it.
        result = value.resolved(.init(), wild: wild, filter: value.filter(direct: [net("198.51.100.0/24")], resolvers: []), ranges6: [])
        XCTAssertEqual(result.sites, [.looking, .looking, .used(1)]); XCTAssertEqual(written(result.policy), ["vpn 10.0.0.0/24"])
    }
    func testTheReportKeepsOrderAndRefusesNonsense() throws {
        let report = ManagedRunReport(answered: true, server: 2, traffic: .init(sent: 258, received: 1 << 40), sites: [.looking, .used(8), .unusable, .unanswered, .used(1)])
        XCTAssertEqual(report.data, Data([1, 3, 0, 0, 0, 0, 0, 0, 1, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0, 8, 254, 255, 1]))
        for report in [report, .init(), .init(server: 0, traffic: .init(sent: .max, received: .max))] {
            XCTAssertEqual(try ManagedRunReport(report.data), report)
        }
        for data in [Data(), Data([1]), report.data.prefix(17), Data([2]) + report.data.dropFirst()] { XCTAssertThrowsError(try ManagedRunReport(data)) }
        XCTAssertEqual(try ManagedRunReport((Data([9]) + report.data).dropFirst()), report) // A part of other data has other indices.
        XCTAssertEqual(ManagedSiteState.used(999).byte, 253); XCTAssertEqual(ManagedSiteState.used(0).byte, 1)
    }
}

final class ManagedDNSMessageTests: XCTestCase {
    private let me: [UInt8] = [0xC0, 12]
    private func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 255)] }
    private func name(_ text: String) -> [UInt8] { text.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0] }
    private func record(_ owner: [UInt8], _ type: Int, _ content: [UInt8], family: Int = 1) -> [UInt8] {
        owner + word(type) + word(family) + [0, 0, 0, 60] + word(content.count) + content
    }
    private func reply(_ records: [[UInt8]], id: Int = 7, flags: Int = 0x8180, name asked: String = "a.test", kind: Int = 1, count: Int? = nil) -> Data {
        Data(word(id) + word(flags) + word(1) + word(count ?? records.count) + [0, 0, 0, 0] + name(asked) + word(kind) + [0, 1] + records.flatMap { $0 })
    }
    private func read(_ data: Data, _ family: ManagedDNSMessage.Family = .ipv4) -> ManagedDNSMessage.Reply { ManagedDNSMessage.reply(data, to: "a.test", family, id: 7) }
    private func found(_ last: UInt8...) -> ManagedDNSMessage.Reply { .addresses(.init(ipv4: Set(last.map { try! IPv4Address("198.51.100.\($0)") }))) }
    private func address(_ last: UInt8) -> [UInt8] { [198, 51, 100, last] }

    func testTheQuestion() {
        XCTAssertEqual([UInt8](ManagedDNSMessage.question("a.test", .ipv4, id: 0x1234)), [0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 97, 4, 116, 101, 115, 116, 0, 0, 1, 0, 1])
        XCTAssertEqual([UInt8](ManagedDNSMessage.question("a.test", .ipv6, id: 1).suffix(5)), [0, 0, 28, 0, 1])
    }
    func testOneQuestionTakesTheAddressesOfItsFamilyOnly() {
        let address6 = [0x20, 1, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [7]
        let records = [record(me, 5, name("b.test")), record(name("b.test"), 1, address(1)), record(name("b.test"), 28, address6), record(name("b.test"), 28, address(2))]
        XCTAssertEqual(read(reply(records)), found(1))
        XCTAssertEqual(read(reply(records, kind: 28), .ipv6), .addresses(.init(ipv6: [try! IPv6Address("2001:db8::7")])))
        XCTAssertEqual(read(reply([record(me, 1, address(1))], kind: 28), .ipv6), found())
        XCTAssertEqual(read(reply(records), .ipv6), .unrelated); XCTAssertEqual(read(reply(records, kind: 28)), .unrelated)
    }
    func testAnswersBelongToTheNameOrTheEndOfItsChain() {
        XCTAssertEqual(read(reply([record(me, 1, address(1)), record(me, 1, address(2))])), found(1, 2))
        XCTAssertEqual(read(reply([record(name("A.TEST"), 1, address(1))], name: "A.Test")), found(1))
        let chain = [record(me, 5, name("b.test")), record(name("b.test"), 5, name("c.test")), record(name("c.test"), 1, address(3))]
        XCTAssertEqual(read(reply(chain)), found(3)); XCTAssertEqual(read(reply(chain.reversed())), found(3))
        XCTAssertEqual(read(reply([record(name("other.test"), 1, address(9))])), found())
        XCTAssertEqual(read(reply([record(me, 5, name("b.test")), record(name("b.test"), 5, name("a.test"))])), found()) // A circle ends.
        XCTAssertEqual(read(reply([record(me, 28, [UInt8](repeating: 0, count: 16))])), found())
        XCTAssertEqual(read(reply([record(me, 1, address(1), family: 3), record(me, 1, [1, 2, 3])])), found())
    }
    func testOtherRepliesAreNotMistakenForThisOne() {
        XCTAssertEqual(read(reply([record(me, 1, address(1))], id: 8)), .unrelated)
        XCTAssertEqual(read(reply([record(me, 1, address(1))], name: "b.test")), .unrelated)
        XCTAssertEqual(read(ManagedDNSMessage.question("a.test", .ipv4, id: 7)), .unrelated)
        XCTAssertEqual(read(reply([], flags: 0x8183)), found())
        for code in [1, 2, 4, 5] { XCTAssertEqual(read(reply([], flags: 0x8180 | code)), .refused) }
    }
    func testDamagedRepliesEndQuicklyAndNeverInventAddresses() {
        let whole = [UInt8](reply([record(me, 5, name("b.test")), record(name("b.test"), 1, address(1)), record(name("b.test"), 1, address(2))], count: 60_000))
        XCTAssertEqual(read(Data(whole)), found(1, 2)) // Fewer records than announced.
        let allowed: [ManagedDNSMessage.Reply] = [.unrelated, found(), found(1), found(1, 2)]
        for length in 0..<whole.count { XCTAssertTrue(allowed.contains(read(Data(whole.prefix(length)))), "\(length)") }
        // Pointers to themselves, forwards or in a circle.
        for pointer: [UInt8] in [[0xC0, 24], [0xC0, 200], [1, 97, 0xC0, 24], [0x80, 1]] { XCTAssertEqual(read(reply([record(pointer, 1, address(1))])), found()) }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            var bytes = whole
            for _ in 0..<Int.random(in: 1...6, using: &generator) { bytes[.random(in: 0..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator) }
            _ = read(Data(bytes))
        }
    }
}
