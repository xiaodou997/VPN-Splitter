// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import Combine
import ExternalCore
import ProviderConfiguration

/// State of the product behind its window, menu bar and settings (ADR-EX-UI-05). It knows no
/// views, and no view decides anything that is not decided here.
///
/// Three questions, each with one answer: which VPN (`source`), which way (`turn`), and what is
/// selected (`lists`, one list for each way). Looking at another VPN changes nothing that is on.
@MainActor
final class SplitProduct: ObservableObject {
    /// Something another screen asks the main window to open.
    enum Request: Equatable {
        case plan, find, allRules, batch, undoRule, importRules, exportRules
        case add(SplitKind), question, simulate, overview, help, removal, connect(URL?), account(ProfileDraft), connections
    }
    struct Use: Equatable { var source: SplitSource, way: SplitWay }

    let split: ApplicationSplit
    let sites: SiteSplit
    /// Next to the VPN of another application.
    let power: SplitSwitch
    /// The VPN from a file.
    let tunnel: ManagedConnection
    let connections: ConnectionLibrary
    let lists: SplitListModel
    let protection: SplitGuard
    let removal: SplitRemoval
    let login: LoginStart
    /// For the time when nobody looks at it.
    let alerts: StopAlerts
    /// The ones this build has an engine for.
    let sources: [SplitSource]
    /// A build without the rights to change anything still shows everything.
    let works: Bool
    /// The countries and regions that this app knows. Nil when a build carries no data.
    let regions: RegionCatalog?
    @Published var request: Request?
    let applicationDefaults: UserDefaults
    let inspectApplications: @MainActor (SplitList) async throws -> ApplicationAudit
    @Published var applicationAudit: ApplicationAudit?
    @Published var auditAttempt = UUID()
    @Published var checkingApplications = false
    @Published var auditFailure: String?
    /// The one on the screen.
    @Published private(set) var source: SplitSource
    /// Why the last press did nothing.
    @Published private var hint: Notice?
    /// Waits until everything else is off, or after a login for the network.
    @Published private var wish: Use?
    private var resuming = false
    private var job: Task<Void, Never>?
    private let memory: SplitMemory
    private let pace: SplitSwitch.Pace
    private let signal = SplitSignal()
    private var subscriptions: [AnyCancellable] = []
    private var quitting = false

