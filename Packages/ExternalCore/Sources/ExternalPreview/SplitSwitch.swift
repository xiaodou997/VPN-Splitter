// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import Combine
import ExternalControl
import ExternalCore

/// Something happened. One task waits for it; a call without a waiter is remembered.
@MainActor
final class SplitSignal {
    private var waiter: CheckedContinuation<Void, Never>?
    private var pending = false

    func poke() {
        guard let waiter else { pending = true; return }
        self.waiter = nil
        waiter.resume()
    }
    /// Can return early. Callers look at the state again, never at the reason.
    func wait(_ limit: Duration? = nil) async {
        guard !pending else { pending = false; return }
        let timer = limit.map { limit in
            Task {
                do { try await Task.sleep(for: limit) } catch { return }
                poke()
            }
        }
        await withCheckedContinuation { waiter = $0 }
        timer?.cancel()
    }
}

/// Both parts of a session next to an existing VPN: selected applications and regions, and websites
/// with addresses.
@MainActor
struct SplitParts {
    let apps: ApplicationSplit
    let sites: SiteSplit

    var locked: Bool { apps.locked || sites.locked }
    var canStop: Bool { apps.canStop || sites.canStop }
    var stopping: Bool { apps.phase == .stopping || sites.phase == .stopping }
    var recovery: Bool { apps.phase == .recovery || sites.phase == .recovery }
    func stop() {
        if apps.canStop { apps.stop() }
        if sites.canStop { sites.stop() }
    }
    func recover() {
        if sites.phase == .recovery {
            sites.recover {
                if apps.phase == .recovery { apps.recover(audit: false) }
            }
        } else if !sites.locked {
            apps.recover()
        }
    }
}

