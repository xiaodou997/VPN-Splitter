// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalControl
import ExternalCore
import PolicyCore
@testable import ExternalPreview

/// A Mac with an original VPN and the route service, as far as the app can see them.
@MainActor final class FakeNetwork {
    var tunnelIndex: UInt32?
    var index: UInt32 = 7
    var captures = 0
    var needsService = false
    var silence: Duration = .seconds(3)
    /// Answers of the service. A session error closes the connection and undoes its rows.
    var openError: RouteServiceError?
    var updateError: RouteServiceError?
    var refusesSites = false
    /// Addresses that cannot leave directly, and what the system uses as DNS servers.
    var refusedHosts: Set<UInt32> = []
    var dns: [String] = []
    var keepsRowsAtTheEnd = false
    var auditFails = false
    var foreign: Set<ExternalRoute> = []
    /// The original VPN is connected.
    var vpn = true
    /// Nothing can be read yet, as right after a login.
    var absent = false
    private(set) var messages: [String] = []
    private(set) var hosts: Set<UInt32> = []
    private(set) var sites: [IPv4CIDR] = []
    private(set) var connected = false
    /// The domains that the system asks the app for, and where.
    private(set) var asking: (names: [String], port: UInt16)?
    var marker: Bool { !hosts.isEmpty || !sites.isEmpty }

    func observation() throws -> ExternalObservation {
        let table = """
        Routing tables

        Internet:
        Destination Gateway Flags Netif Expire
        default 192.168.50.1 UGScg en7
        \(vpn ? "0/1 10.20.0.1 UGSc utun42\n128.0/1 10.20.0.1 UGSc utun42" : "169.254 link#7 UCS en7")
        192.168.50 link#7 UCS en7

        """
        func row(_ destination: IPv4CIDR, _ flags: String) -> ExternalRoute {
            .init(destination: destination, gateway: "192.168.50.1", interface: "en7", flags: flags)
        }
        let scoped = try hosts.map { try IPv4CIDR(address: IPv4Address(rawValue: $0), prefixLength: 32) }
            .filter { host in !sites.contains { $0.contains(host.networkAddress) } }
        let own = scoped.map { row($0, "UGHS2I") } + sites.map { row($0, $0.prefixLength == 32 ? "UGHS2" : "UGS2") }
        return try ExternalObservation(capturedAtUptime: 7, interfaces: [
            .init(name: "en7", isUp: true, isTunnelCandidate: false,
                  addresses: [IPv4Address("192.168.50.9")], linkIndex: index),
            .init(name: "utun42", isUp: vpn, isTunnelCandidate: true, addresses: [IPv4Address("10.20.0.2")], linkIndex: tunnelIndex)
        ], physicalPaths: [.init(service: "Physical", interface: "en7",
               gateway: IPv4Address("192.168.50.1"), networks: [IPv4CIDR("192.168.50.0/24")])],
           routes: ExternalRouteTable.parse(Data(table.utf8)).union(own).union(foreign), observedDNSServers: dns.map { try IPv4Address($0) })
    }

    var environment: RouteEnvironment {
        .init(capture: { [self] in captures += 1; if absent { throw ApplicationSplitFailure.network }; return try observation() }, now: { 7.1 },
              connect: { [self] _ in FakeRoutePort(self) },
              prepare: { [self] in messages.append("prepare") },
              audit: { [self] in
                  messages.append("audit")
                  if auditFails { throw RouteServiceError.cleanup }
                  end()
              },
              markerAbsent: { [self] in !marker },
              needsScopedHosts: { [self] _, _ in needsService }, silence: silence)
    }

    fileprivate func open() throws {
        messages.append("open")
        if let openError { throw openError }
        connected = true
    }
    fileprivate func update(_ add: [UInt32], _ release: [UInt32], _ next: [IPv4CIDR]?) throws -> [UInt32] {
        guard connected else { throw RouteServiceError.unavailable }
        messages.append(next != nil ? "sites" : add.isEmpty && release.isEmpty ? "alive" : "hosts")
        if let updateError { end(); throw updateError }
        if refusesSites, let next, !next.isEmpty { throw RouteServiceError.sites }
        hosts.subtract(release)
        let refused = add.filter(refusedHosts.contains)
        hosts.formUnion(add.filter { !refused.contains($0) })
        if let next { sites = next }
        return refused
    }
    fileprivate func answer(_ names: [String], _ port: UInt16?) throws {
        guard connected else { throw RouteServiceError.unavailable }
        messages.append("names")
        if let updateError { end(); throw updateError }
        asking = port.map { (names, $0) }
    }
    fileprivate func leave() { messages.append("leave"); hosts = [] }
    fileprivate func stop() { messages.append("stop"); if !keepsRowsAtTheEnd { end() } }
    /// Also what the service does when the connection is gone.
    fileprivate func end() { connected = false; hosts = []; sites = []; asking = nil }
    fileprivate func closed() { if connected && !keepsRowsAtTheEnd { end() } }
}