    init(split: ApplicationSplit, sites: SiteSplit, power: SplitSwitch, tunnel: ManagedConnection,
         connections: ConnectionLibrary, lists: SplitListModel, data: SplitData? = nil,
         login: LoginStart = LoginStart(.absent), alerts: StopAlerts = StopAlerts(.absent), sources: [SplitSource] = SplitSource.allCases, works: Bool = true, regions: RegionCatalog? = .bundled,
         defaults: UserDefaults = .standard, pace: SplitSwitch.Pace = .init(),
         inspectApplications: @escaping @MainActor (SplitList) async throws -> ApplicationAudit = { try await ApplicationAudit.scan($0) }) {
        applicationDefaults = defaults
        self.inspectApplications = inspectApplications
        self.split = split; self.sites = sites; self.power = power
        self.tunnel = tunnel; self.connections = connections; self.lists = lists
        self.login = login; self.alerts = alerts; self.sources = sources; self.works = works; self.regions = regions; self.pace = pace
        memory = SplitMemory(defaults: defaults)
        source = memory.source.flatMap { sources.contains($0) ? $0 : nil } ?? .app
        let guardModel = SplitGuard(defaults: defaults)
        protection = guardModel
        removal = SplitRemoval(split: split, sites: sites, power: power, tunnel: tunnel, connections: connections, login: login, alerts: alerts, data: data, protection: guardModel)
        for changes in [protection.objectWillChange, split.objectWillChange, sites.objectWillChange, power.objectWillChange, tunnel.objectWillChange, tunnel.programs.objectWillChange,
                        connections.objectWillChange, lists.objectWillChange, removal.objectWillChange, login.objectWillChange, alerts.objectWillChange] {
            subscriptions.append(changes.sink { [weak self] _ in self?.objectWillChange.send(); self?.signal.poke() })
        }
        let saved = lists.onSaved
        lists.onSaved = { [weak tunnel, weak split, weak lists, weak guardModel] in
            guardModel?.refresh()
            if let doc = lists?.lists { split?.pruneDNS(doc) }
            saved?()
            tunnel?.programs.poke()
        }
        protection.attach(self)
        followStops()
        adoptEarlierChoice()
    }
    convenience init() {
        let split = ApplicationSplit(), sites = SiteSplit(routes: split.routes), files = ManagedConnection.files()
        let connections = ConnectionLibrary(drafts: ConnectionDrafts(directory: SplitData.drafts()), files: files)
        let store = SplitData.lists().map { directory in
            if SplitGuard.visible { return SplitListStore(prototypeDirectory: directory, candidateCopy: SplitGuard.native) }
            return SplitListStore(directory: directory, earlier: EarlierLists(external: directory, connections: connections.drafts.directory,
                                                                       current: SplitMemory(defaults: .standard).earlier))
        }
        let lists = SplitListModel(store: store), works = ApplicationSplit.available
        final class Click { weak var product: SplitProduct? }
        let click = Click()
        self.init(split: split, sites: sites, power: SplitSwitch(split: split, sites: sites, lists: lists),
                  tunnel: ManagedConnection(split: split, files: files), connections: connections, lists: lists, data: .current(),
                  login: LoginStart(.app), alerts: StopAlerts(works ? .app { click.product?.openStop() } : .absent), sources: SplitSource.allCases.filter {
                      !works || $0 == .app || ManagedConnection.available && ($0 == .wireGuard || ManagedConnection.takesOpenVPN)
                  }, works: works)
        click.product = self
    }

    /// The first start after a version before 3.0 goes on with the connection used there.
    private func adoptEarlierChoice() {
        guard memory.source == nil, case .connection(let id, let use) = memory.earlier else { return }
        Task {
            while connections.busy { try? await Task.sleep(for: .milliseconds(20)) }
            guard memory.source == nil, let draft = connections.saved.first(where: { $0.id == id }),
                  let kind = ManagedConnectionMetadata(draft)?.kind, sources.contains(.init(kind)) else { return }
            connections.choose(draft)
            memory.remember(use == .bypass ? .except : .only, .init(kind))
            look(at: .init(kind))
        }
    }

    // MARK: Which VPN

    func look(at source: SplitSource) {
        guard sources.contains(source), !removal.locked else { return }
        hint = nil; memory.source = source; self.source = source
    }
    /// What is on, or on its way there. One at a time.
    var current: Use? {
        if let wish { return wish }
        if ![.off, .closing, .recovery].contains(power.state) { return .init(source: .app, way: .except) }
        if tunnel.locked, tunnel.phase != .stopping, let run = tunnel.run { return .init(source: run.source, way: run.way) }
        return nil
    }
    /// The one from a file that the screen is about.
    var connection: ProfileDraft? {
        guard let kind = source.kind else { return nil }
        if wish == nil, let run = tunnel.run, tunnel.locked, run.source == source { return run.draft }
        return connections.current(kind)
    }
    /// The screen can only offer to add a file.
    var needsFile: Bool { source != .app && connections.loaded && connection == nil }
    /// Another file for the same VPN. When it is on, it goes on with the new one.
    func use(_ draft: ProfileDraft) {
        guard let kind = ManagedConnectionMetadata(draft)?.kind, !removal.locked else { return }
        let on = current.flatMap { $0.source.kind == kind ? $0 : nil }
        guard draft.id != connection?.id || on == nil else { return }
        connections.choose(draft)
        look(at: .init(kind))
        if let on { turn(.init(on.way), again: true) }
    }

    // MARK: Which way

