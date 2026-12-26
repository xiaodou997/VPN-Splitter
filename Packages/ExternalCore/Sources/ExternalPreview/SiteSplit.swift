// SPDX-License-Identifier: MIT
#if os(macOS)
import Combine
import Foundation
import ExternalControl
import ExternalCore
import PolicyCore
import ProviderConfiguration

struct SiteSelection: Equatable, Sendable {
    let revision: UUID
    let rules: [ExternalSavedRule]

    init(_ saved: SavedSplitList) throws {
        revision = saved.revision
        rules = try saved.list.validated().enabledRules.filter { $0.kind != .application }
    }
}

/// One round of blocking system lookups, away from the main actor. Slow names only
/// delay this round; the session goes on with the previous answers.
@MainActor final class SiteLookup {
    typealias Resolve = @Sendable (String) throws -> [IPv4Address]
    private(set) var answers: [String: [IPv4Address]]?

    init(_ names: [String], _ resolve: @escaping Resolve) {
        Task {
            answers = await Task.detached(priority: .utility) { await Self.all(names, resolve) }.value
        }
    }

    /// At most eight threads wait at the same time. A failure is an empty answer.
    private nonisolated static func all(_ names: [String], _ resolve: @escaping Resolve) async -> [String: [IPv4Address]] {
        await withTaskGroup(of: (String, [IPv4Address]).self) { group in
            var rest = names[...], result: [String: [IPv4Address]] = [:]
            func next() {
                guard let name = rest.popFirst() else { return }
                group.addTask {
                    await withCheckedContinuation { done in
                        DispatchQueue.global(qos: .utility).async { done.resume(returning: (name, (try? resolve(name)) ?? [])) }
                    }
                }
            }
            for _ in 0..<8 { next() }
            for await (name, answer) in group { result[name] = answer; next() }
            return result
        }
    }
}

/// Websites and addresses that leave directly while this runs (ADR-EX-RULE-03). It
/// only changes routing: traffic does not pass through this app or the extension.
/// Shares the route service session with ApplicationSplit; either runs without the other.
@MainActor final class SiteSplit: ObservableObject {
    enum Phase { case idle, starting, running, stopping, recovery }

    @Published private(set) var phase: Phase = .idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    /// Why the last run ended by itself; nil when it was asked to.
    private(set) var reason: (any Error)?
    @Published private(set) var feedback: String?
    @Published private(set) var failed = false
    @Published private(set) var selection: SiteSelection?
    /// Addresses currently used for each name, for display only.
    @Published private(set) var choice = ExternalSiteAnswers.Choice()
    /// Wildcards whose last name had no address that can leave directly.
    @Published private(set) var blocked: Set<String> = []

    private let routes: RouteSession
    private let resolve: SiteLookup.Resolve
    private let changes: (any ExternalChangeCounting)?
    private let clock: () -> TimeInterval
    private let pace: Duration
    private var job: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private let names: NameServices
    /// Of the run that is under way, and nothing outside it.
    private var answers: ExternalSiteAnswers?
    /// The last change of the routes, and the one that has not begun yet.
    private var pass: Task<Void, any Error>?, queued: Task<Void, any Error>?

    /// `clock` counts seconds and goes on during sleep.
    init(routes: RouteSession, changes: (any ExternalChangeCounting)?, pace: Duration = .seconds(1),
         clock: @escaping () -> TimeInterval, names: NameServices = .system, resolve: @escaping SiteLookup.Resolve) {
        self.routes = routes
        self.changes = changes
        self.pace = pace
        self.clock = clock
        self.names = names
        self.resolve = resolve
    }

    convenience init(routes: RouteSession) {
        let start = ContinuousClock.now
        self.init(routes: routes, changes: ExternalNetworkChanges(),
                  clock: { Double((ContinuousClock.now - start).components.seconds) }, resolve: ExternalSystemResolver.resolveIPv4)
    }

    var locked: Bool { phase != .idle }
    var canStop: Bool { phase == .starting || phase == .running }
    var status: String {
        switch phase {
        case .idle: "网站与 IP 分流已关闭"
        case .starting: "正在开启网站与 IP 分流"
        case .running: "网站与 IP 分流已开启"
        case .stopping: "正在关闭并核对"
        case .recovery: "上次关闭待核对"
        }
    }

    func dismiss() { if phase == .idle { feedback = nil } }

    /// `current` reads the saved rules again; a session never outlives a change to them.
    func start(_ list: SavedSplitList, current: @escaping @MainActor () async throws -> SiteSelection) {
        guard phase == .idle else { return }
        let selection: SiteSelection, sites: ExternalSites
        do {
            selection = try SiteSelection(list)
            sites = try ExternalSites(selection.rules)
        } catch { failed = true; reason = error; feedback = Self.message(error); return }
        reason = nil
        self.selection = selection
        choice = .init()
        blocked = []
        phase = .starting
        feedback = nil
        failed = false
        changes?.start()
        job = Task {
            var failure: (any Error)?
            do { try await run(selection, sites, current) }
            catch { if !Task.isCancelled { failure = error } }
            // Cleanup is not cancelled with the run, also on quit and sleep.
            finish(failure)
        }
    }

