// SPDX-License-Identifier: MIT
#if os(macOS)
import Combine
import ExternalCore
import ExternalFlowWire
import Foundation

/// The selected applications and regions next to a VPN from a file (ADR-MG-APP-01, ADR-RULE-GEO-01).
/// The extension passes their connections on: out of the VPN that everything else uses, or into the
/// one that only selected things use. The tunnel itself knows nothing of it and goes on when this part cannot work.
///
/// It runs as long as the connection does and follows the list by itself, so a change of the
/// applications or regions needs no new connection.
@MainActor
final class TunnelApplications: ObservableObject {
    enum Phase: Equatable {
        /// Neither an application nor a region is switched on, or there is no connection.
        case off
        case opening, on
        /// Not in effect now. Tried again by itself, or only after the user did something.
        case waiting, failed
        case closing
    }
    @Published private(set) var phase = Phase.off
    /// What the user should know about it.
    @Published private(set) var problem: String?
    /// By rule.
    @Published private(set) var orderedHits: [Int]?
    @Published private(set) var traffic: [UUID: Traffic] = [:]
    struct Traffic: Equatable {
        var connections = 0, answers = 0
        /// The user left it out in the advanced settings.
        var follows = false
    }
    typealias List = @MainActor () async throws -> SavedSplitList?

    private let port: (any ApplicationProxyPort)?
    private let defaults: UserDefaults
    private let resolve: @MainActor (ApplicationSelection) async throws -> ApplicationReview
    private let regions: RegionCatalog?
    private let pace: SplitSwitch.Pace
    /// How often the extension hears from the app, which has to be well inside its 10 seconds.
    private let beat: Duration
    private let signal = SplitSignal()
    /// One connection. A new one may begin while the last one still ends.
    private final class Run {
        var wanted = true
        var work: Task<Void, any Error>?
    }
    private var current: Run?
    private var job: Task<Void, Never>?
    /// What worked and does not come back at once. Nil when it works again, or is not selected any more.
    var onStop: ((_ what: String?) -> Void)?

    init(port: (any ApplicationProxyPort)?, defaults: UserDefaults = .standard, pace: SplitSwitch.Pace = .init(), beat: Duration = .seconds(2),
         regions: RegionCatalog? = .bundled,
         resolve: @escaping @MainActor (ApplicationSelection) async throws -> ApplicationReview = { try await $0.inventory() }) {
        self.port = port; self.defaults = defaults; self.pace = pace; self.beat = beat; self.regions = regions; self.resolve = resolve
    }

    /// The system still has something of it.
    var locked: Bool { phase != .off }

    /// `list` is the list on the disk, and is read again and again. Nil: there is none yet.
    func start(_ tunnel: ApplicationFlowPlan.Tunnel, _ list: @escaping List) {
        guard current == nil, port != nil else { return }
        let run = Run(), before = job
        current = run
        job = Task {
            await before?.value
            await follow(run, tunnel, list)
            clear()
        }
    }
    func stop() {
        guard let run = current else { return }
        current = nil; run.wanted = false
        if phase != .off { phase = .closing }
        run.work?.cancel(); signal.poke()
    }
    /// Nothing of it is left when this returns.
    func finished() async { await job?.value }
    /// The list may have changed.
    func poke() { if current != nil { signal.poke() } }

    private func clear() {
        if problem != nil { problem = nil }
        if orderedHits != nil { orderedHits = nil }
        if !traffic.isEmpty { traffic = [:] }
        if phase != .off { phase = .off }
    }

    private func follow(_ run: Run, _ tunnel: ApplicationFlowPlan.Tunnel, _ list: @escaping List) async {
        var failures = 0
        // What only comes and goes after its end was told is not told again.
        var worked = false, told = false
        while run.wanted {
            // A save that is under way ends soon.
            let saved = try? await list()
            guard run.wanted else { return }
            guard let saved, saved.list.needsOrdering(saved.way) || saved.enabledRules.contains(where: \.kind.isProxied) else {
                clear()
                if worked { worked = false; told = false; onStop?(nil) }
                await signal.wait(beat)
                continue
            }
            phase = .opening
            let began = ContinuousClock.now
            // Its end is not cancelled with it: the system has to get its configuration back.
            let work = Task { try await hold(saved, tunnel, list) }
            run.work = work
            let result = await work.result
            guard run.wanted else { return }
            if phase == .on { worked = true }
            guard case .failure(let reason) = result else { failures = 0; told = false; continue }
            if ContinuousClock.now - began >= pace.proven { failures = 0; told = false }
            let passes = Self.passes(reason)
            // One failure that will pass is not worth a word.
            problem = passes && failures == 0 ? nil : Self.message(reason, tunnel, SplitKind.proxied(saved.enabledRules))
            traffic = [:]
            orderedHits = nil
            phase = passes ? .waiting : .failed
            if worked, !told, problem != nil { told = true; onStop?(SplitKind.proxied(saved.enabledRules)) }
            let until = passes ? ContinuousClock.now + pace.retries[min(failures, pace.retries.count - 1)] : nil
            failures += 1
            while run.wanted, until.map({ ContinuousClock.now < $0 }) ?? true, await !changed(saved, list) {
                await signal.wait(until.map { min(beat, $0 - ContinuousClock.now) } ?? beat)
            }
        }
    }