    /// Of the list on the screen. Usually the one that is on, or was on last.
    var way: SplitWay { source != .app && !takesEverything ? .only : memory.way(source) }
    func show(_ way: SplitWay) {
        objectWillChange.send()
        hint = nil; memory.remember(way, source)
    }
    var position: SplitPosition { current.flatMap { $0.source == source ? .init($0.way) : nil } ?? .off }
    var onPosition: SplitPosition { .init(way) }
    private var takesEverything: Bool {
        source.kind.flatMap(connections.current).flatMap(ManagedConnectionMetadata.init)?.takesEverything ?? true
    }
    /// Nil when a press on it means something else than an explanation.
    func obstacle(_ position: SplitPosition) -> String? {
        if position != .off, source != .app, protection.master, protection.count > 0 {
            return L("试用仅支持 VPN 应用。请先关闭断线保护再切换连接。")
        }
        if source == .app, position == .only {
            return L("VPN 应用只支持「\(SplitWay.except.name)」。要用「\(SplitWay.only.name)」，请换成 OpenVPN 或 WireGuard。")
        }
        if position == .except, !takesEverything { return L("这份配置文件只允许部分地址走 VPN，请选择「\(SplitWay.only.name)」。") }
        return nil
    }
    var switchable: Bool {
        works && !removal.locked && !quitting && power.state != .recovery && lists.lists != nil && (source == .app || connection != nil)
    }

    /// A source tab alone only changes what is shown. Confirm before an explicit
    /// start would interrupt a different managed connection.
    func startFromControl() {
        guard position == .off, switchable else { return }
        if let previous = current, previous.source != source && previous.source != .app {
            let destination = source
            let alert = NSAlert()
            alert.messageText = L("切换到「\(destination.name)」？")
            alert.informativeText = L("会先断开 ") + previous.source.name + L("。")
                + (source == .app ? L("原 VPN 仍需在它的应用中连接。") : L("同一时间只能使用一个 VPN 来源。"))
            alert.addButton(withTitle: L("切换并开启"))
            alert.addButton(withTitle: L("取消"))
            guard alert.runModal() == .alertFirstButtonReturn, current == previous, source == destination else { return }
        }
        turn(onPosition)
    }
    func turn(_ position: SplitPosition, again: Bool = false) {
        hint = nil
        guard switchable, again || position != self.position else { return }
        guard let way = position.way else { return turnOff() }
        if let text = obstacle(position) { hint = .init(text: text, warning: false); return }
        memory.remember(way, source)
        let effect = SplitEffect(lists.rules(way, source: source), way, source)
        if source == .app, !tryIPv6, effect.rules.contains(where: { $0.kind == .ipCIDR6 }) {
            hint = .init(text: RuleInputError.ipv6Disabled.message, action: .advanced)
            return
        }
        // A connection that everything uses needs no list.
        guard !effect.rules.isEmpty || source != .app && way == .except else {
            hint = .init(text: lists.rules(way, source: source).isEmpty ? L("先在下面添加\(way.entry) 的应用、网站、IP 或地区，再打开。") : L("清单里的项目都关着。先打开至少一个。"), warning: false)
            return
        }
        // The other application still holds its tunnel, and ours would end it. While the switch
        // waits for that VPN, it is not there.
        if source != .app, ![.off, .closing, .paused(.vpn)].contains(power.state) {
            hint = .init(text: L("原来的 VPN 应用还连着。请先在它里面断开，再打开这里。现在的分流没有变。"))
            return
        }
        // What cannot work is said before anything else ends for it.
        do {
            if let kind = source.kind, let draft = connections.current(kind), let now = lists.lists { _ = try ManagedRun(draft, way, now) }
            else if effect.targets { _ = try ExternalSites(effect.rules) }
        } catch { hint = .init(text: RuleListEditor.message(error)); return }
        start(.init(source: source, way: way))
    }
    private func start(_ use: Use) {
        job?.cancel()
        resuming = false
        // The list that was switched on last may still be on its way to the disk.
        if free, !lists.busy, !connections.busy { wish = nil; return begin(use) }
        wish = use
        job = Task {
            power.turnOff(); tunnel.stop()
            while !free || lists.busy || connections.busy {
                await signal.wait(.milliseconds(250))
                // Without a confirmed cleanup nothing else starts. The window says what to do.
                guard !Task.isCancelled else { return }
                guard power.state != .recovery, !removal.locked else { wish = nil; return }
            }
            wish = nil
            begin(use)
        }
    }
    /// Again what the last connection was made for, for instance with a changed list or password.
    func reconnect() { turn(.init(tunnel.run.flatMap { $0.source == source ? $0.way : nil } ?? way), again: true) }
    /// The file of a connection that lost its key.
    func supply(_ file: URL) {
        guard let draft = connection else { return }
        tunnel.supply(file, for: draft) { [weak self] in self?.reconnect() }
    }
    private var free: Bool { power.state == .off && !tunnel.locked }
    private func begin(_ use: Use) {
        power.dismiss(); tunnel.dismiss(); alerts.clear()
        guard lists.failure == nil else { return }
        guard let kind = use.source.kind else { return power.turnOn(patient: resuming) }
        guard let draft = connections.current(kind), let now = lists.lists else { return }
        let run: ManagedRun
        do { run = try ManagedRun(draft, use.way, now) } catch { hint = .init(text: ManagedConnection.message(error)); return }
        tunnel.connect(run, list: { [lists] in
            let saved = try await lists.confirmed(use.way, source: use.source)
            // Ordered and address routes must never coexist across a live edit.
            if run.effect.ordered || saved.list.needsOrdering(use.way) { return run.list }
            return saved
        }) { [weak self] in
            guard let self, let now = try? await lists.confirmed(), connections.current(kind)?.id == draft.id,
                  SplitEffect(now.projected(use.source.rawValue)[use.way].rules, use.way, use.source) == run.effect else { throw ManagedRun.Failure.changed }
        }
    }
    func turnOff() {
        job?.cancel(); wish = nil; resuming = false
        power.turnOff(); tunnel.stop(); alerts.clear()
    }

