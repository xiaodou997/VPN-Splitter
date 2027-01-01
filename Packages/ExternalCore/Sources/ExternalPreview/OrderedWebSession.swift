// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import ExternalFlowWire
import PolicyCore
import ProviderConfiguration

/// Name checks for an ordered external application session. Has no API
/// to add routes. A forwarded answer is never synthesized or stripped of HTTPS records.
@MainActor final class OrderedWebSession {
    private let selectedDNS: SelectedDNS?
    private var direct: PhysicalDNS.Send?
    private var inFlight: [UUID: Task<Data?, Never>] = [:]
    private(set) var dnsCounts: DNSCounts?
    private let domains: [String]
    private let bases: [String]
    private let services: NameServices
    private let resolve: SiteLookup.Resolve
    private let resolve6: SiteLookup6.Resolve?
    private var listener: (any NameListening)?
    private var joined = false
    private var closed = false
    private var lookup: SiteLookup?
    private var lookup6: SiteLookup6?
    private var nextLookup: UInt64 = 0
    private(set) var snapshot: WebCandidates
    private(set) var queries = 0
    private var acknowledged: UInt64?
    private var lastReceipt: ContinuousClock.Instant?
    var confirmedReference: WebCandidates.Reference? {
        guard acknowledged == snapshot.revision, !snapshot.entries.isEmpty else { return nil }
        return snapshot.reference
    }
    // One cancellable sleep per pending answer, bounded by NameListener's open questions.
    private var waiting: [UUID: (revision: UInt64, timeout: Task<Void, Never>)] = [:]
    var needsReceipt: Bool { waiting.values.contains { $0.revision > (acknowledged ?? 0) } }
    private var firstLookupDeadline: ContinuousClock.Instant?
    private var firstLookupRevision: UInt64?

    /// Give an exact domain a chance to reach the provider before showing
    /// "on", without blocking lease renewal or waiting for a stalled resolver.
    var ready: Bool {
        guard let deadline = firstLookupDeadline, .now < deadline else { return true }
        guard let revision = firstLookupRevision, let acknowledged else { return false }
        return acknowledged >= revision
    }

    init?(_ selection: ApplicationSelection, tunnel: UInt32?, services: NameServices = .system,
          selectedDNS: SelectedDNS? = nil, direct: PhysicalDNS.Send? = nil,
          resolve: @escaping SiteLookup.Resolve = ExternalSystemResolver.resolveIPv4,
          resolve6: @escaping SiteLookup6.Resolve = ExternalSystemResolver.siteIPv6) throws {
        if let selectedDNS {
            guard selectedDNS.list == selection.sourceList, selection.way == .except,
                  selection.order == selectedDNS.list.enabledRules else { throw ApplicationSplitFailure.web }
            dnsCounts = DNSCounts()
        }
        self.selectedDNS = selectedDNS
        self.direct = direct
        let sites = selection.order.filter { $0.path(.except) == .direct }
        domains = Set(sites.filter { $0.kind == .domain }.map(\.target)).sorted()
        bases = Set(sites.filter { $0.kind == .domainSuffix }.map(\.target)).union(selectedDNS?.bases ?? []).sorted()
        guard !domains.isEmpty || !bases.isEmpty else { return nil }
        guard selection.way == .except, let tunnel, tunnel != 0,
              domains.count <= ExternalSites.maximumNames, bases.count <= Wildcard.maximum else {
            throw ApplicationSplitFailure.web
        }
        self.services = services
        self.resolve = resolve
        self.resolve6 = selection.dual ? resolve6 : nil
        snapshot = .init(tunnel: tunnel, revision: 0, entries: [])
    }