/// Everything that should not use an existing VPN: applications, websites, addresses and regions of
/// the list "不走 VPN" (ADR-EX-UI-02).
///
/// Turning it on is the user's consent for that list. While it stays on, sleep, another
/// network or a reconnected VPN only pause it: each new start repeats every check of the
/// first one, signatures included, and nothing is asked again. It turns itself off, with
/// a reason, when the list cannot run or keeps failing.
@MainActor
final class SplitSwitch: ObservableObject {
    enum State: Equatable { case off, asking, opening, on, paused(Pause), closing, recovery }
    enum Pause: Equatable { case sleep, vpn, network, applying }
    struct Problem: Equatable {
        enum Remedy: Equatable { case permissions, advanced }
        let text: String
        var remedy: Remedy?
    }
    struct Pace {
        /// Between failed starts on a network that looked fine. After the last one it gives up.
        var retries: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]
        /// A run this long proves that the network was fine.
        var proven: Duration = .seconds(30)
        /// A VPN writes its routes one after another.
        var settle: Duration = .milliseconds(1500)
        /// Not every VPN announces itself to the system.
        var look: Duration = .seconds(30)
        var approval: Duration = .seconds(2)
        var approvalLimit: Duration = .seconds(600)
        /// The longest that a cleanup may hold up a logout. macOS would stop the logout later.
        var leaving: Duration = .seconds(10)
    }

    @Published private var stage = State.off
    @Published private(set) var problem: Problem?
    var state: State {
        if stage == .off && parts.stopping { return .closing }
        return parts.recovery && job == nil ? .recovery : stage
    }
    var isOn: Bool { wanted }
    var parts: SplitParts { .init(apps: split, sites: sites) }

    let split: ApplicationSplit
    let sites: SiteSplit
    private let workspace: @MainActor () async throws -> SavedSplitList
    private let watch: (_ changed: (@MainActor () -> Void)?) -> Void
    private let pace: Pace
    private let signal = SplitSignal()
    private var subscriptions: [AnyCancellable] = []
    private var wanted = false
    private var asleep = false
    private var edited = false
    private var moved = false
    /// It worked with this list, so a problem with the network will pass.
    private var ranBefore = false
    /// Other components were chosen for the same applications.
    private var renewed = false
    /// What the system already allowed while it was on.
    private var allowedApps = false, allowedService = false
    private var job: Task<Void, Never>?
    private var whenOff: (() -> Void)?
    var clearResume: (() -> Void)?
    /// It works, or works again after a pause.
    var onRun: (() -> Void)?
    /// Something that worked ended without a press, and does not come back by itself.
    var onStop: ((Stop) -> Void)?
    enum Stop: Equatable { case all, half(String), recovery }
    /// The halves that worked since it was turned on, without those whose end was told.
    private var ran: Set<Half> = []

    /// `workspace` is the list as it is on disk. `watch` reports network changes
    /// until it is called with nil.
    init(split: ApplicationSplit, sites: SiteSplit, pace: Pace = .init(),
         workspace: @escaping @MainActor () async throws -> SavedSplitList,
         watch: @escaping (_ changed: (@MainActor () -> Void)?) -> Void) {
        self.split = split; self.sites = sites; self.pace = pace
        self.workspace = workspace; self.watch = watch
        split.onChange = { [weak self] in self?.partChanged() }
        sites.onChange = { [weak self] in self?.partChanged() }
    }

    convenience init(split: ApplicationSplit, sites: SiteSplit, lists: SplitListModel) {
        let events = ExternalNetworkEvents()
        var observers: Set<AnyCancellable> = []
        self.init(split: split, sites: sites, workspace: { try await lists.confirmed(.except) }, watch: { changed in
            observers.removeAll()
            guard let changed else { events.stop(); return }
            NotificationCenter.default.publisher(for: .splitNetworkChanged).sink { _ in
                Task { @MainActor in changed() }
            }.store(in: &observers)
            events.subscribe()
        })
        lists.onSaved = { [weak self] in self?.listSaved() }
        guard ApplicationSplit.available else { return }
        let system = NSWorkspace.shared.notificationCenter
        subscriptions = [
            system.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in
                Task { @MainActor in self?.sleeps(true) }
            },
            system.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
                Task { @MainActor in self?.sleeps(false) }
            }
        ]
    }

    // MARK: What happens outside

    /// `patient` when the network may still be on its way, as after a login.
    func turnOn(patient: Bool = false) {
        guard !wanted, job == nil, !parts.recovery, !parts.locked else { return }
        problem = nil; wanted = true; edited = false; renewed = false; ranBefore = patient
        allowedApps = false; allowedService = false; ran = []
        stage = .opening
        job = Task {
            await run()
            split.routes.ipv6.clear()
            if wanted, !ran.isEmpty { onStop?(.recovery) } // Nobody turned it off, but it could not go on.
            watch(nil)
            clearResume?()
            wanted = false; job = nil; stage = .off
            let next = whenOff
            whenOff = nil
            next?()
        }
    }

    func turnOff() {
        guard wanted else { return }
        clearResume?()
        wanted = false
        stage = .closing
        if split.phase == .authorizing { split.stop() }
        signal.poke()
    }
    /// True when it takes a moment, and `done` follows.
    func turnOff(then done: @escaping () -> Void) -> Bool {
        turnOff()
        guard job != nil else { return false }
        whenOff = done
        return true
    }

    func sleeps(_ value: Bool) {
        asleep = value
        if value, wanted { parts.stop() }
        if !value { moved = true }
        signal.poke()
    }
    /// The user changed the list in this app, which is their consent to the new one.
    func listSaved() {
        guard wanted else { return }
        edited = true
        signal.poke()
    }
    func componentsSaved() {
        renewed = true
        listSaved()
    }
    func recover() {
        guard parts.recovery else { return }
        // Cleanup may finish before the session loop sees the failure.
        // A manual recovery must never resume the previous policy.
        wanted = false
        signal.poke()
        problem = nil
        parts.recover()
    }
    /// Looks for anything a run left, also when nothing is known to be left.
    func audit() {
        guard !wanted, job == nil else { return }
        problem = nil
        parts.recover()
    }
    func dismiss() { problem = nil }

    private func partChanged() {
        objectWillChange.send()
        signal.poke()
    }

    // MARK: Staying on

    private enum Outcome { case again, retry(any Error), ended(Problem) }

    private func run() async {
        var failures = 0, retriedCleanup = false
        while wanted {
            let stopped = await quiet()
            if !stopped || !split.routes.isClean {
                guard wanted, !retriedCleanup else { return }
                retriedCleanup = true
                stage = .opening
                clearResume?()
                parts.recover()
                guard await quiet(), split.routes.isClean else { return }
            }
            guard wanted else { return }
            guard !asleep else {
                stage = .paused(.sleep)
                await signal.wait()
                continue
            }
            edited = false; renewed = false
            let list: SavedSplitList
            do { list = try await saved() } catch { return end(.init(text: L("清单没有保存成功，请检查后重新开启。"))) }
            do { try split.routes.ipv6.begin(list.enabledRules) }
            catch { return end(.init(text: RuleListEditor.message(error), remedy: .advanced)) }
            let apps = split.routes.ipv6.active || !Self.half(list, apps: true).isEmpty, targets = !Self.half(list, apps: false).isEmpty
            guard apps || targets else {
                ran = [] // The user switched off the last one.
                return end(.init(text: L("清单里没有打开的项目，已关闭。")))
            }
            // Check before either half starts. A broken app rule cannot silently leave
            // only the site exceptions active, including on a live rule change.
            if ApplicationSplit.available, apps, targets, list.enabledRules.contains(where: { $0.sourceApp != nil }) {
                do { try await ApplicationAudit.scan(list.list).requireValid() }
                catch { return end(Self.explain(error)) }
                guard wanted, !asleep, !edited else { continue }
            }
            if let obstacle = await obstacle() {
                guard case .paused = obstacle else { return }
                stage = obstacle
                await rest(pace.look)
                continue
            }
            if let refusal = await permit(list, apps: apps) { return end(refusal) }
            guard wanted, !asleep, !edited else { continue }

            stage = .opening
            watch(nil)
            let began = ContinuousClock.now
            switch await hold(list, apps: apps, targets: targets, patient: ranBefore && failures < pace.retries.count) {
            case .again: failures = 0
            case .ended(let problem): return end(problem)
            case .retry(let reason):
                if parts.recovery { continue }
                if ContinuousClock.now - began >= pace.proven { failures = 0 }
                guard failures < pace.retries.count, ranBefore || failures < 1 else { return end(Self.explain(reason)) }
                guard wanted else { return }
                stage = .paused(.network)
                await rest(pace.retries[failures])
                failures += 1
            }
        }
        _ = await quiet()
    }

    private func end(_ problem: Problem) {
        guard wanted else { return }
        self.problem = problem
        wanted = false
        if !ran.isEmpty { onStop?(.all) }
    }

    /// Both parts have ended and cleaned up. False when one of them could not.
    private func quiet() async -> Bool {
        // A failed half must not leave the other one running during the audit.
        while parts.canStop || parts.stopping {
            if parts.canStop { parts.stop() }
            await signal.wait()
        }
        split.routes.ipv6.clear()
        return !parts.recovery
    }

    /// A save that is under way ends soon.
    private func saved() async throws -> SavedSplitList {
        for _ in 0..<30 {
            if let list = try? await workspace() { return list }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try await workspace()
    }

    /// Until something changes on the network, or `limit` has passed.
    private func rest(_ limit: Duration) async {
        moved = false
        watch { [weak self] in self?.moved = true; self?.signal.poke() }
        let until = ContinuousClock.now + limit
        while wanted, !asleep, !edited, !moved, ContinuousClock.now < until {
            await signal.wait(until - ContinuousClock.now)
        }
        if moved { try? await Task.sleep(for: pace.settle) }
    }

    /// Nil when a VPN and one direct path are there. A first start with an unclear network
    /// says so; later the same network may just be on its way.
    private func obstacle() async -> State? {
        do { _ = try await split.routes.original(); return nil }
        catch ApplicationSplitFailure.vpnMissing { return .paused(.vpn) }
        catch {
            if !ranBefore { end(Self.explain(error)); return .off }
            return .paused(.network)
        }
    }

    /// Nil when the system allows what the list needs. Asks for it only on the first start.
    private func permit(_ list: SavedSplitList, apps: Bool) async -> Problem? {
        func allowed() -> Bool { apps ? split.authorized : split.serviceAllowed }
        while split.checkingExtension { try? await Task.sleep(for: .milliseconds(50)) } // The window asks too.
        await split.refreshExtensionStatus()
        defer { if allowed() { if apps { allowedApps = true }; allowedService = true } }
        if allowed() { return nil }
        guard apps ? !allowedApps : !allowedService else {
            return .init(text: L("系统权限已被关闭，分流已停止。重新允许后再开启。"), remedy: .permissions)
        }
        stage = .asking
        if apps { split.activate(list, consent: true) } else { split.manageService(remove: false) }
        let limit = ContinuousClock.now + pace.approvalLimit
        while wanted {
            if split.phase == .idle, !split.changingService {
                if allowed() { return nil }
                if let reason = split.reason, reason as? RouteServiceError != .permission { return Self.explain(reason) }
                await split.refreshExtensionStatus()
                if allowed() { return nil }
                guard ContinuousClock.now < limit else {
                    return .init(text: L("没有等到系统授权，尚未开启。允许后再点一次即可。"), remedy: .permissions)
                }
            }
            await signal.wait(pace.approval)
        }
        return nil
    }

    /// `patient` after a run that worked: a name that has no answer now had one before.
    private func hold(_ list: SavedSplitList, apps: Bool, targets: Bool, patient: Bool) async -> Outcome {
        while split.checkingExtension || split.changingService { try? await Task.sleep(for: .milliseconds(50)) }
        problem = nil
        var list = list, apps = apps, targets = targets
        func start(apps: Bool, targets: Bool) {
            let dual = split.routes.ipv6.active
            if apps { split.start(list, current: following(try? ApplicationSelection(list, dual: dual), \.entries) { try ApplicationSelection($0, dual: dual) }) }
            if targets { sites.start(list, current: following(try? SiteSelection(list), \.rules) { try SiteSelection($0) }) }
        }
        start(apps: apps, targets: targets)
        while true {
            if parts.recovery { parts.stop(); return .again }
            guard wanted, !asleep else {
                _ = await quiet()
                return .again
            }
            if edited {
                edited = false
                // One half can go on with the new list when nothing in it has changed.
                guard !split.routes.ipv6.enabled, !list.list.needsOrdering(list.way), stage == .on,
                      let next = try? await saved(), !next.list.needsOrdering(next.way),
                      let half = Self.changed(from: list, to: next, renewed: renewed), wanted, !asleep,
                      half == .sites || Self.half(next, apps: true).isEmpty || split.authorized else {
                    stage = .paused(.applying)
                    _ = await quiet()
                    return .again
                }
                renewed = false; list = next
                if half == .none { continue }
                stage = .paused(.applying)
                let isApps = half == .apps
                if isApps { split.stop() } else { sites.stop() }
                while isApps ? split.locked && split.phase != .recovery : sites.locked && sites.phase != .recovery { await signal.wait() }
                if parts.recovery { parts.stop(); return .again }
                problem = nil
                let runs = !Self.half(list, apps: isApps).isEmpty
                if isApps { apps = runs } else { targets = runs }
                guard apps || targets else { return .again }
                if runs { start(apps: isApps, targets: !isApps) }
            }
            for (part, active, reason) in [(true, apps && split.phase == .idle, split.reason),
                                           (false, targets && sites.phase == .idle, sites.reason)] where active {
                // Without a reason it was stopped by something other than this switch.
                let reason = reason ?? ApplicationSplitFailure.network
                if Self.passing(reason), patient || !(reason is ExternalSites.Problem) {
                    _ = await quiet()
                    return edited || asleep ? .again : .retry(reason)
                }
                // A dual-stack site and the proxy make one grant. Stop both on partial failure.
                if split.routes.ipv6.active || reason is ApplicationIssues { _ = await quiet(); return .ended(Self.explain(reason)) }
                if part { apps = false } else { targets = false }
                guard apps || targets else { return .ended(Self.explain(reason)) }
                // The other half does what the user asked for. It goes on.
                let what = part ? SplitKind.proxied(list.enabledRules) : L("网站和 IP "), worked = ran.remove(part ? .apps : .sites) != nil
                problem = .init(text: what + (worked ? L("的分流已停止。") : L("没有开启。")) + Self.explain(reason).text, remedy: Self.explain(reason).remedy)
                if worked { onStop?(.half(what)) }
            }
            if apps, split.phase == .running { ran.insert(.apps) }
            if targets, sites.phase == .running { ran.insert(.sites) }
            let opening = apps && split.phase != .running || targets && sites.phase != .running ||
                (stage != .on && split.routes.ipv6.active && !split.routes.ipv6.ready)
            if !opening, stage != .on { onRun?() }
            stage = opening ? .opening : .on
            if !opening { ranBefore = true }
            await signal.wait()
        }
    }

    private enum Half { case none, apps, sites }
    /// `apps`: the half of the proxy, which has the regions too.
    private static func half(_ list: SavedSplitList, apps: Bool) -> [ExternalSavedRule] {
        if list.list.needsOrdering(list.way) { return apps ? list.enabledRules : [] }
        return list.enabledRules.filter { $0.kind.isProxied == apps }
    }
    /// Nil when both halves have to start again.
    private static func changed(from old: SavedSplitList, to new: SavedSplitList, renewed: Bool) -> Half? {
        let apps = renewed || half(old, apps: true) != half(new, apps: true)
        switch (apps, half(old, apps: false) != half(new, apps: false)) {
        case (false, false): return Half.none
        case (true, false): return .apps
        case (false, true): return .sites
        case (true, true): return nil
        }
    }
    /// The saved list as a half checks it while it runs. Another revision with the same
    /// entries for that half is the list it was started with.
    private func following<Selection, Rules: Equatable>(_ first: Selection?, _ rules: KeyPath<Selection, Rules>,
            _ read: @escaping (SavedSplitList) throws -> Selection) -> @MainActor () async throws -> Selection {
        { [weak self] in
            guard let self else { throw CancellationError() }
            let now = try await read(saved())
            guard let first, first[keyPath: rules] == now[keyPath: rules] else { return now }
            return first
        }
    }

    // MARK: Reasons

    /// Comes from the network or its timing, and can pass without the user.
    static func passing(_ reason: any Error) -> Bool {
        switch reason {
        case let reason as ApplicationSplitFailure:
            switch reason {
            case .network, .originalRoute, .noDirectRoute, .vpnMissing, .ambiguous, .interfaceMissing, .handshake,
                 .changed, .response, .timeout, .names: true
            default: false
            }
        case let reason as RouteServiceError: [.changed, .unavailable, .timedOut].contains(reason)
        case is ExternalError, is ExternalProfileError: true
        case let reason as ExternalSites.Problem: if case .unanswered = reason { true } else { false }
        default: false
        }
    }
    static func explain(_ reason: any Error) -> Problem {
        let remedy: Problem.Remedy? = switch reason {
        case ApplicationSplitFailure.approval, ApplicationSplitFailure.restricted, RouteServiceError.permission,
             RouteServiceError.registration, RouteServiceError.unavailable: .permissions
        case ApplicationSplitFailure.bindings, ApplicationSplitFailure.capacity, ApplicationSplitFailure.orderConflict, ApplicationSplitFailure.web: .advanced
        default: nil
        }
        return .init(text: SiteSplit.message(reason), remedy: remedy)
    }
}
#endif
