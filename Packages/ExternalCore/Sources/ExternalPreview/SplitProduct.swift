// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import Combine
import ExternalCore
import ProviderConfiguration

/// State of the product behind its window, menu bar and settings (ADR-EX-UI-02). It
/// knows no views, and no view decides anything that is not decided here.
@MainActor
final class SplitProduct: ObservableObject {
    /// Something another screen asks the main window to open.
    enum Request: Equatable {
        case applications, targets, question, help, removal
        case connect(URL?, SplitRuleMode?), account(ProfileDraft), connections
    }
    /// What the two lines under the switch can do (ADR-EX-UI-03). All of it needs the switch off.
    enum Change: Equatable {
        /// Nil is the VPN of another application.
        case use(ProfileDraft?), way(SplitRuleMode, ProfileDraft), open(Request)
    }

    let split: ApplicationSplit
    let sites: SiteSplit
    let power: SplitSwitch
    let tunnel: ManagedConnection
    let connections: ConnectionSelection
    /// The lists of an existing VPN.
    let external: ExternalProfilesModel
    let removal: SplitRemoval
    let login: LoginStart
    @Published var request: Request?
    /// Waits for the user, because something is on.
    @Published var question: Change?
    /// Waits until everything is off and cleaned up.
    @Published private var next: Task<Void, Never>?
    /// After a login, until what was on before is on its way again.
    @Published private var resuming: Task<Void, Never>?
    private let pace: SplitSwitch.Pace
    private let signal = SplitSignal()
    private var subscriptions: [AnyCancellable] = []
    private var quitting = false

    init(split: ApplicationSplit, sites: SiteSplit, power: SplitSwitch, tunnel: ManagedConnection,
         connections: ConnectionSelection, external: ExternalProfilesModel, data: SplitData? = nil,
         login: LoginStart = LoginStart(.absent), pace: SplitSwitch.Pace = .init()) {
        self.split = split; self.sites = sites; self.power = power
        self.tunnel = tunnel; self.connections = connections; self.external = external
        self.login = login; self.pace = pace
        removal = SplitRemoval(split: split, sites: sites, power: power, tunnel: tunnel, connections: connections, login: login, data: data)
        for changes in [split.objectWillChange, sites.objectWillChange, power.objectWillChange, tunnel.objectWillChange,
                        connections.objectWillChange, external.objectWillChange, removal.objectWillChange, login.objectWillChange] {
            subscriptions.append(changes.sink { [weak self] _ in self?.objectWillChange.send(); self?.signal.poke() })
        }
    }
    convenience init() {
        let split = ApplicationSplit(), sites = SiteSplit(routes: split.routes), external = ExternalProfilesModel()
        let files = ManagedConnection.files()
        self.init(split: split, sites: sites, power: SplitSwitch(split: split, sites: sites, profiles: external),
                  tunnel: ManagedConnection(split: split, files: files), connections: ConnectionSelection(files: files),
                  external: external, data: .current(), login: LoginStart(.app))
    }

    /// Without the engines a saved connection stays on disk and is not offered.
    var offersConnections: Bool { tunnel.enabled }
    var managed: Bool { offersConnections && connections.managed }
    var connection: ProfileDraft? { managed ? connections.selected?.draft : nil }
    var list: ExternalProfilesModel { managed ? connections.selected?.rules ?? external : external }
    var mode: SplitRuleMode { managed ? connections.selected?.mode ?? .external : .external }
    var editor: RuleListEditor { .init(profiles: list, metadata: connection.flatMap(ManagedConnectionMetadata.init)) }
    var rules: [ExternalSavedRule] { list.editor.draft?.rules ?? [] }
    /// Any of the two ways is on, or on its way there or back.
    var active: Bool { !free || resuming != nil }
    private var free: Bool { power.state == .off && !tunnel.locked }

    private var listReady: Bool { !removal.locked && list.editor.loaded && !list.editor.mustReload && !list.hasUnsavedChanges }
    /// A list of an existing VPN can change while it is used; the switch then takes it over.
    var editable: Bool {
        !list.busy && listReady && !connections.busy && !tunnel.locked && power.state != .recovery && power.state != .closing
    }
    var switchable: Bool { resuming == nil && ready }
    private var ready: Bool { free && !list.busy && listReady && !connections.locked }

    var summary: SplitSummary {
        if removal.locked { return .removal(finished: removal.phase == .finished) }
        if resuming != nil, free { return .resuming(managed: managed) }
        let counts = SplitCounts(list.editor.draft)
        guard managed else { return .external(power.state, counts, ready: listReady && !tunnel.locked) }
        // Whatever the other way left has to be cleaned up first.
        if power.state != .off { return .external(power.state, counts) }
        return .managed(tunnel.phase, mode, counts, answered: tunnel.answered, unanswered: tunnel.unanswered,
                          ready: connections.canReview)
    }
    func press() {
        switch summary.press {
        case .none: return
        case .turnOn: if next != nil { return } else if managed { tunnel.connect(connections) } else { power.turnOn() }
        case .turnOff:
            resuming?.cancel()
            if power.state != .off { power.turnOff() } else { tunnel.stop() }
        }
    }

    // MARK: Another VPN, or another use of it

