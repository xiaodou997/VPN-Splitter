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
    let lists: ExternalProfilesModel
    let product: SplitProduct
    let vpn = ConnectionPort()
    let items: LoginItems
    private let secrets: SavedItems
    /// The Mac has a network.
    var online = true
    /// While true, macOS still has to allow the extension.
    var asks = false

    /// `connects` has the engines, so that connections of our own are offered. `before` is the
    /// app as it was before a new start, with everything it saved.
    init(connects: Bool = false, after before: House? = nil, leaving: Duration = .seconds(10)) throws {
        items = before?.items ?? LoginItems(); secrets = before?.secrets ?? SavedItems()
        // The drafts are only opened below a private folder without links in its path.
        root = before?.root ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        if let before { base.defaults = before.base.defaults } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        lists = ExternalProfilesModel(store: ExternalProfileStore(directory: root))
        let split = base.make(), profiles = lists
        let sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let pace = SplitSwitch.Pace(retries: [.milliseconds(20)], settle: .milliseconds(1), look: .milliseconds(50),
                                    approval: .milliseconds(5), approvalLimit: .milliseconds(200), leaving: leaving)
        let power = SplitSwitch(split: split, sites: sites, pace: pace, workspace: { try await profiles.confirmedWorkspace() }, watch: { _ in })
        profiles.onSaved = { [weak power] in power?.listSaved() }
        struct Closed: Error {}
        let files = connects ? ManagedConfigurationFiles(backend: secrets, own: SavedItems()) : nil, port = vpn
        final class Gate { weak var house: House? }
        let gate = Gate()
        let tunnel = ManagedConnection(enabled: connects, files: files, openPort: { if connects { port } else { throw Closed() } }, otherVPN: { false },
            allowExtension: { asking in
                while gate.house?.asks == true { asking(); try await Task.sleep(for: .milliseconds(5)) }
            }, network: { .init(interface: gate.house?.online == false ? nil : "en0") }, defaults: base.defaults)
        product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel,
            connections: ConnectionSelection(drafts: ConnectionDrafts(directory: root.appendingPathComponent("drafts")), files: files, defaults: base.defaults),
            external: profiles, login: LoginStart(items.system, defaults: base.defaults), pace: pace)
        gate.house = self
    }
    /// A saved connection that may carry everything.
    func connect(_ name: String, _ mode: SplitRuleMode, line: UInt = #line) async throws -> ProfileDraft {
        let file = Data("""
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 198.51.100.9:51820
        AllowedIPs = 0.0.0.0/0
        """.utf8)
        var draft = ProfileDraft(name: name)
        draft.wireGuard = try WireGuardImport.parse(file)
        _ = try await product.connections.add(draft, file: file, mode: mode)
        try await until(line) { product.switchable }
        return draft
    }
    func cleanup() { base.cleanup(); try? FileManager.default.removeItem(at: root) }
    func until(_ line: UInt = #line, _ done: () -> Bool) async throws {
        for _ in 0..<800 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), product.summary.title, line: line)
    }
    func saved(_ line: UInt = #line) async throws { try await until(line) { !lists.busy && lists.editor.loaded } }
}

final class SplitProductTests: XCTestCase {
    /// First use to a running split, an edit while it runs, and leaving.
    @MainActor func testFromAnEmptyListToARunningSplit() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        XCTAssertTrue(product.isNew); XCTAssertEqual(product.summary.press, .none); XCTAssertFalse(product.managed)
        try product.editor.add([ApplicationFixture.app])
        try await house.saved()
        XCTAssertTrue(product.rules[0].enabled); XCTAssertFalse(product.isNew)
        XCTAssertEqual(product.summary, .init(title: "未开启", detail: "开启后，1 个应用不走 VPN。", press: .turnOn))
        product.press(); XCTAssertTrue(product.summary.isOn); XCTAssertFalse(product.switchable)
        try await house.until { product.power.state == .on }
        XCTAssertEqual(product.summary.tone, .on); XCTAssertNil(product.notice); XCTAssertTrue(product.editable)
        XCTAssertEqual(product.status(product.rules[0]).tone, .quiet) // Connected, not yet answered.

