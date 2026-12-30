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
    private var acknowledged: WebCandidates?
    private var firstLookupDeadline: ContinuousClock.Instant?
    private var firstLookupRevision: UInt64?

    /// Give an exact domain a chance to reach the provider before showing
    /// "on", without blocking lease renewal or waiting for a stalled resolver.
    var ready: Bool {
        guard let deadline = firstLookupDeadline, .now < deadline else { return true }
        guard let revision = firstLookupRevision, let acknowledged else { return false }
        return acknowledged.revision >= revision
    }

    init?(_ selection: ApplicationSelection, tunnel: UInt32?, services: NameServices = .system,
          resolve: @escaping SiteLookup.Resolve = ExternalSystemResolver.resolveIPv4,
          resolve6: @escaping SiteLookup6.Resolve = ExternalSystemResolver.siteIPv6) throws {
        let sites = selection.order.filter { $0.path(.except) == .direct }
        domains = Set(sites.filter { $0.kind == .domain }.map(\.target)).sorted()
        bases = Set(sites.filter { $0.kind == .domainSuffix }.map(\.target)).sorted()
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
        guard !closed, acknowledged == snapshot else { throw ApplicationSplitFailure.web }
        if !domains.isEmpty { firstLookupDeadline = .now + .seconds(2) }
        refresh()
        guard !bases.isEmpty else { return }
        let opened = try await routes.join(.sites)
        joined = true
        guard opened == baseline else { throw ApplicationSplitFailure.network }
        try Task.checkCancellation()
        let socket = try services.listen { [weak self] query in
            await self?.answer(query) ?? query.failure
        }
        listener = socket
        try await routes.answer(bases, port: socket.port)
    }

    private func answer(_ query: NameQuery) async -> Data {
        guard !closed, let listener, Wildcard.base(of: query.name, in: bases) != nil else { return query.refusal }
        let own = NameServer("127.0.0.1", port: listener.port)
        guard let reply = await services.forward(query, own), query.matches(reply) else { return query.failure }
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
        if family == .ipv4 { remember(query.name, Array(found.ipv4)) }
        else { rememberIPv6(query.name, Array(found.ipv6)) }
        let revision = snapshot.revision
        // One bounded wait for the existing lease exchange. If it stalls, the
        // original DNS answer is still usable on the old path.
        for _ in 0..<60 {
            if closed || (acknowledged?.revision ?? 0) >= revision || Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return reply
    }

    func acknowledge(_ sent: WebCandidates) { if !closed { acknowledged = sent } }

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
        replace(snapshot.entries.filter { $0.until > now })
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

    func remember(_ name: String, _ addresses: [IPv4Address], now: UInt64 = WebCandidates.now) {
        let ips = Set(addresses.filter(ExternalPlanner.publicApplicationHost)).sorted().prefix(8)
        remember(name, entries: ips.map { .v4($0.rawValue) }, now: now)
    }

    func rememberIPv6(_ name: String, _ addresses: [IPv6Address], now: UInt64 = WebCandidates.now) {
        guard resolve6 != nil else { return }
        let ips = Set(addresses.filter(ExternalIPv6Target.allowed)).sorted().prefix(8)
        remember(name, entries: ips.map { .v6($0.rawValue) }, now: now)
    }

    private func remember(_ name: String, entries: [WebCandidates.Address], now: UInt64) {
        guard !closed, domains.contains(name) || Wildcard.base(of: name, in: bases) != nil,
              let key = OrderedRules.names(name)?.first else { return }
        var next = snapshot.entries.filter { $0.until > now && !($0.key == key && entries.contains($0.address)) }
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
    }

    private func replace(_ entries: [WebCandidates.Entry]) {
        guard entries != snapshot.entries else { return }
        snapshot = .init(tunnel: snapshot.tunnel, revision: snapshot.revision + 1, entries: entries)
    }

    func stop(_ routes: RouteSession) async throws {
        closed = true
        lookup = nil
        lookup6 = nil
        acknowledged = nil
        replace([])
        defer { listener?.close(); listener = nil }
        if joined { joined = false; try await routes.leave(.sites) }
    }
}
#endif