    /// Until the applications or regions of the list change. Whatever happens, the session has ended afterwards.
    private func hold(_ saved: SavedSplitList, _ tunnel: ApplicationFlowPlan.Tunnel, _ list: @escaping List) async throws {
        guard let port else { throw ApplicationSplitFailure.install }
        let selection = try ApplicationSelection(saved)
        guard selection.regions.allSatisfy({ regions?.has($0.target) == true }) else { throw ApplicationSplitFailure.regions }
        var review = try await resolve(selection)
        try review.settle(from: defaults)
        let plan = try review.plan(beside: tunnel)
        // An app that ended unexpectedly may have left one. The extension ends it by itself, later.
        if let old = try await port.inspect() { try await port.end(old) }
        try Task.checkCancellation()
        let id = UUID()
        let end = { try await Task { try await port.end(id) }.value }
        do {
            if plan.order != nil { try await port.startOrdered(id, beside: true, dual: false) }
            else { try await port.start(id, beside: true) }
            var sequence: UInt64 = 0
            repeat {
                try Task.checkCancellation()
                let request = ApplicationFlowRequest(session: id, sequence: sequence, plan: sequence == 0 ? plan : nil)
                let reply = try await port.exchange(request)
                _ = try reply.verified(for: request, plan: plan)
                guard !reply.stoppedForFailures else { throw ApplicationSplitFailure.repeatedFailures }
                show(reply, review)
                if phase != .on { problem = nil; phase = .on; onStop?(nil) }
                sequence += 1
                await signal.wait(beat)
            } while await !changed(saved, list)
        } catch { try? await end(); throw error }
        try await end()
    }
    /// A list that cannot be read now has not changed.
    private func changed(_ old: SavedSplitList, _ list: List) async -> Bool {
        guard let now = try? await list() else { return false }
        if now.list.needsOrdering(now.way) || old.list.needsOrdering(old.way) { return now.enabledRules != old.enabledRules }
        return now.enabledRules.filter(\.kind.isProxied) != old.enabledRules.filter(\.kind.isProxied)
    }
    private func show(_ reply: ApplicationFlowReply, _ review: ApplicationReview) {
        if orderedHits != reply.orderedHits { orderedHits = reply.orderedHits }
        var slot = 0, now: [UUID: Traffic] = [:]
        for group in review.groups {
            var value = Traffic(follows: group.delivery == .system)
            for _ in group.selected {
                value.connections += reply.sourceHits[slot]; value.answers += reply.respondingFlows[slot]
                slot += 1
            }
            now[group.id] = value
        }
        for rule in review.selection.regions {
            now[rule.id] = .init(connections: reply.sourceHits[slot], answers: reply.respondingFlows[slot])
            slot += 1
        }
        if now != traffic { traffic = now }
    }

    // MARK: Reasons

    /// Can pass without the user, and is tried again.
    static func passes(_ reason: any Error) -> Bool {
        switch reason {
        case ApplicationSplitFailure.repeatedFailures, ApplicationSplitFailure.ownership: true
        case is ApplicationFlowError: true
        default: SplitSwitch.passing(reason)
        }
    }
    /// `what`: applications, regions or both.
    static func message(_ reason: any Error, _ tunnel: ApplicationFlowPlan.Tunnel, _ what: String) -> String {
        let still = tunnel == .around ? L("它们仍走 VPN") : L("它们仍直接连接")
        return switch reason {
        case ApplicationSplitFailure.configurationRefused:
            L("macOS 没有添加代理配置，选中的\(what)没有生效，\(still)。请点「重新连接」，并在系统窗口里点「允许」。")
        case ApplicationSplitFailure.repeatedFailures: L("选中的\(what)直接连接时连续失败，现在先走 VPN，过一会儿自动再试。")
        case _ where passes(reason): L("选中的\(what)还没有生效，\(still)。正在自动重试。")
        default: L("选中的\(what)没有生效，\(still)。") + ApplicationSplit.message(reason)
        }
    }
}

extension ApplicationReview {
    /// The same choice and the same checks as next to another VPN, without a network of its own.
    func plan(beside tunnel: ApplicationFlowPlan.Tunnel) throws -> ApplicationFlowPlan {
        let plan = try plan(interfaceIndex: 1)
        return ApplicationFlowPlan(applications: plan.applications, regions: plan.regions, tunnel: tunnel, order: plan.order)
    }
}
#endif
