// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
import ExternalFlowWire
import PolicyCore
@testable import ExternalPreview

@MainActor final class OrderedRulesTests: XCTestCase {
    private var exception: ExternalSavedRule {
        .init(kind: .domainSuffix, target: "example.com", routing: .init(.vpn,
              application: .init(name: "Chat", identifier: ApplicationFixture.id)))
    }

    func testOldPlansStayIndependentOrderingSurvivesDiskTransferAndRestart() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add([ApplicationFixture.app])
        try p.lists.edit(.only) { $0 = [ApplicationFixture.region] }
        try await house.saved()
        let original = try await p.lists.confirmed()
        XCTAssertEqual(original.format, SplitLists.schema)
        try p.duplicatePlan("开发", way: .except, empty: false)
        try await house.saved()
        let site = exception
        try p.editor.save(site, replacing: nil)
        try await house.saved()
        let stored = try await p.lists.confirmed()
        XCTAssertEqual(stored.format, SplitLists.orderedSchema)
        XCTAssertEqual(stored.except, original.except)
        XCTAssertEqual(stored.only, original.only)
        // No automatic promotion even when an earlier row fully covers this legacy exception.
        XCTAssertEqual(p.rules.last, site)
        XCTAssertTrue(p.effect.ordered)
        let app = try XCTUnwrap(p.rules.first)
        XCTAssertTrue(p.status(site).text.contains("第 1 条覆盖"))
        try p.editor.move(site.id, to: app.id)
        XCTAssertTrue(try p.simulate(application: ApplicationFixture.id, host: "api.example.com", address: "").contains("第 1 条"))
        XCTAssertTrue(try p.simulate(application: ApplicationFixture.id, host: "other.example", address: "").contains("直连"))
        try p.editor.move(app.id, to: site.id)
        XCTAssertTrue(p.status(site).text.contains("第 1 条覆盖"))
        XCTAssertTrue(try p.simulate(application: ApplicationFixture.id, host: "example.com", address: "").contains("直连"))
        try p.editor.move(site.id, to: app.id)
        try await house.saved()
        let file = try ExternalRuleTransfer.encode(.init(rules: p.rules), way: .except)
        let imported = try ExternalRuleTransfer.decode(file, plainText: false)
        XCTAssertEqual(imported.rules.first?.routing, site.routing)
        XCTAssertEqual(imported.rules.map(\.kind), [.domainSuffix, .application])
        let next = try House(after: house)
        try await next.saved()
        XCTAssertEqual(next.product.rules, p.rules)
        let id = try XCTUnwrap(p.plan?.id)
        p.look(at: .wireGuard)
        XCTAssertEqual(p.rules, original.except.rules)
        try p.choosePlan(id, way: .except)
        try await house.saved()
        XCTAssertEqual(p.rules.first, site)
        try p.deletePlan(id)
        try await house.saved()
        XCTAssertEqual(p.rules, original.except.rules)
        XCTAssertEqual(p.lists.lists?.format, SplitLists.schema)
    }

    func testExternalMixedRulesBypassGlobalRoutesAndRevokeOnEdit() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product, port = house.base.port
        try p.editor.add([ApplicationFixture.app])
        try p.editor.save(exception, replacing: nil)
        try p.editor.add("9.9.9.9")
        try await house.saved()
        p.turn(.except)
        try await house.until { p.power.state == .on }
        let plan = try XCTUnwrap(port.plan)
        let order = try XCTUnwrap(plan.order)
        XCTAssertEqual(port.orderedStarts, 1)
        XCTAssertEqual(plan.applications.count, 1)
        XCTAssertFalse(String(decoding: order, as: UTF8.self).contains("example.com"))
        XCTAssertEqual(p.sites.phase, .idle)
        XCTAssertFalse(house.base.network.marker)
        XCTAssertThrowsError(try p.choosePlan(nil, way: .except))
        try p.editor.move(p.rules[1].id, to: p.rules[2].id)
        try await house.saved()
        try await house.until { port.orderedStarts == 2 && p.power.state == .on }
        XCTAssertNotEqual(port.plan?.order, order)
        p.turn(.off)
        try await house.until { p.power.state == .off }
        XCTAssertNil(port.owner)
        XCTAssertFalse(house.base.network.marker)
    }

    func testOneWebsiteForTenApplicationsAndCrossTypePrioritySurvivesReload() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        var draft = RuleDraft(original: nil, kind: .application, way: .except)
        draft.apps = (1...10).map { RuleApplication(name: "App \($0)", identifier: "org.example.app\($0)") }
        let apps = try draft.rows(for: .except)
        draft.category = .target
        draft.targets = "*.example.org\n8.8.8.8"
        draft.path = .vpn
        let targets = try draft.rows(for: .except)
        XCTAssertEqual(targets.map(\.kind), [.domainSuffix, .ipCIDR])
        XCTAssertTrue(targets.allSatisfy { $0.sourceApp == nil })
        try product.editor.add(targets)
        try product.editor.add(apps)
        draft.category = .region
        draft.countries = ["JP", "CN"]
        let areas = try draft.rows(for: .except)
        XCTAssertTrue(areas.allSatisfy { $0.sourceApp == nil })
        try product.editor.add(areas)
        XCTAssertEqual(product.rules, targets + apps + areas)
        func check(_ p: SplitProduct, _ i: Int) throws -> String {
            try p.simulate(application: "org.example.app\(i)", host: "api.example.org", address: "9.9.9.9")
        }
        for i in 1...10 { XCTAssertTrue(try check(product, i).contains("第 1 条 · *.example.org → 跟随原 VPN")) }
        try product.editor.move(apps[0].id, to: targets[0].id)
        XCTAssertTrue(try check(product, 1).contains("第 1 条 · App 1 → 直连"))
        for i in 2...10 { XCTAssertTrue(try check(product, i).contains("第 2 条 · *.example.org → 跟随原 VPN")) }
        try product.editor.enable(apps[0], false)
        XCTAssertTrue(try check(product, 1).contains("第 2 条"))
        try product.editor.enable(apps[0], true)
        try await house.saved()
        let next = try House(after: house)
        try await next.saved()
        XCTAssertEqual(next.product.rules, product.rules)
        XCTAssertTrue(try check(next.product, 1).contains("直连"))
        XCTAssertTrue(try check(next.product, 10).contains("跟随原 VPN"))
    }

    func testNoImplicitSortAndEditingPreservesScopeAndRank() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add("*.example.com\n8.8.8.0/24")
        let exact = try ExternalRuleTransfer.target("api.example.com")
        try p.editor.save(exact, replacing: nil)
        let ip = try ExternalRuleTransfer.target("8.8.8.8")
        try p.editor.add([ip])
        XCTAssertEqual(p.rules.map(\.target), ["example.com", "8.8.8.0/24", "api.example.com", "8.8.8.8/32"])
        XCTAssertTrue(p.status(exact).text.contains("第 1 条覆盖"))
        XCTAssertTrue(p.status(ip).text.contains("第 2 条覆盖"))
        var old = exception
        old.enabled = false
        try p.editor.save(old, replacing: nil)
        var edit = RuleDraft(original: old, kind: .site, way: .except)
        edit.targets = "other.example\nanother.example"
        XCTAssertThrowsError(try edit.rows(for: .except))
        edit.targets = "other.example"
        let changed = try XCTUnwrap(edit.rows(for: .except).first)
        try p.editor.save(changed, replacing: old)
        XCTAssertEqual(p.rules.last?.id, old.id)
        XCTAssertEqual(p.rules.last?.sourceApp, old.sourceApp)
        XCTAssertEqual(p.rules.last?.enabled, false)
        XCTAssertEqual(p.rules.last?.target, "other.example")
        try await house.saved()
    }

    func testManagedPlansCannotMixOldAddressRoutesWithNewOrder() async throws {
        let house = try House(); defer { house.cleanup() }
        let work = try await house.connect()
        let p = house.product
        p.look(at: .wireGuard)
        try p.editor.save(exception, replacing: nil)
        try p.editor.add([ApplicationFixture.app])
        try await house.saved()
        let run = try ManagedRun(work, .except, XCTUnwrap(p.lists.lists))
        XCTAssertTrue(run.effect.ordered)
        XCTAssertFalse(run.effect.targets)
        XCTAssertEqual(run.scope, .unlisted)
        p.turn(.except)
        try await house.answer()
        try await house.until { p.tunnel.programs.phase == .on }
        XCTAssertNotNil(house.base.port.plan?.order)
        XCTAssertEqual(house.base.port.plan?.tunnel, .around)
        try p.editor.move(p.rules[0].id, to: p.rules[1].id)
        try await house.saved()
        XCTAssertTrue(p.needsReconnection)
        p.turn(.off); house.vpn.become(.idle)
        try await house.until { !p.tunnel.locked }
        let office = try await house.connect("Office", "10.0.0.0/8")
        XCTAssertThrowsError(try ManagedRun(office, .except, XCTUnwrap(p.lists.lists)))
        try p.lists.edit(.only) { $0 = [self.exception] }
        try await house.saved()
        let included = try ManagedRun(work, .only, XCTUnwrap(p.lists.lists))
        XCTAssertEqual(included.scope, .relayed)
        XCTAssertThrowsError(try ManagedRun(office, .only, XCTUnwrap(p.lists.lists)))
    }

    func testCommandCatalogNeverGrantsSharedDeveloperLauncher() async throws {
        let tools = ExternalApplicationCatalog.commandTools()
        XCTAssertTrue(tools.contains { $0.id == "com.apple.curl" })
        XCTAssertFalse(tools.contains { $0.id.contains("shim") })
        for tool in tools {
            XCTAssertEqual(tool.verifiedCode?.count, 20)
            XCTAssertTrue(tool.id.hasPrefix("com.apple."))
            XCTAssertNotNil(tool.nativeIdentity)
            XCTAssertTrue(tool.components.allSatisfy { $0.identifier == "com.apple.git" || $0.identifier == "com.apple.git-remote-http" })
        }
    }

    func testOpenVPNOrderedPlanUsesConnectionScopeAndConfirmsItsOwnProxy() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        let file = house.root.appendingPathComponent("ordered.ovpn")
        try Data("""
        client
        dev tun
        remote vpn.example.com 1194
        auth-user-pass
        redirect-gateway def1
        <ca>
        -----BEGIN CERTIFICATE-----
        U1lOVEhFVElD
        -----END CERTIFICATE-----
        </ca>
        """.utf8).write(to: file)
        let (draft, bytes) = try ConnectionImport.read(file).connection(named: "Study", username: "test", password: "synthetic", keyPassword: "")
        try await product.connections.add(draft, file: bytes)
        product.look(at: .openVPN)
        product.show(.only)
        try product.editor.save(exception, replacing: nil)
        try await house.saved()
        product.turn(.only)
        try await house.answer()
        try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(house.base.port.orderedStarts, 1)
        XCTAssertEqual(house.base.port.plan?.tunnel, .through)
        XCTAssertNotNil(house.base.port.plan?.order)
        product.turn(.off); house.vpn.become(.idle)
        try await house.until { !product.tunnel.locked }
        XCTAssertNil(house.base.port.owner)
    }

    func testInvalidLibraryAndMalformedActionsCannotChangeMeaning() async throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(exception)) as? [String: Any])
        object["routing"] = ["path": "REJECT"]
        XCTAssertThrowsError(try JSONDecoder().decode(ExternalSavedRule.self, from: JSONSerialization.data(withJSONObject: object)))
        var bad = ApplicationFixture.rule
        bad.routing = exception.routing
        XCTAssertThrowsError(try bad.validated())
        var library = SplitLists.Library()
        let plan = SplitLists.Plan("Test", way: .only, list: .init())
        library.plans = [plan]
        library.choices["app.only"] = plan.id
        XCTAssertThrowsError(try SplitLists(library: library).validated())
        library.choices = ["openVPN.except": plan.id]
        XCTAssertThrowsError(try SplitLists(library: library).validated())
        library.choices = [:]
        library.plans.append(plan)
        XCTAssertThrowsError(try SplitLists(library: library).validated())
    }
}
#endif