    private func run(_ selection: SiteSelection, _ sites: ExternalSites,
                     _ current: @MainActor () async throws -> SiteSelection) async throws {
        // Lookups come first: they can take seconds, an open session needs messages.
        var answers = ExternalSiteAnswers(sites)
        if !sites.names.isEmpty {
            let lookup = SiteLookup(sites.names, resolve)
            for _ in 0..<200 where lookup.answers == nil { try await Task.sleep(for: .milliseconds(50)) }
            for name in sites.names { try answers.record(name, lookup.answers?[name] ?? [], at: clock()) }
        }
        var refreshed = clock()
        try Task.checkCancellation()
        guard try await current() == selection else { throw ApplicationSplitFailure.changed }
        try await routes.join(.sites)
        try Task.checkCancellation()
        self.answers = answers
        try await apply()
        // Only once everything else works: from here on the system asks this app.
        let listener = try sites.wildcards.isEmpty ? nil : listen(for: sites.wildcards)
        defer { listener?.close() }
        if let listener { try await routes.answer(sites.wildcards, port: listener.port) }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                         reason: "保持网站与 IP 分流期间的网络核查")
        phase = .running

        let baseline = try await routes.original()
        var lookup: SiteLookup?
        var reviews = ExternalReviewSchedule(interval: .seconds(1))
        while true {
            try await Task.sleep(for: pace)
            try routes.require(.sites)
            try await routes.keepAlive()
            guard routes.markerAsExpected else { throw ApplicationSplitFailure.scopeRecovery }
            guard listener?.works ?? true else { throw ApplicationSplitFailure.names }
            let now = ContinuousClock.now, seen = changes?.count
            if reviews.due(at: now, count: seen) {
                guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                guard try await routes.matches(baseline) else { throw ApplicationSplitFailure.network }
                reviews.reviewed(at: now, count: seen)
            }
            if let latest = lookup?.answers {
                lookup = nil
                refreshed = clock()
                // A name that cannot be found now keeps what it had.
                for (name, answer) in latest { try? self.answers?.record(name, answer, at: refreshed) }
                do { try await applied() }
                catch is ExternalSites.Problem {} catch RouteServiceError.sites {} // The previous list stays.
            } else if lookup == nil, !sites.names.isEmpty, clock() - refreshed >= ExternalSiteAnswers.interval {
                lookup = SiteLookup(sites.names, resolve)
            }
        }
    }

    private func apply() async throws {
        guard let answers else { return }
        let observation = try await routes.observation()
        let next = try answers.choose { targets in
            try ExternalPlanner.reviewEach(targets, observation: observation, now: observation.capturedAtUptime)
        }
        try await routes.set(next.routes)
        if choice != next { choice = next }
    }
    /// One change after the other. Whoever asks before one has begun shares it: a page brings
    /// many names at once.
    private func applied() async throws {
        if let queued { return try await queued.value }
        let before = pass
        let task = Task {
            _ = await before?.result
            queued = nil
            try await apply()
        }
        queued = task; pass = task
        try await task.value
    }

    private func listen(for wildcards: [String]) throws -> any NameListening {
        let services = names, port = Port()
        let desk = NameDesk(wildcards, ask: { await services.ask($0, port.server) }, forward: { await services.forward($0, port.server) },
                            arrange: { [weak self] in await self?.arrange($0, $1) ?? $1 })
        let listener = try services.listen { await desk.reply(to: $0) }
        port.set(listener.port)
        return listener
    }
    /// Known a moment after the first question could arrive.
    private final class Port: @unchecked Sendable {
        private let lock = NSLock()
        private var number: UInt16 = 0
        func set(_ value: UInt16) { lock.withLock { number = value } }
        var server: NameServer { lock.withLock { .init("127.0.0.1", port: number) } }
    }
    /// The routes come first and the program second. When nothing of it can leave directly the
    /// program still gets the real answer: the website works, on the original VPN.
    private func arrange(_ name: String, _ found: ManagedSiteAddresses) async -> ManagedSiteAddresses {
        guard let base = Wildcard.base(of: name, in: answers?.sites.wildcards ?? []) else { return found }
        let known = answers?.gave(name) ?? false, given = Set(answers?.give(name, found.ipv4, at: clock()) ?? [])
        // Without an IPv4 address there is nothing this split is about.
        guard !found.ipv4.isEmpty else { return found }
        if !given.isEmpty, !known || !given.isSubset(of: choice.wild) { try? await applied() }
        let ready = given.intersection(choice.wild)
        guard answers != nil else { return found }
        if ready.isEmpty != blocked.contains(base) { if ready.isEmpty { blocked.insert(base) } else { blocked.remove(base) } }
        // With an IPv6 address the program could go around the list.
        return ready.isEmpty ? found : .init(ipv4: ready)
    }

    func stop() {
        guard canStop else { return }
        phase = .stopping
        job?.cancel()
    }

    /// Checks that nothing of a previous session is left and then clears its record.
    func recover() {
        guard phase == .recovery else { return }
        phase = .stopping
        job = Task {
            do {
                try await routes.audit()
                failed = false
                feedback = "已确认没有残留的临时路由。"
                phase = .idle
            } catch {
                feedback = Self.message(error)
                phase = .recovery
            }
        }
    }

    private func finish(_ failure: (any Error)?) {
        reason = failure
        phase = .stopping
        changes?.stop()
        answers = nil
        job = Task {
            defer {
                job = nil
                blocked = []
                selection = nil
                choice = .init()
                if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
            }
            _ = await pass?.result
            do {
                try await routes.leave(.sites)
                failed = failure != nil
                feedback = failure.map { Self.message($0) } ?? "网站与 IP 分流已关闭，这些地址沿用原 VPN。"
                phase = .idle
            } catch {
                failed = true
                feedback = "无法确认已清理。请保留记录并重新检查。\(Self.message(error))"
                phase = .recovery
            }
        }
    }

    static func message(_ error: any Error) -> String {
        if let problem = error as? ExternalSites.Problem { return problem.message }
        if let reason = error as? ExternalError { return reason.message }
        return ApplicationSplit.message(error)
    }
}
#endif