@MainActor private final class FakeRoutePort: RoutePort {
    private let network: FakeNetwork
    init(_ network: FakeNetwork) { self.network = network }
    func open() async throws { try network.open() }
    func update(add: [UInt32], release: [UInt32], sites: [IPv4CIDR]?) async throws -> [UInt32] {
        try network.update(add, release, sites)
    }
    func answer(_ names: [String], port: UInt16?) async throws { try network.answer(names, port) }
    func leave() async throws { network.leave() }
    func stop() async throws { network.stop() }
    func close() { network.closed() }
}

/// ADR-EX-RULE-03: one service session, used by either part or by both.
final class RouteSessionTests: XCTestCase {
    @MainActor private var anchor: UInt32 { RouteSession.anchor }
    private func list(_ texts: String...) throws -> [IPv4CIDR] { try texts.map { try IPv4CIDR($0) } }

    @MainActor func testPartsShareOneConnectionAndTheLastOneEndsIt() async throws {
        for first in [RouteSession.Part.applications, .sites] {
            let network = FakeNetwork(), routes = RouteSession(network.environment)
            let second: RouteSession.Part = first == .sites ? .applications : .sites
            let initial = try await routes.join(first)
            let again = try await routes.join(second)
            XCTAssertEqual(initial, again)
            try await routes.change(add: [anchor], release: [])
            try await routes.set(list("8.8.8.0/24", "9.9.9.9/32"))
            let same = try await routes.matches(initial), original = try await routes.original()
            XCTAssertTrue(same)
            XCTAssertEqual(original, initial)
            XCTAssertTrue(routes.markerAsExpected)
            try await routes.leave(first)
            XCTAssertTrue(routes.isOpen)
            XCTAssertEqual(routes.hosts.isEmpty, first == .applications)
            XCTAssertEqual(network.hosts, routes.hosts)
            XCTAssertEqual(network.sites, routes.sites)
            let still = try await routes.matches(initial)
            XCTAssertTrue(still)
            XCTAssertThrowsError(try routes.require(first))
            XCTAssertNoThrow(try routes.require(second))
            try await routes.leave(second)
            XCTAssertFalse(routes.isOpen)
            XCTAssertFalse(network.marker)
            XCTAssertEqual(network.messages.filter { $0 == "open" }.count, 1)
            XCTAssertEqual(network.messages.last, "stop")
        }
    }