    /// This runs only after an extension acknowledged the empty first snapshot.
    func start(_ routes: RouteSession, baseline: ApplicationPath) async throws {
        guard !closed, acknowledged == snapshot.revision else { throw ApplicationSplitFailure.web }
        if !domains.isEmpty { firstLookupDeadline = .now + .seconds(2) }
        refresh()
        guard !bases.isEmpty else { return }
        let opened = try await routes.join(.sites)
        joined = true
        guard opened == baseline else { throw ApplicationSplitFailure.network }
        try Task.checkCancellation()
        if selectedDNS != nil, direct == nil {
            let resolver = PhysicalDNS(baseline)
            direct = { await resolver.send($0, own: $1) }
        }
        let socket = try services.listen { [weak self] query in
            await self?.answer(query) ?? query.failure
        }
        listener = socket
        try await routes.answer(bases, port: socket.port)
    }

    private func resolveQuestion(_ query: NameQuery, own: NameServer) async -> Data? {
        guard let selectedDNS, let direct else { return await services.forward(query, own) }
        if let clean = selectedDNS.question(query, id: UInt16.random(in: .min ... .max)) {
            if inFlight.count < 16, lastReceipt.map({ ContinuousClock.now - $0 < .seconds(2) }) == true {
                let id = UUID()
                let task = Task { await direct(clean, own) }
                inFlight[id] = task
                let bytes = await task.value
                inFlight[id] = nil
                guard !closed, !task.isCancelled, !Task.isCancelled else { return nil }
                if let bytes, let reply = SelectedDNS.accepted(bytes, for: clean, original: query) {
                    dnsCounts?.local += 1
                    return reply
                }
            }
            dnsCounts?.fallback += 1
        } else {
            dnsCounts?.original += 1
        }
        guard !closed, !Task.isCancelled else { return nil }
        return await services.forward(query, own)
    }

    func cancelDirect() {
        direct = nil
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }

    private func answer(_ query: NameQuery) async -> Data {
        guard !closed, let listener, Wildcard.base(of: query.name, in: bases) != nil else { return query.refusal }
        let own = NameServer("127.0.0.1", port: listener.port)
        guard let reply = await resolveQuestion(query, own: own), query.matches(reply) else { return query.failure }
        guard !closed else { return reply }
        let family: ManagedDNSMessage.Family
        switch query.kind {
        case .ipv4: family = .ipv4
        case .ipv6 where resolve6 != nil: family = .ipv6
        default: return reply
        }
        guard case .addresses(let found) = ManagedDNSMessage.reply(reply, to: query.name, family, id: query.id)
        else { return reply }
        queries = min(10_000_000, queries + 1)
        let confirmed = family == .ipv4 ? remember(query.name, Array(found.ipv4))
                                        : rememberIPv6(query.name, Array(found.ipv6))
        if !confirmed { await waitForReceipt(snapshot.revision) }
        return reply
    }

    private func waitForReceipt(_ revision: UInt64) async {
        guard revision > (acknowledged ?? 0), !Task.isCancelled else { return }
        let id = UUID(), deadline = ContinuousClock.now + .milliseconds(600)
        let timeout = Task<Void, Never> { try? await Task.sleep(until: deadline, clock: .continuous) }
        waiting[id] = (revision, timeout)
        defer { waiting[id] = nil }
        await withTaskCancellationHandler {
            await timeout.value
        } onCancel: { timeout.cancel() }
    }

    /// Only called after verification of the response to this exact request.
    func acknowledge(_ sent: WebCandidates) {
        acknowledge(sent.reference)
    }

    func acknowledge(_ sent: WebCandidates.Reference, at received: ContinuousClock.Instant = .now) {
        guard !closed, sent.tunnel == snapshot.tunnel, sent.revision <= snapshot.revision,
              sent.revision >= (acknowledged ?? 0) else { return }
        acknowledged = sent.revision
        lastReceipt = received
        for item in waiting.values where item.revision <= sent.revision { item.timeout.cancel() }
    }

    func tick(_ routes: RouteSession) async throws {
        if joined {
            guard listener?.works == true else { throw ApplicationSplitFailure.web }
            try routes.require(.sites)
            try await routes.keepAlive()
        }
        refresh()
    }

