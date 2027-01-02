// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import AppCore
import ExternalCore
@testable import ExternalPreview
@testable import ProviderConfiguration

/// The product on synthetic parts, in a folder of its own.
@MainActor final class House {
    let base = ApplicationFixture()
    let root: URL
    let lists: SplitListModel
    let product: SplitProduct
    let vpn = ConnectionPort()
    let items: LoginItems
    let notes = Notes()
    private let secrets: SavedItems
    /// The Mac has a network.
    var online = true
    /// What this Mac has, for the part next to a tunnel.
    var installed = [ApplicationFixture.app]
    /// While true, macOS still has to allow the extension.
    var asks = false

    /// `before` is the app as it was before a new start, with everything it saved.
    init(after before: House? = nil, guardStore: Bool = false, leaving: Duration = .seconds(10), externalApps: [ExternalInstalledApplication] = [ApplicationFixture.app]) throws {
        items = before?.items ?? LoginItems(); secrets = before?.secrets ?? SavedItems()
        // The drafts are only opened below a private folder without links in its path.
        root = before?.root ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        if let before { base.defaults = before.base.defaults } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let drafts = root.appendingPathComponent("drafts")
        let model = SplitListModel(store: guardStore ? SplitListStore(prototypeDirectory: root) : SplitListStore(directory: root, earlier: .init(external: root, connections: drafts, current: SplitMemory(defaults: base.defaults).earlier)))
        lists = model
        installed = externalApps
        let split = base.make(installed: externalApps)
        let sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let pace = SplitSwitch.Pace(retries: [.milliseconds(20)], settle: .milliseconds(1), look: .milliseconds(50),
                                    approval: .milliseconds(5), approvalLimit: .milliseconds(200), leaving: leaving)
        let power = SplitSwitch(split: split, sites: sites, pace: pace, workspace: { try await model.confirmed(.except) }, watch: { _ in })
        model.onSaved = { [weak power] in power?.listSaved() }
        let files = ManagedConfigurationFiles(backend: secrets, own: SavedItems()), port = vpn
        final class Gate { weak var house: House? }
        let gate = Gate()
        let tunnel = ManagedConnection(enabled: true, files: files, openPort: { port }, otherVPN: { false },
            allowExtension: { asking in
                while gate.house?.asks == true { asking(); try await Task.sleep(for: .milliseconds(5)) }
            }, installed: { list in
                try list.enabledRules.map { try XCTUnwrap(ManagedApplicationRule(identifier: $0.applicationIdentifier!, requirement: "identifier x")) }
            }, programs: TunnelApplications(port: base.port, defaults: base.defaults, pace: pace, beat: .milliseconds(10), regions: ApplicationFixture.regions) {
                try ApplicationReview(selection: $0, installed: gate.house?.installed ?? [])
            }, network: { .init(interface: gate.house?.online == false ? nil : "en0") }, defaults: base.defaults)
        product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel,
            connections: ConnectionLibrary(drafts: ConnectionDrafts(directory: drafts), files: files, defaults: base.defaults),
            lists: model, login: LoginStart(items.system, defaults: base.defaults), alerts: StopAlerts(notes.system, defaults: base.defaults), regions: ApplicationFixture.regions, defaults: base.defaults, pace: pace,
            inspectApplications: { list in
                ApplicationAudit(list: list, installed: gate.house?.installed ?? [], defaults: gate.house?.base.defaults)
            })
        gate.house = self
    }
    /// A saved connection, by default one that may carry everything.
    func connect(_ name: String = "Work", _ allowed: String = "0.0.0.0/0") async throws -> ProfileDraft {
        try await saved()
        let file = Data("""
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 198.51.100.9:51820
        AllowedIPs = \(allowed)
        """.utf8)
        var draft = ProfileDraft(name: name)
        draft.wireGuard = try WireGuardImport.parse(file)
        try await product.connections.add(draft, file: file)
        return draft
    }
    func cleanup() { base.cleanup(); try? FileManager.default.removeItem(at: root) }
    func until(_ line: UInt = #line, _ done: () -> Bool) async throws {
        for _ in 0..<800 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), product.summary.title, line: line)
    }
    func saved(_ line: UInt = #line) async throws { try await until(line) { !lists.busy && lists.lists != nil && product.connections.loaded } }
    /// The server has answered.
    func answer(_ line: UInt = #line) async throws {
        try await until(line) { product.tunnel.phase == .connecting }
        vpn.answers = true; vpn.become(.connected)
        try await until(line) { product.summary.tone == .on }
    }
}