        try product.editor.add("9.9.9.9\n9.9.9.9")
        try await house.until { product.sites.phase == .running && product.power.state == .on }
        XCTAssertEqual(product.rules.count, 2)
        XCTAssertEqual(product.summary.detail, "1 个应用、1 个 IP 或网站不走 VPN。")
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

    @MainActor func testAReasonIsShownWithWhatHelpsAndAClosedAppLeavesAtOnce() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.base.port.onActivate = { throw ApplicationSplitFailure.restricted }
        product.press()
        try await house.until { product.power.state == .off }
        XCTAssertEqual(product.notice, .init(text: ApplicationSplitFailure.restricted.message, action: .permissions))
        XCTAssertEqual(product.summary.press, .turnOn)
        product.dismissNotice(); XCTAssertNil(product.notice)
        XCTAssertEqual(product.mayQuit(ask: { XCTFail(); return false }, go: {}), .terminateNow)
    }

    @MainActor func testListActionsKeepTheListWhenTheInputIsWrong() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let editor = house.product.editor
        XCTAssertThrowsError(try editor.add("8.0.0.0/8"))
        XCTAssertThrowsError(try editor.add("not a name"))
        XCTAssertTrue(house.lists.editor.workspace.profiles.isEmpty)
        try editor.add("example.com\n9.9.9.9\nexample.com"); try await house.saved()
        XCTAssertEqual(house.product.rules.map(\.target), ["example.com", "9.9.9.9/32"])
        XCTAssertThrowsError(try editor.add("example.com")) { XCTAssertEqual($0 as? RuleInputError, .duplicate) }
        let site = house.product.rules[0]
        XCTAssertThrowsError(try editor.edit(site, "9.9.9.9"))
        try editor.edit(site, "www.example.com"); try await house.saved()
        XCTAssertEqual(house.product.rules[0].target, "www.example.com"); XCTAssertEqual(house.product.rules[0].id, site.id)
        try editor.enable(house.product.rules[0], false); try await house.saved()
        try editor.enable(house.product.rules[1], false); try await house.saved()
        XCTAssertEqual(house.product.summary.press, .none)
        XCTAssertEqual(house.product.summary.detail, "清单里的项目都关着，请至少打开一个。")
        editor.remove(house.product.rules[0]); try await house.saved()
        XCTAssertEqual(house.product.rules.count, 1)
        // What was saved is what the next start of the app reads.
        let again = ExternalProfilesModel(store: ExternalProfileStore(directory: house.root))
        for _ in 0..<400 where again.busy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(again.editor.draft?.rules, house.product.rules)
    }

    /// ADR-EX-UI-03: another use of the VPN while the split is on.
    @MainActor func testAChangeWhileOnAsksAndHappensAfterTheCleanup() async throws {
        let house = try House(connects: true); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        let work = try await house.connect("Work", .wireGuard)
        XCTAssertTrue(product.managed)
        XCTAssertFalse(product.change(.way(.wireGuard, work))) // What it already does.
        XCTAssertTrue(product.change(.use(nil))); XCTAssertFalse(product.managed); XCTAssertNil(product.question)

        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        product.press()
        try await house.until { product.power.state == .on }
        XCTAssertFalse(product.switchable); XCTAssertTrue(product.changeable)
        XCTAssertFalse(product.change(.use(nil))); XCTAssertNil(product.question)
        let reverse = SplitProduct.Change.way(.wireGuardApplications, work)
        XCTAssertTrue(product.change(reverse)); XCTAssertEqual(product.question, reverse)
        // Asking alone changes nothing, and the user can leave it at that.
        XCTAssertEqual(product.power.state, .on); XCTAssertFalse(product.managed)
        product.question = nil
        XCTAssertEqual(product.power.state, .on); XCTAssertNotNil(house.base.port.owner)

        XCTAssertTrue(product.change(reverse))
        product.turnOffAndChange(reverse)
        XCTAssertNil(product.question); XCTAssertFalse(product.changeable); XCTAssertFalse(product.managed)
        try await house.until { product.managed && product.switchable }
        XCTAssertEqual(product.mode, .wireGuardApplications); XCTAssertEqual(product.connection, work)
        XCTAssertNil(house.base.port.owner); XCTAssertFalse(house.base.network.marker)
        // The user sees the other list first. Nothing starts by itself.
        XCTAssertEqual(product.summary.title, "先添加要走 VPN 的应用"); XCTAssertEqual(house.vpn.deliveries, 0)
        XCTAssertTrue(product.changeable)
        XCTAssertEqual(house.lists.editor.draft?.rules.count, 1) // The list of the other way is as it was.
    }

    /// Without a saved connection the choice leads to adding one, also from a running split.
    @MainActor func testTheOtherDirectionLeadsToAFile() async throws {
        let house = try House(connects: true); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        let add = SplitProduct.Request.connect(nil, .wireGuardApplications)
        XCTAssertTrue(product.change(.open(add))); XCTAssertEqual(product.request, add)
        product.request = nil
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        product.press()
        try await house.until { product.power.state == .on }
        XCTAssertTrue(product.change(.open(add))); XCTAssertNil(product.request)
        product.turnOffAndChange(.open(add))
        try await house.until { product.request == add }
        XCTAssertEqual(product.power.state, .off); XCTAssertTrue(product.switchable)
    }

    @MainActor func testAConnectionMakesRoomInEveryPhase() async throws {
        let house = try House(connects: true); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        let work = try await house.connect("Work", .wireGuardBypass)
        // Still waiting for macOS: the end takes a moment and no state says so.
        house.asks = true
        product.press()
        try await house.until { product.tunnel.phase == .authorizing }
        XCTAssertTrue(product.change(.way(.wireGuard, work)))
        product.turnOffAndChange(.way(.wireGuard, work))
        try await house.until { product.mode == .wireGuard && product.switchable }
        XCTAssertEqual(product.tunnel.phase, .idle); XCTAssertEqual(house.vpn.deliveries, 0)

        house.asks = false
        XCTAssertTrue(product.change(.way(.wireGuardBypass, work)))
        try await house.until { product.switchable }
        product.press()
        try await house.until { house.vpn.deliveries == 1 }
        house.vpn.become(.connected)
        try await house.until { product.tunnel.phase == .connected }
        XCTAssertTrue(product.change(.use(nil)))
        product.turnOffAndChange(.use(nil))
        XCTAssertEqual(product.tunnel.phase, .stopping); XCTAssertFalse(product.change(.open(.connections)))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(product.managed) // Not before the tunnel is really gone.
        house.vpn.become(.idle)
        try await house.until { !product.managed && product.switchable }
        XCTAssertTrue(product.changeable)
    }

    /// What was not undone comes first. The change is dropped and not done later by surprise.
    @MainActor func testAChangeIsDroppedWhenTheCleanupFails() async throws {
        let house = try House(connects: true); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        let work = try await house.connect("Work", .wireGuard)
        product.change(.use(nil))
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        product.press()
        try await house.until { product.power.state == .on }
        house.base.port.failCleanup = true
        product.change(.use(work)); product.turnOffAndChange(.use(work))
        try await house.until { product.power.state == .recovery }
        XCTAssertFalse(product.changeable); XCTAssertFalse(product.change(.use(work)))
        house.base.port.failCleanup = false
        product.power.recover()
        try await house.until { product.power.state == .off && product.switchable }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(product.managed); XCTAssertTrue(product.changeable)
    }

    func testEveryChangeSaysWhatItNeeds() {
        let work = ProfileDraft(name: "Work")
        let changes: [SplitProduct.Change] = [.use(nil), .use(work), .way(.wireGuardApplications, work), .open(.connect(nil, nil)),
                                              .open(.connect(nil, .wireGuard)), .open(.account(work)), .open(.connections)]
        for change in changes {
            XCTAssertEqual(change.title(managed: false), "需要先关闭分流"); XCTAssertEqual(change.title(managed: true), "需要先断开 VPN")
            XCTAssertTrue(change.detail(managed: false).hasPrefix("关闭后")); XCTAssertTrue(change.detail(managed: true).hasPrefix("断开后"))
            let opens = if case .open = change { true } else { false }
            XCTAssertEqual(change.button(managed: false), opens ? "关闭并继续" : "关闭并更换")
        }
        XCTAssertTrue(changes[2].detail(managed: false).contains("只有选中的应用走 VPN"))
        XCTAssertEqual(SplitRuleMode.needsConnection, [.wireGuardApplications, .wireGuard])
    }

    func testEveryStateHasWordsAndOnlySafePresses() {
        let some = SplitCounts(applications: 2, targets: 1, total: 4)
        let states: [SplitSwitch.State] = [.off, .asking, .opening, .on, .paused(.sleep), .paused(.vpn), .paused(.network),
                                           .paused(.applying), .closing, .recovery]
        for state in states {
            let summary = SplitSummary.external(state, some)
            XCTAssertFalse(summary.title.isEmpty || summary.detail.isEmpty)
            let press: SplitSummary.Press = switch state { case .off: .turnOn; case .closing, .recovery: .none; default: .turnOff }
            XCTAssertEqual(summary.press, press); XCTAssertEqual(summary.recovers, state == .recovery)
        }
        XCTAssertEqual(SplitSummary.external(.off, some, ready: false).press, .none)
        for phase in [ManagedConnection.Phase.idle, .preparing, .authorizing, .connecting, .connected, .waiting, .stopping] {
            for mode in SplitRuleMode.connection {
                let summary = SplitSummary.managed(phase, mode, some, answered: true, unanswered: false, ready: true)
                XCTAssertEqual(summary.press, phase == .idle ? .turnOn : phase == .stopping ? .none : .turnOff)
                XCTAssertFalse(summary.title.isEmpty || summary.detail.isEmpty)
            }
        }
        XCTAssertEqual(SplitSummary.managed(.connected, .wireGuard, some, answered: false, unanswered: true, ready: true).tone, .attention)
        XCTAssertEqual(SplitSummary.managed(.idle, .wireGuardApplications, .init(), answered: false, unanswered: false, ready: false).title,
                       "先添加要走 VPN 的应用")
    }

    @MainActor func testRowsSayWhatHappensToThem() throws {
        typealias Live = RuleRowStatus.Live
        let app = ApplicationFixture.rule
        let name = ExternalSavedRule(kind: .domain, target: "example.com"), word = ExternalSavedRule(kind: .domainKeyword, target: "video")
        XCTAssertEqual(RuleRowStatus.external(app, Live()), .init())
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on)).tone, .attention) // The other half runs alone.
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on, running: true, connections: 3)).tone, .quiet)
        XCTAssertEqual(RuleRowStatus.external(app, Live(state: .on, running: true, connections: 3, answers: 1)).tone, .good)
        XCTAssertTrue(RuleRowStatus.external(app, Live(state: .on, running: true, followsVPN: true)).text.contains("原 VPN"))
        XCTAssertEqual(RuleRowStatus.external(name, Live(state: .on, running: true, addresses: 0)).tone, .attention)
        XCTAssertEqual(RuleRowStatus.external(word, Live()).tone, .attention)
        XCTAssertEqual(RuleRowStatus.managed(app, .wireGuard, connected: true).tone, .quiet) // A list of addresses.
        XCTAssertEqual(RuleRowStatus.managed(app, .wireGuardApplications, connected: true), .init(text: "走 VPN", tone: .good))
        func managed(_ mode: SplitRuleMode, _ site: ManagedSiteState?) -> RuleRowStatus { .managed(name, mode, connected: true, site: site) }
        XCTAssertEqual(managed(.wireGuard, nil).tone, .quiet); XCTAssertEqual(managed(.wireGuard, .looking), managed(.wireGuard, nil))
        XCTAssertEqual(managed(.wireGuard, .used(2)), .init(text: "走 VPN", tone: .good))
        XCTAssertEqual(managed(.wireGuardBypass, .used(1)), .init(text: "直接连接", tone: .good))
        for mode in [SplitRuleMode.wireGuard, .wireGuardBypass] {
            for state in [ManagedSiteState.unusable, .unanswered] { XCTAssertEqual(managed(mode, state).tone, .attention) }
        }
        XCTAssertEqual(RuleRowStatus.managed(name, .wireGuard, connected: false, site: .unusable), .init()) // Of an earlier connection.
        XCTAssertFalse(SplitHelp.answers(.external).isEmpty)
        for mode in SplitRuleMode.connection {
            XCTAssertEqual(SplitHelp.answers(mode).contains { $0.0.contains("查不到地址") }, mode != .wireGuardApplications)
        }
    }
}
#endif