    @MainActor func testOnlyExactOwnRowsAreAccepted() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        let initial = try await routes.join(.sites)
        try await routes.set(list("8.8.8.0/24"))
        let clean = try await routes.observation()
        XCTAssertEqual(clean.routes, try FakeNetwork().observation().routes)
        network.foreign = [.init(destination: try IPv4CIDR("9.9.9.9/32"), gateway: "192.168.50.1", interface: "en7", flags: "UGHS2")]
        let changed = try await routes.matches(initial)
        XCTAssertFalse(changed)
        do { _ = try await routes.original(); XCTFail("Foreign row accepted") }
        catch { XCTAssertEqual(error as? ApplicationSplitFailure, .network) }
    }

    /// A host that a site covers has no row of its own on either side.
    @MainActor func testCoveredHostsAreNotExpectedInTheTable() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        let initial = try await routes.join(.applications), host = try IPv4Address("8.8.8.8").rawValue
        try await routes.change(add: [anchor], release: [])
        try await routes.change(add: [host], release: [])
        try await routes.join(.sites)
        try await routes.set(list("8.8.8.0/24"))
        XCTAssertEqual(routes.scopedHosts, [anchor])
        var same = try await routes.matches(initial)
        XCTAssertTrue(same)
        try await routes.leave(.sites)
        XCTAssertEqual(routes.scopedHosts, [anchor, host])
        same = try await routes.matches(initial)
        XCTAssertTrue(same)
    }

    @MainActor func testRefusedHostsAreNotExpectedInTheTable() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        let bad = try IPv4Address("8.8.8.8").rawValue, good = try IPv4Address("8.8.4.4").rawValue
        network.refusedHosts = [bad]
        let initial = try await routes.join(.applications)
        var refused = try await routes.change(add: [anchor], release: [])
        XCTAssertEqual(refused, [])
        refused = try await routes.change(add: [bad, good], release: [])
        XCTAssertEqual(refused, [bad])
        XCTAssertEqual(routes.hosts, [anchor, good])
        XCTAssertTrue(routes.markerAsExpected)
        let same = try await routes.matches(initial)
        XCTAssertTrue(same)
        try await routes.leave(.applications)
        XCTAssertFalse(network.marker)
    }

    @MainActor func testARefusedListKeepsTheSessionAndAnyOtherErrorEndsBothParts() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        try await routes.join(.applications)
        try await routes.change(add: [anchor], release: [])
        try await routes.join(.sites)
        try await routes.set(list("9.9.9.9/32"))
        network.refusesSites = true
        do { try await routes.set(list("8.8.8.8/32")); XCTFail("Refusal lost") }
        catch { XCTAssertEqual(error as? RouteServiceError, .sites) }
        XCTAssertTrue(routes.isOpen)
        XCTAssertEqual(routes.sites, try list("9.9.9.9/32"))
        XCTAssertNoThrow(try routes.require(.applications))
        network.updateError = .changed
        do { try await routes.change(add: [1], release: []); XCTFail("Error lost") }
        catch { XCTAssertEqual(error as? RouteServiceError, .changed) }
        XCTAssertFalse(routes.isOpen)
        for part in [RouteSession.Part.applications, .sites] {
            XCTAssertThrowsError(try routes.require(part)) { XCTAssertEqual($0 as? RouteServiceError, .changed) }
            try await routes.leave(part) // Nothing left to undo.
        }
    }

    @MainActor func testLaunchAuditsOrphanRoutesWithoutInventingAnOnRequest() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let network = house.base.network
        try network.open()
        _ = try network.update([1], [], nil)
        network.keepsRowsAtTheEnd = true
        network.closed()
        house.product.resume()
        try await house.until { house.product.power.state == .off && !network.marker }
        XCTAssertEqual(network.messages.filter { $0 == "audit" }.count, 1)
        XCTAssertNil(house.product.current)
    }

    @MainActor func testRowsLeftBehindAreReportedAndAudited() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        try await routes.join(.sites)
        try await routes.set(list("9.9.9.9/32"))
        network.keepsRowsAtTheEnd = true
        do { try await routes.leave(.sites); XCTFail("Residue ignored") }
        catch { XCTAssertEqual(error as? ApplicationSplitFailure, .scopeRecovery) }
        XCTAssertFalse(routes.markerAsExpected)
        do { try await routes.join(.sites); XCTFail("Started over residue") }
        catch { XCTAssertEqual(error as? ApplicationSplitFailure, .scopeRecovery) }
        // The service found rows that are not what it wrote down. Only a restart helps.
        network.auditFails = true
        do { try await routes.audit(); XCTFail("Refusal lost") }
        catch { XCTAssertEqual(error as? ApplicationSplitFailure, .leftover) }
        XCTAssertFalse(routes.markerAsExpected)
        network.auditFails = false
        try await routes.audit()
        XCTAssertTrue(routes.markerAsExpected)
        network.keepsRowsAtTheEnd = false
        try await routes.join(.sites)
        try await routes.leave(.sites)
    }

    /// ADR-EX-INT-20: after an update the old service still runs, and it can only look.
    @MainActor func testAServiceFromBeforeAnUpdateIsReplacedWhenItCannotCleanUp() async throws {
        func run(answers: [RouteServiceError?], updated: Bool) async -> (steps: [String], error: RouteServiceError?) {
            var steps: [String] = [], left = answers
            do {
                try await RouteEnvironment.audit(ask: { steps.append("ask"); if let error = left.removeFirst() { throw error } },
                                                 replace: { steps.append("replace"); return updated })
                return (steps, nil)
            } catch { return (steps, error as? RouteServiceError) }
        }
        var result = await run(answers: [nil], updated: true)
        XCTAssertEqual(result.steps, ["ask"]); XCTAssertNil(result.error)
        result = await run(answers: [.cleanup, nil], updated: true)
        XCTAssertEqual(result.steps, ["ask", "replace", "ask"]); XCTAssertNil(result.error)
        result = await run(answers: [.cleanup, .cleanup], updated: true)
        XCTAssertEqual(result.steps, ["ask", "replace", "ask"]); XCTAssertEqual(result.error, .cleanup)
        // It answered, but its own check did not get through.
        result = await run(answers: [.changed, nil], updated: true)
        XCTAssertEqual(result.steps, ["ask", "replace", "ask"]); XCTAssertNil(result.error)
        for refusal in [RouteServiceError.cleanup, .changed] {
            result = await run(answers: [refusal], updated: false)
            XCTAssertEqual(result.steps, ["ask", "replace"]); XCTAssertEqual(result.error, refusal)
        }
        // It may be busy with a session, or not answer at all. Then nobody takes its place.
        for error in [RouteServiceError.busy, .timedOut, .unavailable, .rejected] {
            result = await run(answers: [error], updated: true)
            XCTAssertEqual(result.steps, ["ask"]); XCTAssertEqual(result.error, error)
        }
    }

    @MainActor func testAFailedOpeningLeavesNoSession() async throws {
        let network = FakeNetwork(), routes = RouteSession(network.environment)
        network.openError = .outdated
        do { try await routes.join(.sites); XCTFail("Opened") }
        catch { XCTAssertEqual(error as? RouteServiceError, .outdated) }
        XCTAssertFalse(routes.isOpen)
        XCTAssertEqual(network.messages, ["prepare", "open"])
        try await routes.leave(.sites)
    }
}

