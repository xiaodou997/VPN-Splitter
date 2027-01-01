// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
import ExternalFlowWire
import PolicyCore
@testable import ExternalPreview

@MainActor
final class IPv6SessionTests: XCTestCase {
    func testApplicationAloneUsesDualLeaseOnlyWhileOptedIn() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, port = house.base.port
        try await house.saved()
        house.base.network.tunnelIndex = 42
        product.tryIPv6 = true
        try product.editor.add([ApplicationFixture.app])
        try await house.saved()
        let app = try XCTUnwrap(product.rules.first)
        product.turn(.except)
        try await house.until { product.power.state == .on }
        XCTAssertTrue(product.ipv6Active)
        XCTAssertEqual(port.plan?.ipv6Tunnel, 42)
        XCTAssertEqual(port.plan?.applications.first?.identifier, ApplicationFixture.id)
        XCTAssertEqual(port.destinations, .init(revision: 0, blocks: []))
        XCTAssertTrue(product.ipv6Hint(for: .application)?.contains("已核实") == true)
        var off = app
        off.enabled = false
        XCTAssertTrue(product.status(off).text.contains("仍适用"))
        XCTAssertTrue(product.status(app).text.contains("等待 IPv6"))
        port.ipv6Match = true
        try await house.until { product.status(app).text.contains("IPv6 匹配 1 次") }
        XCTAssertTrue(product.status(app).text.contains("出口待验证"))
        product.turn(.only)
        XCTAssertTrue(product.ipv6Active)
        XCTAssertTrue(product.notice?.text.contains("只支持") == true)
        product.turn(.off)
        try await house.until { product.power.state == .off }
        XCTAssertNil(port.owner)
        XCTAssertTrue(product.split.ipv6ApplicationHits.isEmpty)
        product.tryIPv6 = false
        product.turn(.except)
        try await house.until { product.power.state == .on }
        XCTAssertNil(port.plan?.ipv6Tunnel)
        XCTAssertNil(port.destinations)
        XCTAssertFalse(product.ipv6Active)
        XCTAssertNil(product.ipv6Hint(for: .application))
        XCTAssertFalse(product.status(app).text.contains("IPv6"))
        product.turn(.off)
        try await house.until { product.power.state == .off }
    }

    func testOlderExtensionCannotConfirmDualApplicationGrant() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, port = house.base.port
        try await house.saved()
        house.base.network.tunnelIndex = 42
        product.tryIPv6 = true
        port.oldDualReply = true
        try product.editor.add([ApplicationFixture.app])
        try await house.saved()
        product.turn(.except)
        try await house.until { port.starts > 0 && product.power.problem != nil && product.power.state == .off }
        XCTAssertNil(port.owner)
        XCTAssertFalse(house.base.routes.ipv6.active)
        XCTAssertFalse(house.base.network.marker)
    }

    func testAllObservedComponentsCannotBecomeDirectByOptingIn() async throws {
        let selection = try ApplicationSelection(ApplicationFixture.saved([ApplicationFixture.rule]), dual: true)
        var review = try ApplicationReview(selection: selection, installed: [ApplicationFixture.app])
        review.groups[0].delivery = .system
        XCTAssertFalse(review.ready)
        XCTAssertThrowsError(try review.plan(interfaceIndex: 7, ipv6Tunnel: 42))
        let mixed = try ApplicationSelection(ApplicationFixture.saved([ApplicationFixture.rule, ApplicationFixture.region]), dual: true)
        review = try ApplicationReview(selection: mixed, installed: [ApplicationFixture.app])
        review.groups[0].delivery = .system
        XCTAssertTrue(review.ready)
        XCTAssertEqual(try review.plan(interfaceIndex: 7, ipv6Tunnel: 42).applications.first?.delivery, .system)
    }

    func testManualPrefixesRoundTripWithoutExpandingAndStayOutOfManaged() async throws {
        let host = try ExternalRuleTransfer.target("2400:0:1::9")
        XCTAssertEqual(host.kind, .ipCIDR6)
        XCTAssertEqual(host.target, "2400:0:1::9/128")
        let subnet = try ExternalRuleTransfer.target("2600:1::/64")
        let encoded = try ExternalRuleTransfer.encode(.init(rules: [host, subnet]), way: .except)
        XCTAssertEqual(try ExternalRuleTransfer.decode(encoded, plainText: false).rules.map(\.target), [host.target, subnet.target])
        for bad in ["::", "::1", "fe80::1", "ff02::1", "fd00::1", "::ffff:1.1.1.1", "2001:db8::1",
                    "2002::1", "2400::/63", "2400::1/64", "2400::/129", "2400::1%en0"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.target(bad), bad)
        }
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        try product.editor.add(host.target)
        try await house.saved()
        product.turn(.except)
        XCTAssertEqual(product.notice?.text, RuleInputError.ipv6Disabled.message)
        XCTAssertNil(product.current)
        let work = try await house.connect()
        product.look(at: .wireGuard)
        XCTAssertThrowsError(try product.editor.add(subnet.target))
        XCTAssertThrowsError(try ManagedRun(work, .except, XCTUnwrap(product.lists.lists)))
    }

    func testOnlyCurrentGenerationAndRevisionCanAcknowledge() async throws {
        let table = IPv6SessionRoutes()
        let rule = try ExternalRuleTransfer.target("2600:1::/64")
        XCTAssertThrowsError(try table.begin([rule]))
        table.enabled = true
        try table.begin([rule])
        let generation = try XCTUnwrap(table.generation)
        let ip = try IPv6Address("2400:1::1"), other = try IPv6Address("2400:1::2")
        table.replace(["one.example": [ip, ip, try IPv6Address("fe80::1")]], at: 0)
        let old = table.snapshot
        XCTAssertEqual(table.count("one.example"), 1)
        table.replace(["one.example": [other]], at: 60)
        XCTAssertFalse(table.snapshot.blocks.contains(ip.description + "/128"))
        table.acknowledge(old, generation: generation)
        XCTAssertFalse(table.ready)
        let waiting = Task { await table.publish("a.one.example", [ip], at: 61) }
        try await Task.sleep(for: .milliseconds(50))
        table.acknowledge(table.snapshot, generation: generation)
        let given = await waiting.value
        XCTAssertEqual(given, [ip])
        XCTAssertTrue(table.ready)
        table.expire(at: 661)
        XCTAssertFalse(table.snapshot.blocks.contains(other.description + "/128"))
        let late = Task { await table.publish("b.one.example", [other], at: 662) }
        try await Task.sleep(for: .milliseconds(35))
        table.clear()
        try table.begin([rule])
        table.acknowledge(table.snapshot, generation: generation)
        let stale = await late.value
        XCTAssertTrue(stale.isEmpty)
        XCTAssertFalse(table.ready)
        XCTAssertEqual(table.snapshot.blocks, [rule.target])
        table.clear()
        XCTAssertFalse(table.active)
        XCTAssertTrue(table.snapshot.blocks.isEmpty)
    }

    func testRegionIPAndOnlyAAAAWebsiteStartAndStopInOneSession() async throws {
        let base = ApplicationFixture(); defer { base.cleanup() }
        base.network.tunnelIndex = 42
        let routes = base.routes, split = base.make()
        let sites = SiteSplit(routes: routes, changes: nil, pace: .milliseconds(5), clock: { 0 },
                              resolve6: { _ in [try IPv6Address("2400:1111::9")] }, resolve: { _ in [] })
        let list = ApplicationFixture.saved([ApplicationFixture.region, try ExternalRuleTransfer.target("split.example"),
                                             try ExternalRuleTransfer.target("2600:1::/64")])
        let power = SplitSwitch(split: split, sites: sites, workspace: { list }, watch: { _ in })
        routes.ipv6.enabled = true
        power.turnOn()
        for _ in 0..<600 where power.state != .on || !routes.ipv6.ready { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(power.state, .on, power.problem?.text ?? "")
        XCTAssertTrue(routes.ipv6.ready)
        XCTAssertEqual(base.port.plan?.ipv6Tunnel, 42)
        XCTAssertEqual(base.port.plan?.regions, ["CN"])
        XCTAssertEqual(base.port.destinations?.blocks, ["2400:1111::9/128", "2600:1::/64"])
        XCTAssertTrue(base.network.sites.isEmpty)
        power.turnOff()
        for _ in 0..<600 where power.state != .off { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(power.state, .off)
        XCTAssertNil(base.port.owner)
        XCTAssertFalse(routes.ipv6.active)
        XCTAssertFalse(base.network.marker)
    }

    func testSleepEditAndFailedCleanupRevokeTheOldGeneration() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product, base = house.base, routes = base.routes.ipv6
        base.network.tunnelIndex = 42
        product.tryIPv6 = true
        try product.editor.add("2600:1::7")
        try await house.saved()
        product.turn(.except)
        try await house.until { product.power.state == .on }
        let original = try XCTUnwrap(routes.generation)
        product.power.sleeps(true)
        try await house.until { product.power.state == .paused(.sleep) }
        XCTAssertFalse(routes.active)
        XCTAssertNil(base.port.owner)
        product.power.sleeps(false)
        try await house.until { product.power.state == .on }
        XCTAssertNotEqual(routes.generation, original)
        try product.editor.edit(XCTUnwrap(product.rules.first), "2600:2::8")
        try await house.saved()
        try await house.until { base.port.destinations?.blocks == ["2600:2::8/128"] && product.power.state == .on }
        base.port.failCleanup = true
        product.turn(.off)
        try await house.until { product.power.state == .recovery && !routes.active }
        XCTAssertTrue(routes.snapshot.blocks.isEmpty)
        XCTAssertNotNil(base.port.owner)
        base.port.failCleanup = false
        product.power.recover()
        try await house.until { product.power.state == .off && base.port.owner == nil }
        XCTAssertFalse(base.network.marker)
    }

    func testNoIPv6OptInCanSurviveAnUnconfirmedSession() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product, base = house.base
        product.tryIPv6 = true
        try product.editor.add("2600:1::7")
        try await house.saved()
        product.turn(.except)
        try await house.until { product.power.problem != nil && product.power.state == .off }
        XCTAssertNil(base.port.owner)
        XCTAssertFalse(base.routes.ipv6.active)
        base.network.tunnelIndex = 42
        base.port.wrongReply = true
        product.turn(.except)
        try await house.until { base.port.starts > 0 && product.power.problem != nil && product.power.state == .off }
        XCTAssertNil(base.port.owner)
        XCTAssertFalse(base.routes.ipv6.active)
    }

    func testOnlyAnIPRequiresOptInAndCanStopWithoutAnIPv4Route() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        house.base.network.tunnelIndex = 42
        product.tryIPv6 = true
        try product.editor.add("2400:ffff::1")
        try await house.saved()
        product.turn(.except)
        try await house.until { product.power.state == .on }
        XCTAssertTrue(product.ipv6Active)
        XCTAssertTrue(product.summary.detail.contains("IPv6"))
        XCTAssertFalse(product.canChangeNetworkOptions)
        XCTAssertEqual(house.base.port.destinations?.blocks, ["2400:ffff::1/128"])
        XCTAssertTrue(house.base.network.messages.isEmpty)
        product.turn(.off)
        try await house.until { product.power.state == .off }
        XCTAssertFalse(product.ipv6Active)
        XCTAssertNil(house.base.port.owner)
        let next = try House(after: house)
        try await next.saved()
        XCTAssertTrue(next.product.tryIPv6)
        XCTAssertFalse(next.product.ipv6Active)
    }
}
#endif