    private func refresh() {
        let now = WebCandidates.now
        if snapshot.entries.contains(where: { $0.until <= now }) {
            replace(snapshot.entries.filter { $0.until > now })
        }
        if let values = lookup?.answers {
            lookup = nil
            for name in domains { remember(name, values[name] ?? [], now: now) }
        }
        if let values = lookup6?.answers {
            lookup6 = nil
            for name in domains { rememberIPv6(name, values[name] ?? [], now: now) }
        }
        if firstLookupRevision == nil, nextLookup != 0, lookup == nil, lookup6 == nil {
            firstLookupRevision = snapshot.revision
        }
        if !domains.isEmpty, now >= nextLookup {
            nextLookup = now + 45
            if lookup == nil { lookup = SiteLookup(domains, resolve) }
            if let resolve6, lookup6 == nil { lookup6 = SiteLookup6(domains, resolve6) }
        }
    }

    @discardableResult
    func remember(_ name: String, _ addresses: [IPv4Address], now: UInt64 = WebCandidates.now) -> Bool {
        let ips = Set(addresses.filter(ExternalPlanner.publicApplicationHost)).sorted().prefix(8)
        return remember(name, entries: ips.map { .v4($0.rawValue) }, now: now) && ips.count == addresses.count
    }

    @discardableResult
    func rememberIPv6(_ name: String, _ addresses: [IPv6Address], now: UInt64 = WebCandidates.now) -> Bool {
        guard resolve6 != nil else { return false }
        let ips = Set(addresses.filter(ExternalIPv6Target.allowed)).sorted().prefix(8)
        return remember(name, entries: ips.map { .v6($0.rawValue) }, now: now) && ips.count == addresses.count
    }

    /// A repeated answer may use bindings the provider already has. This never
    /// acknowledges the refresh, which still goes out as a full new revision.
    private func remember(_ name: String, entries: [WebCandidates.Address], now: UInt64) -> Bool {
        guard !closed, domains.contains(name) || Wildcard.base(of: name, in: bases) != nil,
              let key = OrderedRules.names(name)?.first else { return false }
        var confirmed = !entries.isEmpty && acknowledged == snapshot.revision &&
            lastReceipt.map { ContinuousClock.now - $0 < .seconds(1) } == true
        var matched = 0
        var next = snapshot.entries.filter { old in
            guard old.until > now else { return false }
            guard old.key == key else { return true }
            if entries.contains(old.address) {
                matched += 1
                if old.until - now <= 10 { confirmed = false }
                return false
            }
            switch (old.address, entries.first) {
            case (.v4, .v4), (.v6, .v6): confirmed = false
            default: break
            }
            return true
        }
        next += entries.map { .init($0, key: key, until: now + WebCandidates.lifetime) }
        // Share unused space, but a burst of AAAA answers must not evict
        // the last A answer (or vice versa). Oldest in the larger family first.
        while next.count > WebCandidates.limit {
            let four = next.count { if case .v4 = $0.address { true } else { false } }
            let evictFour = four > WebCandidates.limit / 2
            let index = next.firstIndex { item in
                if case .v4 = item.address { return evictFour }
                return !evictFour
            }
            next.remove(at: index ?? 0)
        }
        replace(next)
        return confirmed && matched == entries.count
    }

    private func replace(_ entries: [WebCandidates.Entry]) {
        guard entries != snapshot.entries else { return }
        snapshot = .init(tunnel: snapshot.tunnel, revision: snapshot.revision + 1, entries: entries)
    }

    func stop(_ routes: RouteSession) async throws {
        closed = true
        cancelDirect()
        for item in waiting.values { item.timeout.cancel() }
        waiting = [:]
        lookup = nil
        lookup6 = nil
        acknowledged = nil
        lastReceipt = nil
        replace([])
        defer { listener?.close(); listener = nil }
        if joined { joined = false; try await routes.leave(.sites) }
    }
}
#endif