@MainActor
final class SplitProductTests: XCTestCase {
    private let site = "9.9.9.9"

    /// EX-INCLUDE-02. The same final synthetic network, reached in opposite
    /// orders. Compare what is actually submitted, not the window's label.
    func testStartupOrderDoesNotInvertTheExternalSelection() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, port = house.base.port, network = house.base.network
        try await house.saved()
        try product.editor.add([ApplicationFixture.app])
        try product.editor.add(site)
        try await house.saved()

        // First the VPN, then a new split.
        network.index = 9
        product.turn(.except)
        try await house.until { product.power.state == .on }
        let first = try XCTUnwrap(port.plan)
        let addresses = network.sites
        XCTAssertEqual(first.interfaceIndex, 9)
        XCTAssertNil(first.tunnel)
        XCTAssertEqual(first.applications.map(\.identifier), [ApplicationFixture.id])
        XCTAssertEqual(first.applications.map(\.delivery), [.direct])
        XCTAssertEqual(addresses.map(\.description), [site + "/32"])
        product.turn(.off)
        try await house.until { product.power.state == .off }
        XCTAssertNil(port.owner)
        XCTAssertFalse(network.marker)

        // Now arm the split before there is a VPN. The pre-VPN interface
        // changes while waiting. Do not reuse it or start either half early.
        network.vpn = false
        network.index = 7
        product.turn(.except)
        try await house.until { product.power.state == .paused(.vpn) }
        XCTAssertEqual(port.starts, 1)
        XCTAssertNil(port.owner)
        XCTAssertFalse(network.connected)
        XCTAssertFalse(network.marker)
        network.index = 9
        network.vpn = true
        try await house.until { product.power.state == .on }
        XCTAssertEqual(port.starts, 2)
        XCTAssertEqual(port.plan, first)
        XCTAssertEqual(network.sites, addresses)
        let session = try XCTUnwrap(port.owner)
        product.turn(.only)
        XCTAssertEqual(product.position, .except)
        XCTAssertEqual(port.owner, session)
        XCTAssertEqual(network.sites, addresses)
        product.turn(.off)
        try await house.until { product.power.state == .off }
        XCTAssertNil(port.owner)
        XCTAssertFalse(network.marker)
        XCTAssertTrue(network.vpn)
    }

    func testDefaultDirectCannotArmItselfBeforeAnExternalVPNConnects() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, network = house.base.network
        try await house.saved()
        try product.lists.edit(.only) { $0 = [ApplicationFixture.rule] }
        try await house.saved()
        for connected in [false, true] {
            network.vpn = connected
            product.turn(.only)
            XCTAssertTrue(product.notice?.text.contains("只支持") == true)
            XCTAssertEqual(product.power.state, .off)
            XCTAssertNil(product.current)
            XCTAssertEqual(house.base.port.starts, 0)
            XCTAssertFalse(network.connected)
            XCTAssertFalse(network.marker)
        }
    }

    func testModeNamesKeepTheSameListsAndSavedValues() {
        XCTAssertEqual(SplitPosition.allCases.map(\.name), ["关闭", "默认 VPN", "默认直连"])
        XCTAssertEqual(SplitPosition.off.detail(for: .app), "不分流")
        XCTAssertEqual(SplitPosition.off.detail(for: .wireGuard), "不连接")
        for source in SplitSource.allCases {
            XCTAssertEqual(SplitPosition.except.detail(for: source), "选中的直连")
            XCTAssertEqual(SplitPosition.only.detail(for: source), "选中的走 VPN")
        }
        XCTAssertEqual(SplitWay(rawValue: "except")?.name, "默认 VPN")
        XCTAssertEqual(SplitWay(rawValue: "except")?.entry, "不走 VPN")
        XCTAssertEqual(SplitWay(rawValue: "only")?.name, "默认直连")
        XCTAssertEqual(SplitWay(rawValue: "only")?.entry, "走 VPN")
    }

    /// First use to a running split, an edit while it runs, and leaving.
    func testFromAnEmptyListToARunningSplit() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        XCTAssertEqual(product.source, .app); XCTAssertEqual(product.position, .off); XCTAssertNil(product.notice)
        product.turn(.except) // Nothing to do yet, and that is said.
        XCTAssertEqual(product.position, .off); XCTAssertTrue(product.notice?.text.hasPrefix("先在下面添加") == true)
        try product.editor.add([ApplicationFixture.app])
        XCTAssertTrue(product.rules[0].enabled)
        product.turn(.except) // The list may still be on its way to the disk.
        XCTAssertEqual(product.position, .except); XCTAssertNil(product.notice)
        try await house.until { product.power.state == .on }
        XCTAssertEqual(product.summary, .init(title: "默认 VPN", detail: "选中的 1 项直连，仅分流 IPv4", tone: .on, vpn: "其他 IPv4 流量", direct: "选中的 1 项"))
        XCTAssertEqual(product.status(product.rules[0]).tone, .quiet) // Connected, not yet answered.

        try product.editor.add("9.9.9.9, 9.9.9.9")
        try await house.until { product.sites.phase == .running && product.power.state == .on }
        XCTAssertEqual(product.rules.count, 2); XCTAssertEqual(product.summary.direct, "选中的 2 项")
        XCTAssertEqual(product.rules.map(\.kind), [.application, .ipCIDR])
        XCTAssertEqual(product.status(product.rules[1]), .init(text: "正在直接连接", tone: .good))
        XCTAssertEqual(house.base.port.starts, 1) // The application went on meanwhile.

        var asked = 0, left = false
        XCTAssertEqual(product.mayQuit(ask: { asked += 1; return false }, go: { left = true }), .terminateCancel)
        XCTAssertEqual(product.power.state, .on)
        XCTAssertEqual(product.mayQuit(ask: { asked += 1; return true }, go: { left = true }), .terminateCancel)
        XCTAssertEqual(product.mayQuit(ask: { asked += 1; return true }, go: {}), .terminateCancel) // Still cleaning up.
        try await house.until { left }
        XCTAssertEqual(asked, 2); XCTAssertFalse(house.base.network.marker); XCTAssertNil(house.base.port.owner)
        XCTAssertEqual(product.mayQuit(ask: { false }, go: {}), .terminateNow)
    }

    func testAReasonIsShownWithWhatHelpsAndAClosedAppLeavesAtOnce() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.base.port.onActivate = { throw ApplicationSplitFailure.restricted }
        product.turn(.except)
        try await house.until { product.power.state == .off }
        XCTAssertEqual(product.notice, .init(text: ApplicationSplitFailure.restricted.message, action: .permissions))
        XCTAssertTrue(product.needsUser); XCTAssertTrue(product.switchable); XCTAssertEqual(product.position, .off)
        product.dismissNotice(); XCTAssertNil(product.notice)
        XCTAssertEqual(product.mayQuit(ask: { XCTFail(); return false }, go: {}), .terminateNow)
    }

    func testListActionsKeepTheListWhenTheInputIsWrong() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product, editor = product.editor
        for text in ["8.0.0.0/8", "not a name", "*.com"] { XCTAssertThrowsError(try editor.add(text), text) }
        XCTAssertTrue(product.rules.isEmpty)
        XCTAssertEqual(try editor.add("https://example.com/start\n9.9.9.9\nexample.com"), .site)
        XCTAssertEqual(product.rules.map(\.target), ["example.com", "9.9.9.9/32"])
        XCTAssertThrowsError(try editor.add("example.com")) { XCTAssertEqual($0 as? RuleInputError, .duplicate) }
        let name = product.rules[0]
        XCTAssertThrowsError(try editor.edit(name, "9.9.9.9"))
        try editor.edit(name, "www.example.com")
        XCTAssertEqual(product.rules[0].target, "www.example.com"); XCTAssertEqual(product.rules[0].id, name.id)
        for rule in product.rules { try editor.enable(rule, false) }
        product.turn(.except)
        XCTAssertEqual(product.notice?.text, "清单里的项目都关着。先打开至少一个。"); XCTAssertEqual(product.position, .off)
        try editor.add("www.example.com"); XCTAssertTrue(product.rules[0].enabled) // Adding it again means using it.
        try editor.remove(product.rules[1]); try await house.saved()
        // What was saved is what the next start of the app reads.
        let again = SplitListModel(store: SplitListStore(directory: house.root))
        for _ in 0..<400 where again.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(again.lists, house.lists.lists); XCTAssertEqual(again.rules(.except), product.rules)
    }

    func testAListThatCannotBeSavedGoesBackToWhatIsOnTheDisk() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        try product.editor.add("example.com"); try await house.saved()
        // Another app window, or an older version, has saved something else meanwhile.
        let other = SplitListModel(store: SplitListStore(directory: house.root))
        try await house.until { other.lists != nil && !other.busy }
        try other.edit(.except) { $0.append(.init(kind: .domain, target: "other.example")) }
        try await house.until { !other.busy }
        try product.editor.add("lost.example"); XCTAssertEqual(product.rules.count, 2)
        try await house.saved()
        XCTAssertEqual(product.rules.map(\.target), ["example.com", "other.example"]); XCTAssertEqual(product.notice?.action, .lists)
        product.dismissNotice(); XCTAssertNil(product.notice)
        try product.editor.add("found.example"); try await house.saved()
        XCTAssertEqual(product.rules.count, 3); XCTAssertNil(product.notice)
    }

    // MARK: Which VPN and which way

    func testLookingAtAnotherVPNChangesNothing() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        try product.editor.add(site); product.turn(.except)
        try await house.until { product.power.state == .on }
        product.look(at: .wireGuard)
        XCTAssertTrue(product.needsFile); XCTAssertFalse(product.switchable); XCTAssertEqual(product.summary.title, "添加 WireGuard 配置文件")
        product.turn(.only); XCTAssertEqual(product.power.state, .on)
        XCTAssertEqual(product.current, .init(source: .app, way: .except)); XCTAssertEqual(product.position, .off)
        _ = try await house.connect()
        XCTAssertFalse(product.needsFile); XCTAssertEqual(product.summary.title, "已关闭"); XCTAssertTrue(product.summary.detail.contains("正在使用 VPN 应用"))
        XCTAssertEqual(product.rules.map(\.target), ["9.9.9.9/32"]) // The same list for each VPN.
        // The other application still holds its tunnel. What is on stays on.
        product.turn(.except)
        XCTAssertTrue(product.notice?.text.contains("先在它里面断开") == true); XCTAssertEqual(product.power.state, .on)
        product.look(at: .app); XCTAssertNil(product.notice); XCTAssertEqual(product.position, .except)
        XCTAssertTrue(product.obstacle(.only)?.contains("默认直连") == true)
        product.turn(.only) // Explained instead of done.
        XCTAssertEqual(product.position, .except); XCTAssertEqual(product.notice?.text, product.obstacle(.only)); XCTAssertEqual(product.way, .except)
        product.turn(.off); try await house.until { product.power.state == .off }
        // The next start looks at the same one.
        product.look(at: .wireGuard); product.show(.only)
        let next = try House(after: house).product
        XCTAssertEqual(next.source, .wireGuard); XCTAssertEqual(next.way, .only); XCTAssertNil(next.current)
    }

    func testFromOneWayToTheOtherWithoutAQuestion() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        let work = try await house.connect()
        product.look(at: .wireGuard)
        product.turn(.except) // Everything uses it; no list is needed.
        try await house.answer()
        XCTAssertEqual(product.summary, .init(title: "默认 VPN", detail: "全部流量都走 VPN", tone: .on, vpn: "全部流量", direct: "没有流量"))
        product.turn(.only) // Nothing selected: the list is shown, and the connection stays.
        XCTAssertEqual(product.way, .only); XCTAssertEqual(product.position, .except); XCTAssertEqual(product.tunnel.phase, .connected)
        XCTAssertFalse(product.shownIsOn); XCTAssertTrue(product.notice?.text.contains("走 VPN 的应用、网站、IP 或地区") == true)
        try product.editor.add("intranet.example.com"); product.turn(.only)
        XCTAssertEqual(product.position, .only); XCTAssertEqual(product.summary.title, "正在切换到「默认直连」")
        try await house.until { product.tunnel.phase == .stopping }
        try await Task.sleep(for: .milliseconds(100)); XCTAssertEqual(house.vpn.deliveries, 1) // Not before the first is gone.
        house.vpn.become(.idle)
        try await house.answer()
        XCTAssertEqual(house.vpn.deliveries, 2); XCTAssertEqual(product.summary.vpn, "选中的 1 项"); XCTAssertEqual(product.connection, work)
        XCTAssertEqual(product.tunnel.run?.scope, .listed)
        XCTAssertEqual(product.summary.title, "默认直连")
        product.turn(.off); XCTAssertEqual(product.position, .off); house.vpn.become(.idle)
        try await house.until { product.summary.title == "已关闭" }

        // On to the other application's VPN, and back while that VPN is not there.
        product.turn(.only); try await house.answer()
        product.look(at: .app); try product.editor.add(site); product.turn(.except)
        XCTAssertEqual(product.current?.source, .app); house.base.network.vpn = false; house.vpn.become(.idle)
        try await house.until { product.power.state == .paused(.vpn) }
        XCTAssertEqual(product.summary.direct, "全部流量")
        product.look(at: .wireGuard); product.turn(.only)
        try await house.until { product.power.state == .off }
        try await house.answer(); XCTAssertEqual(house.vpn.deliveries, 4)
    }

    /// Whatever was not cleaned up comes first. The switch does not do it later by surprise.
    func testAChangeIsDroppedWhenTheCleanupFails() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        _ = try await house.connect()
        try product.editor.add([ApplicationFixture.app]); product.turn(.except)
        try await house.until { product.power.state == .on }
        house.base.port.failCleanup = true; house.base.network.vpn = false; house.base.changes.note()
        try await house.until { product.power.state == .recovery }
        XCTAssertTrue(product.summary.recovers); XCTAssertFalse(product.switchable)
        product.look(at: .wireGuard); XCTAssertTrue(product.summary.recovers)
        product.turn(.except); XCTAssertEqual(house.vpn.deliveries, 0)
        house.base.port.failCleanup = false
        product.power.recover()
        try await house.until { product.power.state == .off && product.switchable }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(house.vpn.deliveries, 0); XCTAssertNil(product.current)
    }

    /// With a VPN from a file, everything can be selected together, both ways (ADR-MG-APP-01).
    func testApplicationsAndTargetsTogetherNextToAVPNFromAFile() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, port = house.base.port
        func row(_ kind: ExternalSavedRuleKind) throws -> RuleRowStatus { product.status(try XCTUnwrap(product.rules.first { $0.kind == kind })) }
        _ = try await house.connect()
        try product.editor.add([ApplicationFixture.app]); try product.editor.add(site); try await house.saved()
        product.look(at: .wireGuard)
        XCTAssertNil(product.notice); XCTAssertEqual(try row(.application), .init())
        product.turn(.except); try await house.answer()
        XCTAssertEqual(product.summary.direct, "选中的 2 项")
        try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(port.plan?.tunnel, .around); XCTAssertEqual(try row(.application), .init(text: "已直接连接，还没有收到回应"))
        XCTAssertEqual(try row(.ipCIDR), .init(text: "正在直接连接", tone: .good))
        // Applications follow the list by themselves, also when none is left for a while.
        let app = try XCTUnwrap(product.rules.first { $0.kind == .application })
        try product.editor.enable(app, false); try await house.until { product.tunnel.programs.phase == .off }
        XCTAssertNil(port.owner); XCTAssertNil(product.notice); XCTAssertEqual(product.summary.direct, "选中的 1 项")
        XCTAssertEqual(try row(.application).text, "没有选中，走 VPN")
        try product.editor.enable(app, true); try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(house.vpn.deliveries, 1); XCTAssertEqual(port.starts, 2)
        // The user has to do something: said once, not tried again and again.
        port.question = { throw ApplicationSplitFailure.configurationRefused }
        try product.editor.enable(app, false); try await house.until { product.tunnel.programs.phase == .off }
        try product.editor.enable(app, true); try await house.until { product.tunnel.programs.phase == .failed }
        XCTAssertEqual(product.notice?.action, .reconnect); XCTAssertTrue(product.notice?.text.contains("它们仍走 VPN") == true)
        XCTAssertEqual(try row(.application), .init(text: "没有生效，仍走 VPN", tone: .attention)); XCTAssertEqual(product.summary.tone, .on)
        port.question = nil
        product.turn(.off); house.vpn.become(.idle); try await house.until { product.current == nil && !product.tunnel.locked }
        XCTAssertNil(product.notice)

        // Only what is selected uses the VPN.
        product.show(.only)
        try product.editor.add([ApplicationFixture.app]); try product.editor.add("intranet.example.com"); try await house.saved()
        XCTAssertEqual(product.rules.map(\.enabled), [true, true])
        product.turn(.only); try await house.answer(); try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(product.tunnel.run?.scope, .listed); XCTAssertEqual(port.plan?.tunnel, .through); XCTAssertEqual(house.vpn.applications, [])
        XCTAssertEqual(product.summary.vpn, "选中的 2 项"); XCTAssertEqual(try row(.application).text, "已走 VPN，还没有收到回应")
        // The application alone is for the system, which takes another connection.
        try product.editor.enable(try XCTUnwrap(product.rules.first { $0.kind == .domain }), false); try await house.saved()
        XCTAssertEqual(product.notice?.action, .reconnect)
        product.reconnect(); house.vpn.become(.idle); try await house.answer()
        XCTAssertEqual(product.tunnel.run?.scope, .applications); XCTAssertEqual(house.vpn.applications.count, 1); XCTAssertNil(port.owner)
        XCTAssertEqual(try row(.application), .init(text: "正在走 VPN", tone: .good))
    }

    /// ADR-RULE-GEO-01, with a VPN from a file and next to another one.
    func testRegionsForEveryApplication() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, port = house.base.port
        func row(_ code: String) throws -> RuleRowStatus { product.status(try XCTUnwrap(product.rules.first { $0.target == code })) }
        let office = try await house.connect("Office", "10.20.0.0/16"); _ = try await house.connect()
        product.look(at: .wireGuard)
        try product.editor.add(regions: ["CN", "HK"]); try await house.saved()
        XCTAssertEqual(product.rules.map(\.text), ["中国大陆", "香港"])
        XCTAssertThrowsError(try product.editor.add(regions: ["QQ"])) { XCTAssertTrue(RuleListEditor.message($0).contains("没有「QQ」")) }
        product.turn(.except); try await house.answer(); try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(product.tunnel.run?.scope, .unlisted); XCTAssertEqual(port.plan?.tunnel, .around); XCTAssertEqual(port.plan?.regions, ["CN", "HK"])
        XCTAssertEqual(try row("CN").text, "已直接连接，还没有收到回应"); XCTAssertEqual(try row("HK").text, "打开那里的网站时生效")
        port.answers = 1; try await house.until { (try? row("CN").tone) == .good }
        // Another country needs no other connection.
        try product.editor.add(regions: ["JP"]); try await house.until { port.plan?.regions.count == 3 && product.tunnel.programs.phase == .on }
        XCTAssertNil(product.notice); XCTAssertEqual(house.vpn.deliveries, 1); XCTAssertEqual(product.summary.direct, "选中的 3 项")

        // Only these use the VPN: the tunnel takes nothing by itself, and says so in its scope.
        product.show(.only); try product.editor.add(regions: ["JP"]); try await house.saved()
        product.turn(.only); house.vpn.become(.idle); try await house.answer(); try await house.until { product.tunnel.programs.phase == .on }
        XCTAssertEqual(product.tunnel.run?.scope, .relayed); XCTAssertEqual(port.plan?.tunnel, .through)
        XCTAssertEqual(house.vpn.applications, []); XCTAssertEqual(product.summary.vpn, "选中的 1 项")
        // An application with them is passed on too, and is not left to the system.
        try product.editor.add([ApplicationFixture.app]); try await house.until { port.plan?.applications.count == 1 && product.tunnel.programs.phase == .on }
        XCTAssertNil(product.notice); XCTAssertEqual(house.vpn.deliveries, 2)
        product.turn(.off); house.vpn.become(.idle); try await house.until { product.current == nil && !product.tunnel.locked }
        // A file that lets only some addresses into the VPN cannot carry a country.
        product.use(office); XCTAssertThrowsError(try product.editor.add(regions: ["US"])) { XCTAssertTrue(RuleListEditor.message($0).contains("一部分地址")) }
        product.turn(.only); try await house.until { product.notice != nil }
        XCTAssertNil(product.current); XCTAssertEqual(house.vpn.deliveries, 2); XCTAssertTrue(product.notice?.text.contains("不能选地区") == true, product.notice?.text ?? "")

        product.look(at: .app); try product.lists.edit(.except) { $0.removeAll { $0.target != "CN" } }; try await house.saved()
        product.turn(.except); try await house.until { product.power.state == .on }
        XCTAssertEqual(port.plan?.regions, ["CN"]); XCTAssertEqual(port.plan?.tunnel, nil); XCTAssertEqual(port.plan?.applications, [])
        XCTAssertEqual(product.sites.phase, .idle)
        try await house.until { (try? row("CN")) == .init(text: "正在直接连接", tone: .good) }
        product.turn(.off); try await house.until { product.power.state == .off }
    }

    func testAChangedListWaitsForTheUser() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        _ = try await house.connect(); product.look(at: .wireGuard); product.show(.only)
        try product.editor.add("a.example\nb.example"); product.turn(.only); try await house.answer()
        XCTAssertNil(product.notice)
        try product.editor.add("c.example")
        XCTAssertEqual(product.rules.map(\.target), ["a.example", "b.example", "c.example"])
        XCTAssertEqual(product.notice?.action, .reconnect); XCTAssertEqual(product.status(product.rules[2]).text, "重新连接后生效")
        XCTAssertEqual(product.summary.vpn, "选中的 2 项") // What is really on.
        try product.editor.remove(product.rules[2]); XCTAssertNil(product.notice) // As it was.
        try product.editor.enable(product.rules[1], false); try await house.saved()
        XCTAssertEqual(house.vpn.deliveries, 1)
        product.reconnect(); house.vpn.become(.idle)
        try await house.answer()
        XCTAssertEqual(house.vpn.deliveries, 2); XCTAssertNil(product.notice); XCTAssertEqual(product.summary.vpn, "选中的 1 项")
        // Nothing left to connect for: the connection stays, and the reason is said.
        try product.editor.enable(product.rules[0], false); try await house.saved(); product.reconnect()
        XCTAssertEqual(product.tunnel.phase, .connected); XCTAssertEqual(product.notice?.text, "清单里的项目都关着。先打开至少一个。")
    }

    func testAnotherFileAndOneThatOnlyReachesSomeAddresses() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        let work = try await house.connect("Work"), office = try await house.connect("Office", "10.20.0.0/16")
        product.look(at: .wireGuard)
        XCTAssertEqual(product.connection, office); XCTAssertNotNil(product.obstacle(.except))
        product.turn(.except); XCTAssertNil(product.current); XCTAssertEqual(product.notice?.text, product.obstacle(.except))
        product.show(.only)
        XCTAssertThrowsError(try product.editor.add("10.99.0.1")) // The file does not give access to it.
        product.use(work); XCTAssertEqual(product.connection, work); XCTAssertNil(product.current)
        try product.editor.add("10.20.1.1"); product.turn(.only); try await house.answer()
        product.use(work); XCTAssertEqual(house.vpn.deliveries, 1) // Already the one.
        product.use(office); house.vpn.become(.idle); try await house.answer()
        XCTAssertEqual(product.connection, office); XCTAssertEqual(house.vpn.deliveries, 2); XCTAssertEqual(product.position, .only)
    }

    func testAnImportedListGoesWhereItBelongs() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        let new: [ExternalSavedRule] = [.init(kind: .domain, target: "a.example"), .init(kind: .domain, target: "b.example", enabled: false), ApplicationFixture.rule]
        try product.bring(new, to: .except)
        XCTAssertEqual(product.lists.rules(.except).map(\.enabled), [true, false, true]); XCTAssertEqual(product.known(new, .except), 3)
        XCTAssertThrowsError(try product.bring(new, to: .except)) { XCTAssertEqual($0 as? RuleInputError, .duplicate) }
        try product.bring(new, to: .only)
        XCTAssertEqual(product.lists.rules(.only).map(\.enabled), [true, false, true])
    }

    /// The first start with this version, after one that used a connection.
    func testTheConnectionOfAnEarlierVersionGoesOn() async throws {
        let house = try House(); defer { house.cleanup() }
        let work = try await house.connect("Work"); _ = try await house.connect("Other")
        for key in ["splitSource", "splitConnection.WireGuard"] { house.base.defaults.removeObject(forKey: key) }
        house.base.defaults.set(work.id.uuidString, forKey: "selectedWireGuardDraftID")
        house.base.defaults.set([work.id.uuidString], forKey: "wireGuardBypassDraftIDs")
        let next = try House(after: house)
        try await next.until { next.product.source == .wireGuard }
        XCTAssertEqual(next.product.connection?.id, work.id); XCTAssertEqual(next.product.way, .except); XCTAssertNil(next.product.current)
        house.base.defaults.set([work.id.uuidString], forKey: "wireGuardApplicationDraftIDs")
        XCTAssertEqual(SplitMemory(defaults: house.base.defaults).earlier, .connection(work.id, .applications))
        next.product.look(at: .app)
        let third = try House(after: next); try await third.saved()
        XCTAssertEqual(third.product.source, .app) // Asked only once.
    }

    // MARK: Words

    func testEveryStateHasWords() {
        let some = SplitEffect([ApplicationFixture.rule, .init(target: "9.9.9.9/32")], .except, .app)
        for state in [SplitSwitch.State.off, .asking, .opening, .on, .paused(.sleep), .paused(.vpn), .paused(.network), .paused(.applying), .closing] {
            let summary = SplitSummary.external(state, some)
            XCTAssertFalse(summary.title.isEmpty || summary.detail.isEmpty); XCTAssertEqual(summary.tone == .off, state == .off)
        }
        for phase in [ManagedConnection.Phase.idle, .preparing, .authorizing, .connecting, .connected, .waiting, .stopping] {
            for way in SplitWay.allCases {
                let summary = SplitSummary.managed(phase, way, 3, answered: true, unanswered: false)
                XCTAssertFalse(summary.title.isEmpty || summary.detail.isEmpty); XCTAssertEqual(summary.tone == .on, phase == .connected)
            }
        }
        XCTAssertEqual(SplitSummary.managed(.connected, .only, 1, answered: false, unanswered: true).tone, .attention)
        for source in SplitSource.allCases { for way in SplitWay.allCases { XCTAssertGreaterThan(SplitHelp.answers(source, way).count, 5) } }
        XCTAssertEqual(SplitSource.allCases.map(\.name), ["VPN 应用", "OpenVPN", "WireGuard"])
    }

    func testRowsSayWhatHappensToThem() throws {
        typealias Live = RuleRowStatus.Live
        let app = ApplicationFixture.rule, name = ExternalSavedRule(kind: .domain, target: "example.com")
        var off = name; off.enabled = false
        XCTAssertEqual(RuleRowStatus.external(app, Live()), .init())
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on)).tone, .attention) // The other half runs alone.
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on, running: true, connections: 3)).tone, .quiet)
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on, running: true, connections: 3, answers: 1)).tone, .good)
        XCTAssertTrue(RuleRowStatus.external(app, Live(state: .on, running: true, followsVPN: true)).text.contains("原 VPN"))
        XCTAssertEqual(RuleRowStatus.external(name, Live(state: .on, running: true, addresses: 0)).tone, .attention)
        XCTAssertEqual(RuleRowStatus.external(off, Live(state: .on, running: true)).text, "没有选中，走 VPN")
        XCTAssertEqual(RuleRowStatus.external(.init(target: "10.0.0.0/8"), Live()).tone, .attention) // Fine for the others, too large here.

        func managed(_ rule: ExternalSavedRule, _ way: SplitWay, _ site: ManagedSiteState? = nil, connected: Bool = true) -> RuleRowStatus {
            .managed(rule, way, .openVPN, run: .init(rule.kind == .application ? [app] : [app, name], way, .openVPN), connected: connected, site: site)
        }
        XCTAssertEqual(managed(app, .only), .init(text: "正在走 VPN", tone: .good))
        XCTAssertEqual(managed(name, .only), .init(text: "正在查地址")); XCTAssertEqual(managed(name, .only, .used(2)), .init(text: "正在走 VPN", tone: .good))
        XCTAssertEqual(managed(name, .except, .used(1)), .init(text: "正在直接连接", tone: .good)); XCTAssertEqual(managed(off, .only).text, "重新连接后生效")
        for way in SplitWay.allCases { for state in [ManagedSiteState.unusable, .unanswered] { XCTAssertEqual(managed(name, way, state).tone, .attention) } }
        XCTAssertEqual(managed(name, .only, .unusable, connected: false), .init()) // Of an earlier connection.
        // Below a wildcard nothing is known until a program asks.
        let wild = ExternalSavedRule(kind: .domainSuffix, target: "example.com")
        XCTAssertEqual(RuleRowStatus.external(wild, Live(state: .on, running: true, names: 0)), .init(text: "打开它的网站时生效"))
        XCTAssertEqual(RuleRowStatus.external(wild, Live(state: .on, running: true, names: 3, blocked: true)), .init(text: "正在直接连接，3 个域名", tone: .good))
        XCTAssertEqual(RuleRowStatus.external(wild, Live(state: .on, running: true, names: 0, blocked: true)).tone, .attention)
        XCTAssertEqual(RuleRowStatus.external(wild, Live()), .init())
        for (state, expected) in [(.looking, .init(text: "打开它的网站时生效")), (.used(2), .init(text: "正在走 VPN，2 个域名", tone: .good)),
                                  (.unusable, .init(text: "它的地址不能走 VPN，仍直接连接", tone: .attention))] as [(ManagedSiteState, RuleRowStatus)] {
            XCTAssertEqual(RuleRowStatus.managed(wild, .only, .openVPN, run: .init([wild], .only, .openVPN), connected: true, site: state), expected)
        }
        XCTAssertEqual(RuleRowStatus.managed(name, .only, .openVPN, run: nil, connected: false), .init())
    }
}
#endif
