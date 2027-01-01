// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import XCTest
@testable import ExternalPreview

@MainActor final class WebsiteReportTests: XCTestCase {
    private func row(_ name: String?, rule: Int? = nil) -> LiveConnection {
        .init(source: "org.example.Browser", hostname: name, region: "AU", udp: true,
              ipv6: false, rule: rule, uncertain: false, udp443: true)
    }

    func testScopedServiceAndUpdatesNeverAssociateBySharedAddressOrCollection() async throws {
        var report = try WebsiteReport("https://www.bilibili.com/video?id=123", list: SplitList())
        XCTAssertEqual(report.host, "www.bilibili.com")
        XCTAssertNil(report.suggestion)
        var media = row("video.bilivideo.com")
        let shared = row("upos-hz-mirrorakam.akamaized.net")
        report.receive([media, shared, row("other.akamaized.net"), row("www.jd.com"), row(nil),
                        row("badbilibili.com"), row("www.bilibili.com.other.org")])
        XCTAssertEqual(report.rows.count, 2)
        XCTAssertEqual(report.suggestion?.group, "bilibili-v1")
        media.path = .direct
        media.bytes = 1200
        report.receive([media])
        XCTAssertEqual(report.rows.count, 2)
        XCTAssertEqual(report.following, [shared])
        XCTAssertEqual(report.rows.first?.bytes, 1200)
        media.end = .failed
        report.receive([media])
        XCTAssertNil(report.suggestion)
        XCTAssertEqual(report.issues, 1)
    }

    func testUnknownSiteOnlySuggestsExplicitHostAndHasBoundedHistory() async throws {
        XCTAssertThrowsError(try WebsiteReport("192.0.2.1", list: SplitList()))
        XCTAssertThrowsError(try WebsiteReport("*.example.org", list: SplitList()))
        var report = try WebsiteReport("news.example.org", list: SplitList())
        report.receive([row("cdn.example.org"), row("other.news.example.org")])
        XCTAssertTrue(report.rows.isEmpty)
        for _ in 0..<80 { report.receive([row("news.example.org")]) }
        XCTAssertEqual(report.rows.count, 64)
        let draft = try XCTUnwrap(report.suggestion)
        XCTAssertEqual(try draft.rows(for: .except).first?.kind, .domain)
        XCTAssertEqual(draft.targets, "news.example.org")
    }

    func testRespectExistingVPNAndDisabledRules() async throws {
        let rule = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1", routing: .init(.vpn))
        var disabled = rule
        disabled.enabled = false
        var report = try WebsiteReport("bilibili.com", list: .init(rules: [
            .init(kind: .domain, target: "example.org", enabled: false), rule]))
        let sample = row("cdn.bilivideo.com", rule: 0)
        report.receive([sample])
        XCTAssertEqual(report.ruleNumber(sample), 2)
        XCTAssertNil(report.suggestion)
        var old = try WebsiteReport("bilibili.com", list: .init(rules: [disabled]))
        old.receive([row("cdn.bilivideo.com")])
        XCTAssertNil(old.suggestion)
    }

    func testDNSSettingsFollowPlanAndRevalidateMembership() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        let group = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
        try product.editor.add([group])
        try await house.saved()
        let list = try XCTUnwrap(product.lists.currentList(.except, source: .app))
        try product.split.chooseDNS(["bilivideo.com"], for: list)
        product.look(at: .wireGuard)
        product.look(at: .app)
        XCTAssertEqual(product.split.savedDNS(for: list), ["bilivideo.com"])
        let next = try House(after: house)
        try await next.saved()
        XCTAssertEqual(next.product.split.savedDNS(for: list), ["bilivideo.com"])
        try next.product.editor.remove(group)
        try await next.saved()
        XCTAssertTrue(next.product.split.savedDNS(for: list).isEmpty)
    }
}
#endif