    // MARK: When it ends by itself (ADR-EX-UI-06)

    private func followStops() {
        power.clearResume = { [applicationDefaults] in applicationDefaults.removeObject(forKey: Self.interrupted) }
        power.onRun = { [weak self] in
            guard let self else { return }
            if !tryIPv6, let boot = Self.boot {
                applicationDefaults.set(boot, forKey: Self.interrupted)
            }
            alerts.prepare()
        }
        tunnel.onRun = { [alerts] in alerts.prepare() }
        power.onStop = { [weak self] stop in
            switch stop {
            case .all: self?.tell(.split)
            case .half(let what): self?.tell(.part(what, .app, .except))
            case .recovery: self?.tell(.recovery)
            }
        }
        tunnel.onStop = { [weak self] clean in
            guard let self, let run = tunnel.run else { return }
            tell(.vpn(run.source, clean: clean))
        }
        tunnel.programs.onStop = { [weak self] what in
            guard let self, let what, let run = tunnel.run else { self?.alerts.clear(); return }
            tell(.part(what, run.source, run.way))
        }
    }
    private func tell(_ stop: SplitStop) { alerts.tell(stop, shown: stop.source == source) }
    /// After a click on the notification: the window with the reason on it.
    func openStop() {
        if let stop = alerts.last { look(at: stop.source) }
        alerts.openWindow()
    }

    // MARK: After a login (ADR-EX-UI-04)

    private static let interrupted = "splitRunningAtBootID"
    private static let boot: String? = {
        var bytes = [CChar](repeating: 0, count: 37)
        var size = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0, size == bytes.count else { return nil }
        return UUID(uuidString: String(decoding: bytes.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self))?.uuidString
    }()

