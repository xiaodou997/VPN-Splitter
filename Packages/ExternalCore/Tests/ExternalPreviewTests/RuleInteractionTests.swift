// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import XCTest
@testable import ExternalPreview

@MainActor final class RuleInteractionTests: XCTestCase {
    func testHostnameWarningDependsOnWhetherTheRemainingFactsSettleThePath() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        let site = ExternalSavedRule(kind: .domainSuffix, target: "example.org")
        try product.editor.add([site, ApplicationFixture.region])
        try await house.saved()
        let input = try SimulationInput(host: "https://video.example.org/playlist.m3u8").normalized()
        XCTAssertFalse(try product.trace(input).needsHostname) // DNS-based plan.

        var viaVPN = ApplicationFixture.rule
        viaVPN.routing = .init(.vpn)
        try product.editor.add([viaVPN])
        try await house.saved()
        let mixed = try product.trace(input)
        XCTAssertEqual(mixed.path, .direct)
        XCTAssertEqual(mixed.winner, site.id)
        XCTAssertTrue(mixed.needsHostname)
        XCTAssertFalse(try product.trace(.init(host: input.host, region: ApplicationFixture.region.target)).needsHostname)
        XCTAssertFalse(try product.trace(.init(application: ApplicationFixture.id)).needsHostname)
        XCTAssertNil(product.current)
    }

    func testPreviewNeverSavesUntilConfirmedAndUndoRestoresExactOrder() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        let site = ExternalSavedRule(kind: .domainSuffix, target: "github.com", routing: .init(.vpn))
        let disabled = ExternalSavedRule(kind: .domain, target: "api.github.com", enabled: false)
        try p.editor.add([disabled, site, ApplicationFixture.rule, ApplicationFixture.region])
        try await house.saved()
        let original = p.rules
        let input = SimulationInput(application: ApplicationFixture.id, host: "api.github.com", region: "CN")
        let first = try RuleTest(p, input: input)
        XCTAssertEqual(first.trace.path, .vpn)
        XCTAssertEqual(first.trace.winner, site.id)
        XCTAssertTrue(first.trace.needsHostname)
        XCTAssertThrowsError(try first.apply(p))
        XCTAssertThrowsError(try RuleTest(p, input: input, prefer: disabled.id))
        let test = try RuleTest(p, input: input, prefer: original[2].id)
        XCTAssertEqual(test.trace.hits.map(\.index), [1,2,3])
        XCTAssertEqual(test.trace.winner, original[2].id)
        XCTAssertEqual(test.trace.path, .direct)
        XCTAssertFalse(test.trace.needsHostname)
        XCTAssertEqual(test.prior?.path, .vpn)
        XCTAssertEqual(original, p.rules)
        XCTAssertFalse(p.lists.busy)
        XCTAssertNil(p.current)
        try test.apply(p)
        XCTAssertEqual(p.rules, [disabled, original[2], site, original[3]])
        XCTAssertThrowsError(try test.apply(p))
        try p.lists.undo(p.way, source: p.source)
        try await house.saved()
        XCTAssertEqual(p.rules, original)
        XCTAssertNil(p.current)
    }

    func testNoPromotionWhenFirstIsUncertainOrAnotherPlanWasSelected() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add([.init(kind: .domain, target: "example.org", routing: .init(.vpn)), ApplicationFixture.rule])
        try await house.saved()
        let app = p.rules[1].id
        var input = SimulationInput(application: ApplicationFixture.id)
        let incomplete = try RuleTest(p, input: input)
        XCTAssertNil(incomplete.trace.path)
        XCTAssertTrue(incomplete.trace.message.contains("访问域名"))
        XCTAssertThrowsError(try RuleTest(p, input: input, prefer: app))
        input.host = "example.org"
        let test = try RuleTest(p, input: input, prefer: app)
        let before = p.rules
        try p.duplicatePlan("copy", way: p.way, empty: false)
        try await house.saved()
        XCTAssertEqual(p.rules, before)
        XCTAssertThrowsError(try test.apply(p))
        XCTAssertEqual(p.rules, before)
        let preview = try RuleReorder(p, moving: app, to: p.rules[0].id)
        try p.editor.enable(p.rules[1], false)
        XCTAssertThrowsError(try preview.apply(p))
        XCTAssertFalse(p.rules[1].enabled)
        try await house.saved()
    }

    func testSearchIsOnlyAProposalAndPreservesApplicationScope() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        let owner = RuleApplication(name: "Google Chrome", identifier: ApplicationFixture.id)
        let scoped = ExternalSavedRule(kind: .domain, target: "example.org", routing: .init(.vpn, application: owner))
        try p.editor.add([scoped])
        try await house.saved()
        func edit(_ text: String) throws -> RuleDraft {
            guard case .edit(let draft, _) = RuleSuggestion.parse(text, for: p) else { throw RuleInputError.empty }
            return draft
        }
        let app = try edit("让 Safari 直连")
        XCTAssertEqual(app.category, .app)
        XCTAssertTrue(app.apps.isEmpty)
        XCTAssertEqual(app.path, .direct)
        let site = try edit("example.org 走 VPN")
        XCTAssertNil(site.original)
        XCTAssertEqual(site.targets, "example.org")
        XCTAssertEqual(try edit("*.github.com via VPN").path, .vpn)
        XCTAssertEqual(try edit("CN direct").countries, ["CN"])
        XCTAssertNil(RuleSuggestion.parse("*.com 走 VPN", for: p))
        XCTAssertNil(RuleSuggestion.parse("Unlisted 访问 example.org", for: p))
        guard case .test(let test) = RuleSuggestion.parse("Chrome 访问 api.github.com", for: p) else {
            return XCTFail("Expected a local test")
        }
        XCTAssertEqual(test.application, owner.identifier)
        XCTAssertEqual(test.host, "api.github.com")
        XCTAssertEqual(p.rules, [scoped])
        XCTAssertFalse(p.lists.busy)
        XCTAssertNil(p.current)
    }

    func testSingleTargetAndFullTableReorder() async throws {
        XCTAssertEqual(try SimulationInput(host: "9.9.9.9").normalized(), SimulationInput(address: "9.9.9.9"))
        XCTAssertEqual(try SimulationInput(host: "https://example.com/docs", address: "1.2.3.4").normalized(),
                       SimulationInput(host: "example.com", address: "1.2.3.4"))
        XCTAssertThrowsError(try SimulationInput(host: "*.example.org").normalized())
        XCTAssertThrowsError(try SimulationInput(host: "1.2.3.4", address: "9.9.9.9").normalized())
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add("example.org\n*.example.com\n1.2.3.4")
        try await house.saved()
        let original = p.rules
        let preview = try RuleReorder(p, moving: original[0].id, to: original[2].id)
        XCTAssertEqual(preview.rows, [original[1],original[2],original[0]])
        XCTAssertEqual(p.rules, original)
        try preview.apply(p)
        try await house.saved()
        XCTAssertEqual(p.rules, preview.rows)
    }
}
#endif
