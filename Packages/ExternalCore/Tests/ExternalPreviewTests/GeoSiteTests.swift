// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import PolicyCore
import XCTest
@testable import ExternalPreview

@MainActor final class GeoSiteTests: XCTestCase {
    func testOneGroupDrivesOrderWithoutGlobalRoutesAndSurvivesRestart() async throws {
        let house = try House()
        defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        var draft = RuleDraft(original: nil, kind: .geoSite, way: .except)
        XCTAssertTrue(draft.empty)
        draft.group = "bilibili-v1"
        let group = try XCTUnwrap(draft.rows(for: .except).first)
        try p.editor.add([group])
        try await house.saved()
        XCTAssertTrue(p.effect.ordered)
        XCTAssertFalse(p.effect.targets)
        XCTAssertFalse(p.webApplies)
        let selection = try ApplicationSelection(ApplicationFixture.saved([group]))
        XCTAssertEqual(selection.order, [group])
        let plan = try ApplicationReview(selection: selection, installed: []).plan(interfaceIndex: 7)
        XCTAssertNotNil(plan.order)
        XCTAssertTrue(plan.direct.isEmpty)
        let file = try ExternalRuleTransfer.encode(.init(rules: [group]), way: .except)
        let back = try ExternalRuleTransfer.decode(file, plainText: false)
        XCTAssertEqual(back.rules.map(\.target), [group.target])
        let next = try House(after: house)
        try await next.saved()
        XCTAssertEqual(next.product.rules, [group])
        var edit = RuleDraft(original: group, kind: .geoSite, way: .except)
        edit.group = "cn-selected-v1"
        let changed = try XCTUnwrap(edit.rows(for: .except).first)
        XCTAssertEqual(changed.id, group.id)
        XCTAssertTrue(changed.covers(group))
        XCTAssertTrue(group.covers(.init(kind: .domain, target: "www.bilibili.com")))
        XCTAssertFalse(group.covers(.init(kind: .domainSuffix, target: "akamaized.net")))
        let exception = ExternalSavedRule(kind: .domain, target: "www.bilibili.com", routing: .init(.vpn))
        try p.editor.add([exception])
        try await house.saved()
        XCTAssertEqual(try p.trace(.init(host: "www.bilibili.com")).path, .direct)
        try p.editor.move(exception.id, to: group.id)
        try await house.saved()
        XCTAssertEqual(try p.trace(.init(host: "www.bilibili.com")).path, .vpn)
        XCTAssertEqual(try p.trace(.init(host: "media.bilivideo.com")).path, .direct)
    }

    func testCatalogAndComparisonTokens() async throws {
        XCTAssertEqual(Set(GeoSite.all.map(\.id)).count, GeoSite.all.count)
        for group in GeoSite.all {
            XCTAssertFalse(group.suffixes.isEmpty)
            for name in group.suffixes.union(group.exact) {
                XCTAssertEqual(ExternalSavedRule.normalizedDomainValue(name, suffix: false), name)
                XCTAssertNotNil(OrderedRules.names(name))
            }
        }
        let groups = GeoSite.all.map { ExternalSavedRule(kind: .geoSite, target: $0.id) }
        let data = try OrderedRules.encode(groups, way: .only, owners: [])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("bilibili"))
        let policy = try OrderedRules.decode(data, way: .only, owners: [], regions: [])
        XCTAssertEqual(policy.entries.count, groups.count)
        XCTAssertEqual(policy.decide(.init(names: OrderedRules.names("video.bilivideo.com"))).certainIndex, 0)
        XCTAssertEqual(policy.decide(.init(names: OrderedRules.names("api.openai.com"))).action, .vpn)
        XCTAssertEqual(policy.decide(.init(names: OrderedRules.names("unrelated.example"))).action, .direct)
        XCTAssertTrue(policy.decide(.init()).uncertain)
        XCTAssertThrowsError(try ExternalSavedRule(kind: .geoSite, target: "unknown").validated())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        json[0]["t"] = "old-catalog"
        XCTAssertThrowsError(try OrderedRules.decode(JSONSerialization.data(withJSONObject: json), way: .only, owners: [], regions: []))
    }
}
#endif