    private var name: String? {
        current.map { [$0.source.rawValue, $0.way.rawValue, $0.source.kind.flatMap(connections.current)?.id.uuidString ?? ""].joined(separator: " ") }
    }
    /// Goes on with what was on when the last session of the user ended. It does what a press
    /// does, with every check. Only the network may take its time: after a login, neither it
    /// nor the VPN of another application has to be there yet.
    func resume() {
        guard job == nil, works, !tunnel.locked, power.state == .off || power.state == .recovery,
              !ApplicationSplit.available || ApplicationSplit.isOnlyInstance else { return }
        let interrupted = Self.boot.map { applicationDefaults.string(forKey: Self.interrupted) == $0 } ?? false
        power.clearResume?()
        let restore = login.take() ?? (interrupted ? "app except " : nil)
        if power.state == .recovery || !split.routes.isClean { power.audit() }
        guard let parts = restore?.components(separatedBy: " "), parts.count == 3,
              let source = SplitSource(rawValue: parts[0]), let way = SplitWay(rawValue: parts[1]), sources.contains(source) else { return }
        let use = Use(source: source, way: way)
        look(at: source)
        resuming = true; wish = use
        job = Task {
            defer { if !Task.isCancelled { wish = nil; resuming = false; job = nil } }
            while lists.lists == nil || lists.busy || connections.busy || !free {
                guard lists.failure == nil, !removal.locked, power.state != .recovery, await rest(.milliseconds(50)) else { return }
            }
            guard source == .app || source.kind.flatMap(connections.current)?.id.uuidString == parts[2] else { return }
            if source == .app { begin(use) } else { await connectPatiently(use) }
        }
    }
    private func connectPatiently(_ use: Use) async {
        for pause in pace.retries.map(Optional.some) + [nil] {
            while !tunnel.online { guard await rest(pace.settle) else { return } }
            guard free else { return }
            begin(use)
            while tunnel.locked, !tunnel.running { guard await rest(.milliseconds(50)) else { return } }
            // The reason follows a moment after the end.
            for _ in 0..<40 where !tunnel.locked && tunnel.feedback == nil { guard await rest(.milliseconds(50)) else { return } }
            guard !tunnel.locked, tunnel.passing, let pause else { return }
            tunnel.dismiss()
            guard await rest(pause) else { return }
        }
    }
    /// False when the user, or the end of the app, stopped it.
    private func rest(_ time: Duration) async -> Bool { (try? await Task.sleep(for: time)) != nil }

    // MARK: What is selected

    var canChangeNetworkOptions: Bool { works && free && !removal.locked && !quitting && !power.isOn && current == nil }
    var webRecognition: Bool {
        get { split.webRecognition }
        set {
            guard canChangeNetworkOptions else { return }
            split.setWebRecognition(newValue)
            hint = nil
        }
    }
    var webApplies: Bool {
        source == .app && webRecognition && effect.ordered && (split.dnsCounts != nil || effect.rules.contains {
            ($0.kind == .domain || $0.kind == .domainSuffix) && $0.path(way) == .direct
        })
    }
    var tryIPv6: Bool {
        get { split.routes.ipv6.enabled }
        set {
            guard canChangeNetworkOptions else { return }
            objectWillChange.send()
            split.setIPv6(newValue)
            hint = nil
        }
    }
    var ipv6Active: Bool { split.routes.ipv6.active && split.phase == .running }
    func ipv6Hint(for kind: SplitKind) -> String? {
        guard source == .app, ipv6Active else { return nil }
        if kind == .application { return L("只匹配已核实的应用组件。IPv6 仅处理新的 TCP 和 UDP 连接，路径不明时交给系统。") }
        return L("IPv6 仅处理新的 TCP 和 UDP 连接。路径无法确认时，交给系统处理。")
    }
    var addressPrompt: String {
        source == .app && tryIPv6 ? L("输入 IPv4、IPv6 地址或网段") : L("输入 IP 或网段，例如 192.0.2.0/24")
    }
    var needsProxy: Bool {
        effect.ordered || effect.applications || effect.regions || tryIPv6 && effect.rules.contains(where: IPv6SessionRoutes.participates)
    }
    var rules: [ExternalSavedRule] { lists.rules(way, source: source) }
    /// What of the shown list the VPN can carry out.
    var effect: SplitEffect { .init(rules, way, source) }
    var editable: Bool { lists.lists != nil && !removal.locked }
    var editor: RuleListEditor { .init(lists: lists, way: way, source: source, metadata: connection.flatMap(ManagedConnectionMetadata.init), regions: regions) }
    /// The shown list is the one that is on.
    var shownIsOn: Bool { current == Use(source: source, way: way) }
    /// The way that counts now: the one that is on, or that a press would most likely start.
    var shownWay: SplitWay { current.flatMap { $0.source == source ? $0.way : nil } ?? way }
    /// It is on and does what it says.
    var runs: Bool { current?.source == source && (source == .app ? power.state == .on : tunnel.running) }
    /// How many of these a list has already.
    func known(_ new: [ExternalSavedRule], _ way: SplitWay) -> Int {
        let have = Set(lists.rules(way, source: source).map(\.condition))
        return new.count { have.contains($0.condition) }
    }
    /// From a file.
    func bring(_ new: [ExternalSavedRule], to way: SplitWay) throws {
        try RuleListEditor(lists: lists, way: way, source: source, metadata: editor.metadata, regions: regions).add(new)
    }
    /// The list has changed since this connection was made.
    var needsReconnection: Bool {
        guard source != .app, wish == nil, tunnel.running, let run = tunnel.run, run.source == source else { return false }
        let next = SplitEffect(lists.rules(run.way, source: run.source), run.way, run.source)
        return next.ordered || run.effect.ordered ? next != run.effect : next.key != run.effect.key
    }