    /// While something is on, a change turns it off first, once the user has agreed.
    var changeable: Bool { next == nil && (switchable || summary.press == .turnOff) }
    /// True when it was done, or the user is asked about it.
    @discardableResult func change(_ change: Change) -> Bool {
        guard changeable, !isCurrent(change) else { return false }
        if switchable { apply(change) } else { question = change }
        return true
    }
    func turnOffAndChange(_ change: Change) {
        question = nil
        guard changeable else { return }
        if summary.press == .turnOff { press() }
        next = Task {
            defer { next = nil }
            while !switchable {
                // Without a confirmed cleanup, or with a list that could not be saved, nothing
                // changes. The window already says what to do.
                guard !quitting, power.state != .recovery, active || list.busy || connections.busy else { return }
                await signal.wait(.milliseconds(250))
            }
            apply(change)
        }
    }
    private func isCurrent(_ change: Change) -> Bool {
        switch change {
        case .use(let draft): draft?.id == connection?.id
        case .way(let mode, let draft): draft.id == connection?.id && mode == self.mode
        case .open: false
        }
    }
    private func apply(_ change: Change) {
        switch change {
        case .use(let draft): connections.select(draft)
        case .way(let mode, let draft): connections.select(draft, mode: mode)
        case .open(let request): self.request = request
        }
    }

    // MARK: After a login (ADR-EX-UI-04)

    /// Which of the two ways is used, for the next start of the app.
    private var way: String { connection?.id.uuidString ?? "external" }

    /// Goes on with what was on when the last session of the user ended. It does what a press
    /// does, with every check. Only the network may take its time: after a login, neither it
    /// nor the VPN of another application has to be there yet.
    func resume() {
        guard resuming == nil, let before = login.take() else { return }
        resuming = Task {
            defer { resuming = nil }
            while !ready {
                guard !removal.locked, power.state == .off, tunnel.locked || list.busy || connections.busy,
                      await rest(.milliseconds(50)) else { return }
            }
            guard before == way, !Task.isCancelled, !quitting else { return }
            if managed { await connectPatiently() } else { power.turnOn(patient: true) }
        }
    }
    private func connectPatiently() async {
        for pause in pace.retries.map(Optional.some) + [nil] {
            while !tunnel.online { guard await rest(pace.settle) else { return } }
            guard ready else { return }
            tunnel.connect(connections)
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

    /// Something waits for the user, who may not see a window.
    var needsUser: Bool {
        summary.tone == .attention || power.problem != nil || power.state == .asking ||
            managed && (tunnel.failed || tunnel.phase == .authorizing)
    }

    func status(_ rule: ExternalSavedRule) -> RuleRowStatus {
        guard !managed else { return .managed(rule, mode, connected: tunnel.phase == .connected, site: tunnel.sites[rule.target]) }
        var live = RuleRowStatus.Live(state: power.state)
        if rule.kind == .application {
            let rows = split.components[rule.id] ?? []
            live.running = split.phase == .running
            live.followsVPN = split.assignments[rule.id] == .system
            live.connections = rows.reduce(0) { $0 + split.hits($1) }
            live.answers = rows.reduce(0) { $0 + split.responses($1) }
        } else {
            live.running = sites.phase == .running
            live.addresses = ExternalSites.name(rule).map { sites.choice.addresses[$0]?.count ?? 0 }
        }
        return .external(rule, live)
    }

    struct Notice: Equatable {
        enum Action { case permissions, advanced, file, account }
        let text: String
        var warning = true
        var action: Action?
    }
    /// The one thing that needs to be read first.
    var notice: Notice? {
        if let failure = list.failure { return .init(text: failure) }
        if !managed, let problem = power.problem {
            let action: Notice.Action? = switch problem.remedy { case .permissions: .permissions; case .advanced: .advanced; case nil: nil }
            return .init(text: problem.text, action: action)
        }
        if managed, let feedback = tunnel.feedback {
            return .init(text: feedback, warning: tunnel.failed, action: tunnel.needs.map { $0 == .file ? .file : .account })
        }
        if power.state == .recovery, let feedback = sites.phase == .recovery ? sites.feedback : split.feedback { return .init(text: feedback) }
        if managed || offersConnections, let notice = connections.notice { return .init(text: notice, warning: connections.warning) }
        if sites.phase == .running, sites.choice.omitted > 0 {
            return .init(text: "网站的地址太多，有 \(sites.choice.omitted) 个没有加入，访问到它们时仍走 VPN。")
        }
        return nil
    }
    func dismissNotice() {
        list.forgetFailure()
        power.dismiss(); tunnel.dismiss(); connections.dismissNotice()
    }

    /// First use: nothing saved, nothing chosen.
    var isNew: Bool { external.editor.loaded && external.editor.workspace.profiles.isEmpty && !connections.managed && !active }

    /// `go` follows when the app has to clean up first. At the end of the user's session it does
    /// not ask, and does not hold up the logout; what was on can go on after the next login.
    func mayQuit(endsSession: Bool = false, ask: () -> Bool, go: @escaping () -> Void) -> NSApplication.TerminateReply {
        let later = endsSession ? NSApplication.TerminateReply.terminateLater : .terminateCancel
        if quitting { return power.state == .closing ? later : .terminateNow }
        guard list.confirmDiscard() else { return .terminateCancel }
        let on = power.state != .off && power.state != .recovery || tunnel.locked || resuming != nil
        guard !on || endsSession || ask() else { return .terminateCancel }
        quitting = true
        if endsSession { login.remember(power.isOn || tunnel.locked && tunnel.phase != .stopping || resuming != nil ? way : nil) }
        resuming?.cancel()
        guard power.turnOff(then: go) || tunnel.stop(beforeQuitting: go) else { return .terminateNow }
        if endsSession {
            // What is not cleaned up by then is found at the next start.
            Task { try? await Task.sleep(for: pace.leaving); go() }
        }
        return later
    }
}
#endif