@MainActor private final class SiteFixture {
    let network = FakeNetwork()
    let changes = FakeChanges()
    var time: TimeInterval = 0
    let names = FakeResolver()
    lazy var routes = RouteSession(network.environment)
    lazy var sites = SiteSplit(routes: routes, changes: changes, pace: .milliseconds(5),
                               clock: { [unowned self] in time }, resolve: { [names] in try names.answer($0) })

    func start(_ rules: [ExternalSavedRule]) {
        let document = ApplicationFixture.saved(rules)
        sites.start(document) { try SiteSelection(document) }
    }
    func wait(_ phase: SiteSplit.Phase) async throws {
        for _ in 0..<900 where sites.phase != phase { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(sites.phase, phase, sites.feedback ?? "")
    }
    func wait(until done: () -> Bool) async throws {
        for _ in 0..<900 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done())
    }
}

@MainActor private final class Saved {
    var list: SavedSplitList
    init(_ list: SavedSplitList) { self.list = list }
}

final class FakeResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: [String]] = [:]
    private var log: [String] = []
    var asked: [String] { lock.withLock { log } }
    func set(_ name: String, _ addresses: [String]?) { lock.withLock { table[name] = addresses } }
    func answer(_ name: String) throws -> [IPv4Address] {
        let found = lock.withLock { log.append(name); return table[name] }
        guard let found else { throw ExternalError.domainResolutionFailed }
        return try found.map { try IPv4Address($0) }
    }
}

final class SiteSplitTests: XCTestCase {
    private let site = ExternalSavedRule(kind: .domain, target: "a.example")
    private let block = ExternalSavedRule(target: "8.8.8.0/24")

    @MainActor func testSitesRunAloneAndCloseWithNothingLeft() async throws {
        let f = SiteFixture()
        f.names.set("a.example", ["9.9.9.9"])
        f.start([site, block, .init(kind: .domain, target: "off.example", enabled: false), ApplicationFixture.rule])
        XCTAssertTrue(f.sites.locked)
        try await f.wait(.running)
        XCTAssertEqual(f.network.sites.map(\.shortText), ["8.8.8.0/24", "9.9.9.9"])
        XCTAssertTrue(f.network.hosts.isEmpty)
        XCTAssertEqual(f.names.asked, ["a.example"])
        XCTAssertEqual(f.sites.choice.addresses["a.example"]?.map(\.description), ["9.9.9.9"])
        f.sites.stop()
        try await f.wait(.idle)
        XCTAssertFalse(f.sites.failed)
        XCTAssertFalse(f.network.marker)
        XCTAssertNil(f.sites.selection)
        XCTAssertEqual(f.changes.runs, [true, false])
    }