    /// Never attach an older provider's indices to edited rows.
    var countsByRule: [UUID: Int] {
        guard shownIsOn, runs, effect.ordered else { return [:] }
        let active = effect.rules
        let values: [Int]?
        if source == .app {
            guard split.phase == .running, split.selection?.order == active else { return [:] }
            values = split.orderedHits
        } else {
            guard tunnel.programs.phase == .on, tunnel.run?.effect.rules == active else { return [:] }
            values = tunnel.programs.orderedHits
        }
        guard let values, values.count == active.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(active.map(\.id), values))
    }

    func status(_ rule: ExternalSavedRule, at position: Int? = nil) -> RuleRowStatus {
        if let issue = appIssues.first(where: { $0.id == rule.id }) {
            return .init(text: issue.detail, tone: .invalid)
        }
        if rule.enabled, current == nil, let owner = rule.sourceApp,
           let audit = applicationAudit, audit.list == appCheckKey.list,
           let family = audit.families[owner.identifier], family.multiple {
            return .init(text: L("已核验 \(family.builds.count) 个版本"))
        }
        if rule.enabled, let earlier = lists.coveringRow(for: rule.id, at: position, way: way, source: source) {
            return .init(text: L("已被第 \(earlier + 1) 条覆盖，可上移"), tone: .attention)
        }
        if rule.kind == .ipCIDR6, rule.enabled {
            if source != .app { return .init(text: RuleInputError.ipv6Mode.message, tone: .attention) }
            if !tryIPv6 { return .init(text: L("请在「设置 → 高级」打开 IPv6 分流"), tone: .attention) }
        }
        if source == .app, current == nil, rules.canReviewDefaultApp(rule) {
            return .init(text: L("与默认走法相同"))
        }
        if lists.currentList(way, source: source)?.needsOrdering(way) == true ||
            (source != .app && tunnel.run?.effect.ordered == true && shownIsOn) {
            if !rule.enabled { return .init(text: L("已停用")) }
            if needsReconnection { return .init(text: L("重新连接后生效"), tone: .attention) }
            guard shownIsOn && runs else { return .init() }
            let ready = source == .app ? split.phase == .running && split.selection?.order == effect.rules : tunnel.programs.phase == .on
            return ready ? .init() : .init(text: L("尚未确认生效"), tone: .attention)
        }
        guard source == .app else {
            let run = shownIsOn && tunnel.running ? tunnel.run?.effect : nil
            if rule.kind.isProxied, let run, run.relays {
                // Out of the VPN they go on also when its server is silent.
                guard tunnel.phase == .connected, way == .except || !tunnel.unanswered || !rule.enabled else { return .init() }
                return .relayed(rule, way, tunnel.programs.phase, tunnel.programs.traffic[rule.id])
            }
            return .managed(rule, way, source, run: run, connected: tunnel.phase == .connected && !tunnel.unanswered, site: tunnel.sites[rule.text])
        }
        var live = RuleRowStatus.Live(state: power.state)
        if !rule.enabled, power.state == .on, ipv6Active, rule.kind == .application {
            return .init(text: L("未选中应用，网站、IP 和地区规则仍适用"))
        }
        if rule.kind.isProxied {
            let rows = split.components[rule.id] ?? []
            live.running = split.phase == .running
            live.followsVPN = split.assignments[rule.id] == .system
            live.connections = rows.reduce(0) { $0 + split.hits($1) }
            live.answers = rows.reduce(0) { $0 + split.responses($1) }
        } else {
            live.running = sites.phase == .running
            live.addresses = ExternalSites.name(rule).map { sites.choice.addresses[$0]?.count ?? 0 }
            if rule.kind == .domainSuffix { live.names = sites.choice.wildNames[rule.target] ?? 0; live.blocked = sites.blocked.contains(rule.target) }
        }
        if rule.enabled, power.state == .on, split.routes.ipv6.active, IPv6SessionRoutes.participates(rule) {
            let v6 = split.routes.ipv6
            if !ipv6Active || !v6.ready { return .init(text: L("IPv6 规则等待扩展确认")) }
            if rule.kind == .application {
                live.ipv6Matches = (split.components[rule.id] ?? []).reduce(0) { $0 + split.hits6($1) }
                return .external(rule, live)
            }
            if rule.kind == .ipCIDR6 { return .init(text: L("IPv6 规则已下发，实际出口待验证")) }
            if rule.kind == .region { return .init(text: L("IPv4 和 IPv6 地区规则已下发，实际出口待验证")) }
            if rule.kind == .domainSuffix {
                if live.blocked { return .init(text: L("最近一次查询未能确认直连地址"), tone: .attention) }
                return .init(text: L("按查询更新 IPv4 和 IPv6 地址，实际出口待验证"))
            }
            let four = live.addresses ?? 0, six = v6.count(rule.target)
            if four + six == 0 { return .init(text: L("没有可用地址"), tone: .attention) }
            return .init(text: L("已下发 IPv4 地址 \(four) 个，IPv6 地址 \(six) 个"))
        }
        return .external(rule, live)
    }

    // MARK: What the screens say

    var summary: SplitSummary {
        if removal.locked { return .removal(finished: removal.phase == .finished) }
        if power.state == .recovery { return .recovery }
        let other = current.flatMap { $0.source == source ? nil : $0.source }
        if let wish, other == nil { return resuming ? .resuming(managed: wish.source != .app) : .changing(wish.way) }
        if needsFile { return .file(source, other: other) }
        if let other { return .other(other, source) }
        let count = SplitEffect(lists.rules(current?.way ?? way, source: source), current?.way ?? way, source).rules.count
        if shownIsOn, effect.ordered, (source == .app ? power.state == .on : tunnel.phase == .connected) {
            let ready = source == .app ? split.phase == .running && split.selection?.order == effect.rules :
                tunnel.programs.phase == .on && !needsReconnection && (way == .except || !tunnel.unanswered)
            return .ordered(count, direct: effect.rules.count { $0.path(way) == .direct },
                            ready: ready, external: source == .app, dual: ipv6Active)
        }
        guard source != .app else { return .external(power.state, effect, dual: ipv6Active) }
        // Applications and regions next to the tunnel follow the list, everything else what it was made for.
        let run = tunnel.run.map { run in
            run.effect.relays ? run.effect.key.count + lists.rules(run.way, source: run.source).count { $0.enabled && $0.kind.isProxied } : run.effect.rules.count
        }
        return .managed(tunnel.phase, tunnel.run?.way ?? way, run ?? count,
                        answered: tunnel.answered, unanswered: tunnel.unanswered)
    }

    struct Notice: Equatable {
        enum Action { case permissions, advanced, file, account, reconnect, lists, connections }
        let text: String
        var warning = true
        var action: Action?
        /// The others describe something that is still so.
        var closes = true
    }
    /// The one thing that needs to be read first.
    var notice: Notice? {
        if let failure = lists.failure { return .init(text: failure, action: .lists, closes: lists.lists != nil) }
        if let hint { return hint }
        if power.state == .recovery {
            return (sites.phase == .recovery ? sites.feedback : split.feedback).map { .init(text: $0, closes: false) }
        }
        if source == .app, let problem = power.problem {
            let action: Notice.Action? = switch problem.remedy { case .permissions: .permissions; case .advanced: .advanced; case nil: nil }
            return .init(text: problem.text, action: action)
        }
        if source != .app {
            // Of the last try, whichever of the two it was.
            if tunnel.run.map({ $0.source == source }) ?? true, let feedback = tunnel.feedback {
                return .init(text: feedback, warning: tunnel.failed, action: tunnel.needs.map { $0 == .file ? .file : .account })
            }
            if let failure = connections.failure { return .init(text: failure, action: .connections, closes: false) }
            if needsReconnection {
                return .init(text: L("清单有改动，重新连接后生效。"), warning: false, action: .reconnect, closes: false)
            }
            if shownIsOn, tunnel.running, let problem = tunnel.programs.problem {
                return .init(text: problem, action: tunnel.programs.phase == .failed ? .reconnect : nil, closes: false)
            }
        }
        if source == .app, ipv6Active, split.ipv6Unavailable {
            return .init(text: L("本次有 IPv6 目标未能确认直连路径，仍按系统原来的方式连接。"), closes: false)
        }
        if source == .app, sites.phase == .running, sites.choice.omitted > 0 {
            return .init(text: L("网站的地址太多，有 \(sites.choice.omitted) 个没有加入，访问到它们时仍走 VPN。"), closes: false)
        }
        return works ? nil : .init(text: L("这是开发预览，没有系统权限。可以看界面、改清单，不能打开。"), warning: false, closes: false)
    }
    func dismissNotice() {
        hint = nil
        lists.dismiss(); power.dismiss(); tunnel.dismiss()
    }
    /// Something waits for the user, who may not see a window.
    var needsUser: Bool {
        summary.tone == .attention || power.problem != nil || power.state == .asking || tunnel.failed || tunnel.phase == .authorizing
    }

    /// `go` follows when the app has to clean up first. At the end of the user's session it does
    /// not ask, and does not hold up the logout; what was on can go on after the next login.
    func mayQuit(endsSession: Bool = false, ask: () -> Bool, go: @escaping () -> Void) -> NSApplication.TerminateReply {
        let later = endsSession ? NSApplication.TerminateReply.terminateLater : .terminateCancel
        if quitting { return power.state == .closing ? later : .terminateNow }
        let on = current != nil || power.state == .closing || tunnel.locked
        guard !on || endsSession || ask() else { return .terminateCancel }
        if lists.busy, lists.lists != nil, !endsSession {
            // The last change is on its way to the disk.
            Task {
                while lists.busy { try? await Task.sleep(for: .milliseconds(20)) }
                if !leave(go: go) { go() }
            }
            return later
        }
        // Dual-stack login restoration still requires separate validation.
        if endsSession { login.remember(current?.source == .app && tryIPv6 ? nil : name) }
        guard leave(go: go) else { return .terminateNow }
        if endsSession {
            // What is not cleaned up by then is found at the next start.
            Task { try? await Task.sleep(for: pace.leaving); go() }
        }
        return later
    }
    /// True when it takes a moment, and `go` follows.
    private func leave(go: @escaping () -> Void) -> Bool {
        quitting = true
        job?.cancel()
        return power.turnOff(then: go) || tunnel.stop(beforeQuitting: go)
    }
}
#endif
