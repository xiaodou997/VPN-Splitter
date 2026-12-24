// SPDX-License-Identifier: MIT
#if os(macOS)
import Combine
import Foundation
import ExternalControl
import ExternalCore
import PolicyCore

struct SiteSelection: Equatable, Sendable {
    let revision: UUID
    let profile: UUID
    let rules: [ExternalSavedRule]

    init(_ workspace: ExternalProfileWorkspace) throws {
        guard let revision = workspace.revision, let profile = try workspace.validated(persisted: true).selected else {
            throw ExternalSites.Problem.none
        }
        self.revision = revision
        self.profile = profile.id
        rules = profile.enabledRules.filter { $0.kind != .application }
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

    private let routes: RouteSession
    private let resolve: SiteLookup.Resolve
    private let changes: (any ExternalChangeCounting)?
    private let clock: () -> TimeInterval
    private let pace: Duration
    private var job: Task<Void, Never>?
    private var activity: NSObjectProtocol?

    /// `clock` counts seconds and goes on during sleep.
    init(routes: RouteSession, changes: (any ExternalChangeCounting)?, pace: Duration = .seconds(1),
         clock: @escaping () -> TimeInterval, resolve: @escaping SiteLookup.Resolve) {
        self.routes = routes
        self.changes = changes
        self.pace = pace
        self.clock = clock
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
    func start(_ workspace: ExternalProfileWorkspace, current: @escaping @MainActor () async throws -> SiteSelection) {
        guard phase == .idle else { return }
        let selection: SiteSelection, sites: ExternalSites
        do {
            selection = try SiteSelection(workspace)
            sites = try ExternalSites(selection.rules)
        } catch { failed = true; reason = error; feedback = Self.message(error); return }
        reason = nil
        self.selection = selection
        choice = .init()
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
        try await apply(answers)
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
                for (name, answer) in latest { try? answers.record(name, answer, at: refreshed) }
                do { try await apply(answers) }
                catch is ExternalSites.Problem {} catch RouteServiceError.sites {} // The previous list stays.
            } else if lookup == nil, !sites.names.isEmpty, clock() - refreshed >= ExternalSiteAnswers.interval {
                lookup = SiteLookup(sites.names, resolve)
            }
        }
    }

    private func apply(_ answers: ExternalSiteAnswers) async throws {
        let observation = try await routes.observation()
        let next = try answers.choose { targets in
            try ExternalPlanner.reviewEach(targets, observation: observation, now: observation.capturedAtUptime)
        }
        try await routes.set(next.routes)
        if choice != next { choice = next }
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
        job = Task {
            defer {
                job = nil
                selection = nil
                choice = .init()
                if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
            }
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
