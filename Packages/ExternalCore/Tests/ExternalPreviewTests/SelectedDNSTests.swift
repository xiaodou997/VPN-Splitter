// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import PolicyCore
import ProviderConfiguration
import XCTest
@testable import ExternalPreview

@MainActor final class SelectedDNSTests: XCTestCase {
    private let group = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
    private let host = "video.bilivideo.com"

    func testFirstMatchAndMissingFacts() async throws {
        let vpn = ExternalSavedRule(kind: .domain, target: "private.bilivideo.com", routing: .init(.vpn))
        let bases: Set<String> = ["bilivideo.com"]
        let plan = try SelectedDNS(.init(rules: [vpn, group]), bases: bases)
        XCTAssertTrue(plan.allows(host))
        XCTAssertTrue(plan.allows("bilivideo.com"))
        XCTAssertFalse(plan.allows("private.bilivideo.com"))
        XCTAssertFalse(plan.allows("otherbilivideo.com"))
        XCTAssertFalse(plan.allows("www.bilibili.com"))
        XCTAssertFalse(plan.allows("other.akamaized.net"))
        var app = ApplicationFixture.rule
        app.routing = .init(.vpn)
        for earlier in [app, .init(kind: .region, target: "US", routing: .init(.vpn)),
                        .init(target: "2.3.4.5/32", routing: .init(.vpn))] {
            XCTAssertFalse(try SelectedDNS(.init(rules: [earlier, group]), bases: bases).allows(host))
            XCTAssertTrue(try SelectedDNS(.init(rules: [group, earlier]), bases: bases).allows(host))
        }
        XCTAssertThrowsError(try SelectedDNS(.init(rules: [group]), bases: ["akamaized.net"]))
        XCTAssertThrowsError(try SelectedDNS(.init(rules: [group]), bases: ["upos-hz-mirrorakam.akamaized.net"]))
        XCTAssertThrowsError(try SelectedDNS(.init(rules: [group]), bases: []))
        XCTAssertThrowsError(try SelectedDNS(.init(rules: [group]), bases: GeoSite.find(group.target)!.suffixes))
        let manual = ExternalSavedRule(kind: .domainSuffix, target: "example.org")
        let list = SplitList(rules: [manual, group])
        XCTAssertEqual(SelectedDNS.registration(list, adding: ["example.org"]).count, 1)
        XCTAssertThrowsError(try SelectedDNS(list, bases: Set(GeoSite.find(group.target)!.suffixes.prefix(16))))
        XCTAssertThrowsError(try SelectedDNS(.init(rules: [manual]), bases: ["example.org"]))
        let other = try ApplicationSelection(ApplicationFixture.saved([group]))
        XCTAssertThrowsError(try OrderedWebSession(other, tunnel: 42, selectedDNS: plan))
    }

    func testQuestionPrivacyAndResponseChecks() async throws {
        let plan = try SelectedDNS(.init(rules: [group]), bases: ["bilivideo.com"])
        let raw = ManagedDNSMessage.question(host, .ipv4, id: 7)
        let original = try XCTUnwrap(NameQuery(raw))
        let clean = try XCTUnwrap(plan.question(original, id: 8))
        XCTAssertEqual(clean.id, 8)
        XCTAssertNil(plan.question(try XCTUnwrap(NameQuery(ManagedDNSMessage.question(host, .ipv6, id: 7))), id: 8))
        var edns = raw
        edns[11] = 1
        edns.append(contentsOf: [0, 0, 41, 4, 208, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(plan.question(try XCTUnwrap(NameQuery(edns)), id: 8), clean)
        edns[edns.count - 4] = 128
        XCTAssertNil(plan.question(try XCTUnwrap(NameQuery(edns)), id: 8))
        XCTAssertNil(plan.question(try XCTUnwrap(NameQuery(raw + Data([1, 2]))), id: 8))
        let good = ManagedSiteAddresses(ipv4: [.init(rawValue: 0x02030405)])
        XCTAssertEqual(SelectedDNS.accepted(clean.answer(good), for: clean, original: original), original.answer(good))
        for bad in [clean.failure, original.answer(good), clean.truncated, clean.answer(.init()),
                    clean.answer(.init(ipv4: [try IPv4Address("192.168.1.1")]))] {
            XCTAssertNil(SelectedDNS.accepted(bad, for: clean, original: original))
        }
    }

    func testOnlyOriginalPhysicalServiceAndNoDedicatedResolver() async throws {
        let path = try ApplicationFixture.path()
        let base = "State:/Network/Service/Physical"
        var values: [String: Any] = [base + "/IPv4": ["InterfaceName": "en7", "Router": "192.168.50.1",
                                                      "Addresses": ["192.168.50.9"]] as [String: Any]]
        let key = base + "/DNS"
        let own = NameServer("127.0.0.1", port: 50222)
        func choose() -> NameServer? { PhysicalDNS.choose(path, values: values, question: host, own: own) }
        XCTAssertNil(choose())
        for host in ["127.0.0.1", "198.18.0.1", "10.20.0.2", "192.168.99.1", "resolver.example"] {
            values[key] = ["ServerAddresses": [host]]
            XCTAssertNil(choose())
        }
        values[key] = ["ServerAddresses": ["192.168.50.1"]]
        XCTAssertEqual(choose(), NameServer("192.168.50.1"))
        values["State:/Network/Service/other/DNS"] = ["SupplementalMatchDomains": ["bilivideo.com"]]
        XCTAssertNil(choose())
        values["State:/Network/Service/other/DNS"] = ["SupplementalMatchDomains": ["bilivideo.com"],
            "ServerAddresses": [own.host], "ServerPort": Int(own.port)] as [String: Any]
        XCTAssertEqual(choose(), NameServer("192.168.50.1"))
        values[base + "/IPv4"] = ["InterfaceName": "utun42"]
        XCTAssertNil(choose())
    }
}
#endif