    @MainActor func testRulesThatCannotRunAreNamedBeforeAnythingOpens() async throws {
        for (rules, message) in [([], ExternalSites.Problem.none.message),
                                 ([.init(target: "8.0.0.0/8")], ExternalSites.Problem.tooWide("8.0.0.0/8").message),
                                 ([site], ExternalSites.Problem.unanswered("a.example").message)] as [([ExternalSavedRule], String)] {
            let f = SiteFixture()
            f.start(rules)
            try await f.wait(.idle)
            XCTAssertTrue(f.sites.failed)
            XCTAssertEqual(f.sites.feedback, message)
            XCTAssertTrue(f.network.messages.isEmpty)
        }
        let f = SiteFixture()
        f.start([.init(target: "192.168.50.77/32")]) // The user's own network is judged with an open session.
        try await f.wait(.idle)
        XCTAssertEqual(f.sites.feedback, ExternalSites.Problem.refused("192.168.50.77", .protectedRange).message)
        XCTAssertFalse(f.network.marker)
    }

    @MainActor func testAnswersAreFollowedAndAFailedLookupKeepsThem() async throws {
        let f = SiteFixture()
        f.names.set("a.example", ["9.9.9.1"])
        f.start([site])
        try await f.wait(.running)
        f.names.set("a.example", ["9.9.9.2"])
        f.time = 60
        try await f.wait { f.network.sites.count == 2 }
        f.names.set("a.example", nil)
        f.time = 120
        try await f.wait { f.names.asked.count == 3 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(f.network.sites.map(\.shortText), ["9.9.9.1", "9.9.9.2"])
        // The old address goes once nothing has named it for ten minutes.
        f.names.set("a.example", ["9.9.9.2"])
        f.time = 661
        try await f.wait { f.network.sites.map(\.shortText) == ["9.9.9.2"] }
        // A list the service does not accept keeps the previous one.
        f.names.set("a.example", ["9.9.9.3"])
        f.network.refusesSites = true
        f.time = 721
        let asked = f.names.asked.count
        try await f.wait { f.names.asked.count > asked }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(f.sites.phase, .running)
        XCTAssertEqual(f.network.sites.map(\.shortText), ["9.9.9.2"])
        f.sites.stop()
        try await f.wait(.idle)
    }

    @MainActor func testANetworkOrRuleChangeEndsTheSession() async throws {
        let f = SiteFixture()
        f.start([block])
        try await f.wait(.running)
        f.network.index = 9
        f.changes.note()
        try await f.wait(.idle)
        XCTAssertEqual(f.sites.feedback, ApplicationSplitFailure.network.message)
        XCTAssertFalse(f.network.marker)

        let g = SiteFixture(), document = ApplicationFixture.saved([block]), edited = ApplicationFixture.saved([block])
        let saved = Saved(document)
        g.sites.start(document) { try SiteSelection(saved.list) }
        try await g.wait(.running)
        saved.list = edited
        g.changes.note()
        try await g.wait(.idle)
        XCTAssertEqual(g.sites.feedback, ApplicationSplitFailure.changed.message)
        XCTAssertFalse(g.network.marker)
    }

    @MainActor func testResidueWaitsForAConfirmedCheck() async throws {
        let f = SiteFixture()
        f.start([block])
        try await f.wait(.running)
        f.network.keepsRowsAtTheEnd = true
        f.sites.stop()
        try await f.wait(.recovery)
        XCTAssertTrue(f.sites.locked)
        f.start([block])
        XCTAssertEqual(f.sites.phase, .recovery)
        XCTAssertEqual(f.sites.feedback, "上次的临时设置还没有清理完。请点「检查并清理」。")
        f.network.auditFails = true
        f.sites.recover()
        try await f.wait(.recovery)
        XCTAssertEqual(f.sites.feedback, ApplicationSplitFailure.leftover.message)
        XCTAssertTrue(ApplicationSplitFailure.leftover.message.contains("在方便时重启这台 Mac"))
        f.network.auditFails = false
        f.sites.recover()
        try await f.wait(.idle)
        XCTAssertFalse(f.network.marker)
        XCTAssertFalse(f.sites.failed)
    }

    /// A browser that asks for the system's DNS server itself, as on a real Mac.
    @MainActor func testAnAddressWithoutADirectRouteDoesNotEndTheSession() async throws {
        let app = ApplicationFixture()
        defer { app.cleanup() }
        let bad = try IPv4Address("8.8.8.8").rawValue, good = try IPv4Address("1.0.0.1").rawValue
        app.network.needsService = true
        app.network.dns = ["8.8.8.8", "198.18.0.1", "192.168.50.1"]
        app.network.refusedHosts = [bad]
        app.port.asks = [[bad, good], [], [bad]]
        let split = app.make()
        try await app.authorize(split)
        app.begin(split)
        try await app.wait(split, .running)
        for _ in 0..<300 where app.port.refused.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(app.port.refused, [[bad], [bad]])
        XCTAssertEqual(app.port.granted, [[good]])
        // Only the public one can be a destination of its own.
        XCTAssertEqual(app.port.plan?.resolvers, [bad])
        XCTAssertEqual(split.phase, .running)
        XCTAssertEqual(app.network.hosts, [RouteSession.anchor, good])
        split.stop()
        try await app.wait(split, .idle)
        XCTAssertFalse(split.failed)
        XCTAssertFalse(app.network.marker)
    }

    /// The check before the start needs that address. Trying again would not help.
    @MainActor func testARefusedCheckSaysWhyAndIsNotRepeated() async throws {
        let app = ApplicationFixture()
        defer { app.cleanup() }
        app.network.needsService = true
        app.network.dns = ["223.5.5.5"]
        app.network.refusedHosts = [RouteSession.anchor]
        let split = app.make()
        try await app.authorize(split)
        app.begin(split)
        for _ in 0..<300 where split.reason == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await app.wait(split, .idle)
        XCTAssertEqual(split.reason as? ApplicationSplitFailure, .checkRefused)
        XCTAssertFalse(SplitSwitch.passing(try XCTUnwrap(split.reason)))
        XCTAssertTrue(split.feedback?.contains("DNS") == true)
        XCTAssertEqual(app.port.starts, 0)
        XCTAssertFalse(app.network.marker)
    }

    /// Selected applications and sites at the same time, closed in either order.
    @MainActor func testBothPartsRunTogetherAndCloseSeparately() async throws {
        for applicationsFirst in [true, false] {
            let f = SiteFixture(), app = ApplicationFixture()
            defer { app.cleanup() }
            f.network.needsService = true
            let host = try IPv4Address("1.0.0.1").rawValue
            app.port.asks = [[host]]
            app.routes = f.routes
            let split = app.make()
            try await app.authorize(split)
            f.start([block])
            app.begin(split)
            try await f.wait(.running)
            try await app.wait(split, .running)
            try await f.wait { f.network.hosts == [RouteSession.anchor, host] && app.port.granted == [[host]] }
            XCTAssertEqual(f.network.messages.filter { $0 == "open" }.count, 1)
            let parts = SplitParts(apps: split, sites: f.sites)
            XCTAssertTrue(split.phase == .running && f.sites.phase == .running)
            if applicationsFirst {
                split.stop()
                try await app.wait(split, .idle)
                XCTAssertFalse(split.failed)
                XCTAssertTrue(f.network.hosts.isEmpty)
                XCTAssertEqual(f.network.sites.map(\.shortText), ["8.8.8.0/24"])
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(f.sites.phase, .running)
                parts.stop()
                try await f.wait(.idle)
            } else {
                f.sites.stop()
                try await f.wait(.idle)
                XCTAssertFalse(f.sites.failed)
                XCTAssertTrue(f.network.sites.isEmpty)
                XCTAssertEqual(f.network.hosts, [RouteSession.anchor, host])
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(split.phase, .running)
                parts.stop()
                try await app.wait(split, .idle)
            }
            XCTAssertFalse(parts.locked)
            XCTAssertFalse(f.network.marker)
            XCTAssertNil(app.port.owner)
        }
    }

    /// Whichever part notices first, both end, and each says why.
    @MainActor func testAServiceErrorEndsBothParts() async throws {
        let f = SiteFixture(), app = ApplicationFixture()
        defer { app.cleanup() }
        f.network.needsService = true
        app.routes = f.routes
        let split = app.make()
        try await app.authorize(split)
        f.start([block])
        app.begin(split)
        try await f.wait(.running)
        try await app.wait(split, .running)
        f.network.updateError = .changed
        try await f.wait(.idle)
        try await app.wait(split, .idle)
        XCTAssertEqual(split.feedback, ApplicationSplit.message(RouteServiceError.changed))
        XCTAssertEqual(f.sites.feedback, split.feedback)
        XCTAssertFalse(f.network.marker)
    }
}
#endif
