// SPDX-License-Identifier: MIT
import Foundation
import ExternalCore
import PolicyCore

public enum ExternalLeaseFailure: String, Error, Sendable {
    case invalidState, consentRequired, limit, expired, cancelled, networkChanged
    case observationFailed, routeRejected, routeUncertain, readbackFailed, journalFailed, recoveryRequired
    /// A website or address list that cannot be used now. Nothing was changed.
    case siteRejected
}
public enum ExternalLeaseState: String, Sendable { case idle, applying, active, stopping, closed, recoveryRequired }
public enum ExternalPostObservation: String, Sendable { case notObserved, unchanged, changed }

public struct ExternalLeaseRoute: Hashable, Codable, Sendable {
    public let destination: IPv4CIDR
    public let gateway: IPv4Address
    public let interface: String
    /// Used only by connections bound to the interface; otherwise by everything.
    public let scoped: Bool
    public init(destination: IPv4CIDR, gateway: IPv4Address, interface: String, scoped: Bool = false) {
        self.destination = destination; self.gateway = gateway; self.interface = interface; self.scoped = scoped
    }
    init(_ proposal: ExternalRouteProposal, scoped: Bool = false) {
        self.init(destination: proposal.destination, gateway: proposal.gateway, interface: proposal.interface, scoped: scoped)
    }
    // Written only when set, so a marker of ordinary rows reads the same in both directions.
    private enum CodingKeys: String, CodingKey { case destination, gateway, interface, scoped }
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(destination: try fields.decode(IPv4CIDR.self, forKey: .destination),
                  gateway: try fields.decode(IPv4Address.self, forKey: .gateway),
                  interface: try fields.decode(String.self, forKey: .interface),
                  scoped: try fields.decodeIfPresent(Bool.self, forKey: .scoped) ?? false)
    }
    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(destination, forKey: .destination)
        try fields.encode(gateway, forKey: .gateway)
        try fields.encode(interface, forKey: .interface)
        if scoped { try fields.encode(true, forKey: .scoped) }
    }
    func matches(_ route: ExternalRoute) -> Bool {
        route.destination == destination && route.gateway == gateway.description && route.interface == interface &&
        route.scoped == scoped && (!scoped || route.flags.contains("H")) && route.usable && route.flags.contains("G") && route.flags.contains("S") &&
        route.flags.contains("2") && !route.flags.contains("W") && !route.flags.contains("L") &&
        !route.flags.contains("D") && !route.flags.contains("M")
    }
}

/// A bounded review of observed state; not an IPC capability or administrator identity.
/// The foreground host obtains OS privilege + console confirmation independently.
public struct ExternalLeasePlan: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let preview: ExternalPreview
    public let additions: [ExternalLeaseRoute]
    public let baseline: ExternalObservation
    public let reviewedAt: TimeInterval
    public let lifetime: TimeInterval
    public let controlledLifetime: Bool
    public let scopedTrial: Bool
    public let applicationScope: Bool
    /// Rows may be added and removed until the lease ends, see `hold`.
    public let session: Bool

    /// One session for selected applications and for websites and addresses. It
    /// starts without rows; nothing is written before the first `hold`.
    public static func session(observation: ExternalObservation, uptime: TimeInterval, clock: TimeInterval) throws -> Self {
        guard clock.isFinite, clock >= 0 else { throw ExternalLeaseFailure.limit }
        return .init(preview: try ExternalPlanner.baseline(observation, now: uptime), additions: [], baseline: observation,
                     reviewedAt: clock, lifetime: 120, controlledLifetime: true, scopedTrial: true, applicationScope: true, session: true)
    }

    public static func applicationSession(observation: ExternalObservation, uptime: TimeInterval,
                                          clock: TimeInterval, managed: Bool = false) throws -> Self {
        let single = try interfaceTrial(observation: observation, uptime: uptime, clock: clock, sample: .upper)
        return .init(preview: single.preview, additions: single.additions, baseline: observation, reviewedAt: clock,
                     lifetime: 120, controlledLifetime: managed, scopedTrial: true, applicationScope: true, session: true)
    }

    /// A separate, fixed reviewed target. No generic scoped CIDR/renewal API.
    public static func interfaceTrial(observation: ExternalObservation, uptime: TimeInterval,
                                      clock: TimeInterval, sample: ExternalIPv4PathProbe.Sample = .lower) throws -> Self {
        let reviewed = try prepare(rules: sample.rawValue + "/32", observation: observation, uptime: uptime, clock: clock)
        guard reviewed.preview.topology.pattern == .splitDefault, reviewed.additions.count == 1,
              let route = reviewed.additions.first,
              !observation.routes.contains(where: { row in
                  row.destination.contains(route.destination.networkAddress) &&
                  (row.destination.prefixLength > 1 || (row.scoped && row.interface == route.interface))
              }) else { throw ExternalLeaseFailure.routeRejected }
        let scoped = ExternalLeaseRoute(destination: route.destination, gateway: route.gateway, interface: route.interface, scoped: true)
        return .init(preview: reviewed.preview, additions: [scoped], baseline: observation,
                     reviewedAt: clock, lifetime: 15, controlledLifetime: false, scopedTrial: true, applicationScope: false, session: false)
    }
    public static func prepare(rules: String, observation: ExternalObservation, uptime: TimeInterval,
                               clock: TimeInterval, lifetime: TimeInterval = 60, controlledLifetime: Bool = false) throws -> Self {
        guard clock.isFinite, clock >= 0, lifetime > 0, lifetime <= 60 else { throw ExternalLeaseFailure.limit }
        let preview = try ExternalPlanner.preview(rules, observation: observation, now: uptime)
        // Explicit trial limits, not silent clipping or prefix widening. The preview's
        // broader 64-rule scope is unchanged; foreground execution has a smaller budget.
        guard (1...8).contains(preview.proposals.count),
              preview.proposals.allSatisfy({ (24...32).contains($0.destination.prefixLength) }),
              preview.proposals.reduce(UInt64(0), { $0 + $1.destination.addressCount }) <= 2048 else {
            throw ExternalLeaseFailure.limit
        }
        return Self(preview: preview, additions: preview.proposals.filter { $0.disposition == .wouldAdd }.map { ExternalLeaseRoute($0) },
                    baseline: observation, reviewedAt: clock, lifetime: lifetime, controlledLifetime: controlledLifetime, scopedTrial: false, applicationScope: false, session: false)
    }
    public var description: String { "ExternalLeasePlan(<redacted>; not-authorized)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// Tokens belong to one native socket context, are never persisted or accepted over IPC.
/// A native token is issued only for the exact successful ADD reply (pid/seq/type/key).
public enum ExternalAddResult { case acknowledged(UInt64), rejected, uncertain }
public enum ExternalRemoveResult { case acknowledged, refused, uncertain }

/// Single-owner, synchronous calls. Implementations MUST NOT retry writes or equate
/// an identical existing route with ownership. No generic command/path interface.
public protocol ExternalRouteOperating: AnyObject {
    var applicationScope: Bool { get }
    var scopedTrial: Bool { get }
    func observe() throws -> ExternalObservation
    func drainEvents() -> Bool
    func add(_ route: ExternalLeaseRoute) -> ExternalAddResult
    func owns(_ token: UInt64) -> Bool
    func remove(_ token: UInt64) -> ExternalRemoveResult
    /// A receipt for a row that is in the kernel exactly as our marker names it. Writes nothing.
    func adopt(_ route: ExternalLeaseRoute) -> UInt64?
    /// Fixed words and numbers about the first failure.
    var diagnosticSummary: String { get }
}
public extension ExternalRouteOperating {
    func adopt(_ route: ExternalLeaseRoute) -> UInt64? { nil }
    var diagnosticSummary: String { "" }
    var applicationScope: Bool { false }
    var scopedTrial: Bool { false }
}
public protocol ExternalLeaseJournaling: AnyObject {
    func begin(session: UUID, routes: [ExternalLeaseRoute]) throws
    func record(_ event: String, index: Int) throws
    /// Write-ahead replacement of the route list while a sustained session refreshes
    /// domain-derived routes; the marker always names the currently owned set.
    func amend(routes: [ExternalLeaseRoute]) throws
    func finish() throws
}

/// Rows an ended session left behind (ADR-EX-INT-20).
public enum ExternalLeaseResidue {
    /// `routes` come from the root-only marker, `driver` is new. A row that differs from
    /// the marker in any field is not touched. Returns how many rows it removed; only a
    /// new reading of the whole table can say that nothing is left.
    public static func remove(_ routes: [ExternalLeaseRoute], driver: any ExternalRouteOperating,
                              uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws -> Int {
        let table = try driver.observe()
        try table.checkFresh(now: uptime()) // Asked after the reading, which would else be from the future.
        var removed = 0
        for route in routes.reversed() where table.routes.contains(where: route.matches) {
            // After a gap in the notices the driver gives no more receipts.
            guard driver.drainEvents(), let token = driver.adopt(route) else { continue }
            if case .acknowledged = driver.remove(token) { removed += 1 }
        }
        return removed
    }
}

/// One foreground lease, on one worker. No GUI/actor crosses its mutable state.
/// Kernel response + full-table readback precede active. Cleanup never targets a
/// borrowed/pre-existing route. All terminal paths are terminal; no hidden retries.
public final class ExternalLeaseTransaction {
    public private(set) var state: ExternalLeaseState = .idle
    public private(set) var failure: ExternalLeaseFailure?
    public private(set) var postObservation: ExternalPostObservation = .notObserved
    /// Category/count-only reason for an epoch rejection; never exposes route keys or DNS values.
    public private(set) var snapshotChangeSummary: String?
    /// At most two added/removed route shapes; no addresses, gateway values or interface IDs.
    public private(set) var snapshotRouteChangeShapes: String?
    /// Safe error category from a failed system observation; never includes raw system output.
    public private(set) var observationErrorCode: String?
    /// First cleanup failure: fixed stage/category only, never error descriptions or route values.
    public private(set) var cleanupDiagnostic: String?
    public var ownedCount: Int { owned.count }
    /// The notices broke off, which voids every receipt at once. Nobody touched a row that we know of.
    public var noticesLost: Bool { !driver.drainEvents() }
    public var routeDiagnostic: String { driver.diagnosticSummary }
    public private(set) var refreshTruncated = false
    private struct Owned { var index: Int; let token: UInt64; let route: ExternalLeaseRoute; var row: ExternalRoute?; let refreshable: Bool }
    private let plan: ExternalLeasePlan
    private let driver: any ExternalRouteOperating
    private let journal: any ExternalLeaseJournaling
    private let now: () -> TimeInterval
    private let uptime: () -> TimeInterval
    private let cancelled: () -> Bool
    private var owned: [Owned] = []
    private var deadline: TimeInterval?
    private var uncertainWrite = false
    private var journalStarted = false
    private var journalHealthy = true
    private var lastClock: TimeInterval
    /// Capture time of the last table that matched the epoch and every owned row.
    private var verifiedAt: TimeInterval?
    private let refreshableDestinations: Set<IPv4CIDR>

    // One session (ADR-EX-RULE-03)
    /// Addresses of selected applications, the fixed preflight address included
    /// (ADR-EX-FLOW-17).
    public static let hostLimit = 192
    /// Rows for websites and addresses, 128 of them for names below wildcards
    /// (ADR-RULE-WILD-01). Neither kind can take the other's room.
    public static let siteLimit = 192
    /// 223.5.5.5: the first host of an application session and its last to go.
    public static let anchor: UInt32 = 0xdf050505
    public private(set) var hosts: Set<UInt32> = []
    public private(set) var sites: Set<IPv4CIDR> = []

    public init(plan: ExternalLeasePlan, driver: any ExternalRouteOperating, journal: any ExternalLeaseJournaling,
                now: @escaping () -> TimeInterval, uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                cancelled: @escaping () -> Bool = { false }, refreshableDestinations: Set<IPv4CIDR> = []) {
        self.plan = plan; self.driver = driver; self.journal = journal
        self.now = now; self.uptime = uptime; self.cancelled = cancelled; lastClock = plan.reviewedAt
        self.refreshableDestinations = refreshableDestinations
    }
    public func start(consent: Bool) {
        guard state == .idle else { return }
        guard consent else { failure = .consentRequired; state = .closed; return }
        state = .applying
        do {
            guard driver.scopedTrial == plan.scopedTrial, driver.applicationScope == plan.applicationScope else { throw ExternalLeaseFailure.invalidState }
            try checkLive(review: true)
            guard driver.drainEvents() else { throw ExternalLeaseFailure.observationFailed }
            let before = try driver.observe()
            try checkSnapshot(before)
            if plan.additions.isEmpty {
                verifiedAt = before.capturedAtUptime
                state = plan.session ? .active : .closed
                return
            }
            do { try journal.begin(session: UUID(), routes: plan.additions); journalStarted = true }
            catch { journalHealthy = false; throw ExternalLeaseFailure.journalFailed }
            try checkLive()
            deadline = plan.controlledLifetime ? nil : lastClock + plan.lifetime
            try install(plan.additions, before: before) { self.refreshableDestinations.contains($0.destination) }
            if plan.session { hosts = Set(plan.additions.map { $0.destination.networkAddress.rawValue }) }
            state = .active
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
        }
    }
    /// Host calls repeatedly even without traffic. No automatic lease renewal or
    /// reapplication after VPN reconnect, DHCP, sleep or conflicting route activity.
    public func poll() {
        guard state == .active else { return }
        do {
            try checkLive()
            guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
                throw ExternalLeaseFailure.networkChanged
            }
            let observation = try driver.observe()
            try checkSnapshot(observation)
            verifiedAt = observation.capturedAtUptime
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
        }
    }
    /// Between two polls: time limit, cancellation and every kernel receipt, without
    /// reading the table. A touched key or an event gap ends the lease here already.
    public func watch() {
        guard state == .active else { return }
        do {
            try checkLive()
            guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
                throw ExternalLeaseFailure.networkChanged
            }
        } catch {
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
        }
    }
    /// Shared mutation boundary for initial and refreshed routes: one table before,
    /// one ADD per route with its own kernel receipt, one table after. `before` must be
    /// checked against the epoch by the caller, after draining events. The native driver
    /// still asks the kernel for the target and gateway path right before every ADD.
    /// Any failure leaves all acknowledged receipts to the caller's stop().
    private func install(_ routes: [ExternalLeaseRoute], before: ExternalObservation,
                         refreshable: (ExternalLeaseRoute) -> Bool) throws {
        guard !routes.isEmpty else { return }
        let first = owned.count
        let dynamic = routes.filter { refreshable($0) && (plan.session || $0.destination.prefixLength == 32) }
        guard try reviewed(dynamic, observation: before) == dynamic else { throw ExternalLeaseFailure.networkChanged }
        for (offset, route) in routes.enumerated() {
            try add(route, index: first + offset, refreshable: refreshable(route))
        }
        try checkLive()
        guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
            throw ExternalLeaseFailure.readbackFailed
        }
        let after = try driver.observe()
        try after.checkFresh(now: uptime())
        for position in first..<owned.count {
            let route = owned[position].route
            var rows = after.routes.lazy.filter { $0.destination == route.destination }.makeIterator()
            guard let row = rows.next(), rows.next() == nil, route.matches(row) else {
                throw ExternalLeaseFailure.readbackFailed
            }
            owned[position].row = row
        }
        try checkSnapshot(after)
        for item in owned[first...] { try note("addReadback", item.index) }
        try checkLive()
        verifiedAt = after.capturedAtUptime
    }

    private func add(_ route: ExternalLeaseRoute, index: Int, refreshable: Bool) throws {
        try checkLive()
        // A lost receipt or an event gap from an earlier member stops the batch here.
        guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
            throw ExternalLeaseFailure.networkChanged
        }
        try note("willAdd", index)
        uncertainWrite = true // Until a matching, definitive kernel result exists.
        switch driver.add(route) {
        case .rejected: uncertainWrite = false; throw ExternalLeaseFailure.routeRejected
        case .uncertain: throw ExternalLeaseFailure.routeUncertain
        case .acknowledged(let token):
            guard token != 0, !owned.contains(where: { $0.token == token }) else {
                throw ExternalLeaseFailure.routeUncertain
            }
            owned.append(Owned(index: index, token: token, route: route, row: nil, refreshable: refreshable))
            uncertainWrite = false
            try note("addAcknowledged", index)
        }
    }

    /// Ask the system which source address it now selects. An application host must
    /// still leave through the VPN unless the connection is bound to the interface;
    /// a website or address must leave through the interface without any binding.
    public func confirmPaths(_ select: (IPv4Address, UInt32?) -> UInt32?) throws {
        // The update that just finished ended with a full verified table. Repeat it
        // only when that is no longer the case, not for every confirmation.
        if let verifiedAt, (0..<0.25).contains(uptime() - verifiedAt), driver.drainEvents(),
           owned.allSatisfy({ driver.owns($0.token) }), (try? checkLive()) != nil {} else { poll() }
        guard state == .active, plan.session,
              let link = plan.baseline.interfaces.first(where: { $0.name == plan.preview.topology.physical.interface }),
              let vpn = plan.baseline.interfaces.first(where: { $0.name == plan.preview.topology.tunnelInterface }),
              let index = link.linkIndex, index > 0 else { throw ExternalLeaseFailure.invalidState }
        for item in owned {
            let address = item.route.destination.networkAddress
            guard let normal = select(address, nil).map(IPv4Address.init(rawValue:)) else { throw ExternalLeaseFailure.readbackFailed }
            if item.route.scoped {
                guard let direct = select(address, index).map(IPv4Address.init(rawValue:)),
                      vpn.addresses.contains(normal), link.addresses.contains(direct), normal != direct else {
                    throw ExternalLeaseFailure.readbackFailed
                }
            } else {
                guard link.addresses.contains(normal), !vpn.addresses.contains(normal) else {
                    throw ExternalLeaseFailure.readbackFailed
                }
            }
        }
    }
    #if os(macOS)
    public func confirmPaths() throws {
        try confirmPaths { ExternalIPv4PathProbe.selection($0, boundTo: $1).address }
    }
    #endif

    /// Make the session own exactly the rows for these hosts and sites: an ordinary
    /// row for every site, and an interface-scoped /32 for every host that no site
    /// already covers. Both kinds share one table read before, one after, one marker.
    ///
    /// A site list that is invalid, or that meets a protected range or somebody
    /// else's route, throws `siteRejected` before the first change and leaves the
    /// session as it was. A new host that meets one of these, such as a DNS server the
    /// system uses, gets no row and is returned; the rest goes on (ADR-EX-FLOW-16).
    /// Every other failure ends the session and undoes its rows.
    @discardableResult
    public func hold(hosts wanted: Set<UInt32>, sites next: Set<IPv4CIDR>) throws -> Set<UInt32> {
        guard state == .active, plan.session else { throw failure ?? ExternalLeaseFailure.invalidState }
        guard wanted != hosts || next != sites else { return [] }
        let sitesChanged = next != sites
        // Only a changed set needs a new overlap check. The current set was
        // validated before it was committed to this session.
        let targets = sitesChanged ? next.sorted() : []
        guard targets.count <= Self.siteLimit, targets.allSatisfy({ (24...32).contains($0.prefixLength) }),
              zip(targets, targets.dropFirst()).allSatisfy({ !$0.contains($1.networkAddress) }) else {
            throw ExternalLeaseFailure.siteRejected
        }
        do {
            let topology = plan.preview.topology
            // Bound connections of applications need a table that only a pair of /1
            // routes describes. The first and last host is the fixed preflight one.
            guard wanted.count <= Self.hostLimit else { throw ExternalLeaseFailure.limit }
            guard wanted.isEmpty || (wanted.contains(Self.anchor) && topology.pattern == .splitDefault &&
                                     (!hosts.isEmpty || wanted.count == 1)) else { throw ExternalLeaseFailure.invalidState }
            func route(_ cidr: IPv4CIDR, scoped: Bool) -> ExternalLeaseRoute {
                .init(destination: cidr, gateway: topology.physical.gateway, interface: topology.physical.interface, scoped: scoped)
            }
            // A host covered by a site is still in hosts, but has no scoped row.
            // Reconsider those hosts when site coverage changes. Ordinary browser
            // batches only need to sort and expand the new addresses.
            func covered(_ address: IPv4Address) -> Bool { next.contains { $0.contains(address) } }
            let removals = owned.filter { item in
                let block = item.route.destination
                if !item.route.scoped { return !next.contains(block) }
                return !wanted.contains(block.networkAddress.rawValue) || (sitesChanged && covered(block.networkAddress))
            }
            let newSites = targets.compactMap { sites.contains($0) ? nil : route($0, scoped: false) }
            let candidates = sitesChanged ? wanted : wanted.subtracting(hosts)
            var newHosts = try candidates.sorted().compactMap { raw -> ExternalLeaseRoute? in
                let address = IPv4Address(rawValue: raw)
                guard !covered(address) else { return nil }
                if hosts.contains(raw), !sites.contains(where: { $0.contains(address) }) { return nil }
                return route(try IPv4CIDR(address: address, prefixLength: 32), scoped: true)
            }
            try checkLive()
            guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
                throw ExternalLeaseFailure.networkChanged
            }
            guard !removals.isEmpty || !newSites.isEmpty || !newHosts.isEmpty else { hosts = wanted; sites = next; return [] }
            var snapshot = try driver.observe()
            try checkSnapshot(snapshot)
            // Judge every new row against the table as it will be after the removals.
            let clear = removals.isEmpty ? snapshot : snapshot.removing(Set(removals.compactMap(\.row)))
            guard try reviewed(newSites, observation: clear, else: .siteRejected) == newSites else {
                throw ExternalLeaseFailure.siteRejected
            }
            // The extension asks for public addresses only.
            guard newHosts.allSatisfy({ ExternalPlanner.publicApplicationHost($0.destination.networkAddress) }) else {
                throw ExternalLeaseFailure.routeRejected
            }
            let verdicts = try ExternalPlanner.reviewEach(newHosts.map(\.destination), observation: clear, now: uptime())
            guard verdicts.count == newHosts.count else { throw ExternalLeaseFailure.routeRejected }
            var refused = Set<UInt32>()
            for (item, verdict) in zip(newHosts, verdicts) {
                let host = item.destination.networkAddress
                guard case .success(let proposal) = verdict,
                      !clear.routes.contains(where: { $0.destination.prefixLength > 1 && $0.destination.contains(host) }) else {
                    refused.insert(host.rawValue)
                    continue
                }
                // Check the verdict from this exact snapshot, without planning it
                // a second time. install() still reviews the final pre-write table.
                guard ExternalLeaseRoute(proposal, scoped: true) == item else { throw ExternalLeaseFailure.networkChanged }
                guard proposal.disposition == .wouldAdd else { throw ExternalLeaseFailure.routeRejected }
            }
            // One that the session already holds was fine before, so the network has changed.
            guard refused.isDisjoint(with: hosts) else { throw ExternalLeaseFailure.routeRejected }
            newHosts.removeAll { refused.contains($0.destination.networkAddress.rawValue) }
            if !newHosts.isEmpty { try clear.checkFresh(now: uptime()) }
            let kept = wanted.subtracting(refused)
            guard !removals.isEmpty || !newSites.isEmpty || !newHosts.isEmpty else {
                hosts = kept; sites = next
                return refused
            }
            if !removals.isEmpty {
                snapshot = try remove(Set(removals.map(\.route.destination)))
                try checkSnapshot(snapshot)
            }
            // Write-ahead: the marker names the new owned set before any ADD.
            let additions = newSites + newHosts
            try mark(owned.map(\.route) + additions)
            for position in owned.indices { owned[position].index = position }
            if additions.isEmpty {
                try checkLive()
                verifiedAt = snapshot.capturedAtUptime
            } else {
                try install(additions, before: snapshot) { _ in true }
            }
            hosts = kept; sites = next
            return refused
        } catch ExternalLeaseFailure.siteRejected {
            throw ExternalLeaseFailure.siteRejected
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
            throw error
        }
    }

    /// Without rows there is nothing to recover, so there is no marker either.
    private func mark(_ routes: [ExternalLeaseRoute]) throws {
        if journalStarted, !routes.isEmpty { try amend(routes); return }
        do {
            if journalStarted { try journal.finish(); journalStarted = false }
            else if !routes.isEmpty { try journal.begin(session: UUID(), routes: routes); journalStarted = true }
        } catch { journalHealthy = false; throw ExternalLeaseFailure.journalFailed }
    }

    /// Releases come from a validated application session, never from a
    /// route-table hint. The fixed preflight address goes last, with `hold`.
    public func releaseHosts(_ addresses: [UInt32]) throws { try updateHosts(release: addresses, add: []) }
    /// Only an authorized application transaction can request exact host routes.
    @discardableResult
    public func requireHosts(_ addresses: [UInt32]) throws -> Set<UInt32> { try updateHosts(release: [], add: addresses) }
    @discardableResult
    public func updateHosts(release released: [UInt32], add added: [UInt32]) throws -> Set<UInt32> {
        guard state == .active, released.count <= 8, added.count <= 8, !released.isEmpty || !added.isEmpty,
              Set(released).count == released.count, Set(added).count == added.count,
              hosts.isSuperset(of: released) else { throw ExternalLeaseFailure.invalidState }
        guard !released.contains(Self.anchor) else {
            failure = .invalidState
            stop()
            throw ExternalLeaseFailure.invalidState
        }
        return try hold(hosts: hosts.subtracting(released).union(added), sites: sites)
    }

    /// Static and borrowed coverage must never turn into a new refreshable receipt.
    /// Use only committed rows, not the last resolver output, as the diff baseline.
    public func refreshResolved(_ expansion: ExternalDomainExpansion?) {
        // A failed lookup carries no new information. Do not revoke existing rows.
        guard state == .active, plan.controlledLifetime, !refreshableDestinations.isEmpty, let expansion else { return }
        let answers = expansion.destinations
        guard !answers.isEmpty, answers.count <= ExternalDomainResolver.totalLimit,
              answers.allSatisfy({ $0.prefixLength == 32 }) else {
            failure = .invalidState
            stop()
            return
        }
        let removals = Set(owned.compactMap { item -> IPv4CIDR? in
            let cidr = item.route.destination
            return item.refreshable && !answers.contains(where: { cidr.contains($0.networkAddress) }) ? cidr : nil
        })
        let physical = plan.preview.topology.physical
        let candidates = answers.sorted().compactMap { host -> ExternalLeaseRoute? in
            if owned.contains(where: { $0.route.destination.contains(host.networkAddress) }) { return nil }
            if plan.preview.proposals.contains(where: {
                $0.disposition == .alreadyDirectNoOwnership && $0.destination.contains(host.networkAddress)
            }) { return nil }
            return .init(destination: host, gateway: physical.gateway, interface: physical.interface)
        }
        refreshTruncated = expansion.truncated
        refreshRoutes(add: candidates, remove: removals, allowTruncation: true)
    }

    private func reviewed(_ routes: [ExternalLeaseRoute], observation: ExternalObservation,
                          else refusal: ExternalLeaseFailure? = nil) throws -> [ExternalLeaseRoute] {
        guard !routes.isEmpty else { return [] }
        let targets = routes.map(\.destination)
        let proposals: [ExternalRouteProposal]
        if plan.session {
            proposals = try ExternalPlanner.reviewEach(targets, observation: observation, now: uptime()).map { verdict -> ExternalRouteProposal in
                do { return try verdict.get() } catch {
                    if let refusal { throw refusal }
                    throw error
                }
            }
        } else {
            proposals = try ExternalPlanner.reviewDomainHosts(targets, observation: observation, now: uptime())
        }
        guard zip(proposals, routes).allSatisfy({ ExternalLeaseRoute($0, scoped: $1.scoped) == $1 }) else {
            throw ExternalLeaseFailure.networkChanged
        }
        return zip(proposals, routes).filter { $0.0.disposition == .wouldAdd }.map { $0.1 }
    }

    /// Validate all candidates before the first change, including over-budget answers.
    func refreshRoutes(add routes: [ExternalLeaseRoute], remove destinations: Set<IPv4CIDR>, allowTruncation: Bool = false) {
        guard state == .active, plan.controlledLifetime, !plan.session, !routes.isEmpty || !destinations.isEmpty else { return }
        do {
            try checkLive()
            guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
                throw ExternalLeaseFailure.networkChanged
            }
            var snapshot = try driver.observe()
            try checkSnapshot(snapshot)
            let permitted = Set(owned.filter(\.refreshable).map(\.route.destination))
            guard destinations.isSubset(of: permitted) else { throw ExternalLeaseFailure.invalidState }
            let eligible = try reviewed(routes, observation: snapshot)
            let maximum = 8
            let available = maximum - owned.count + destinations.count
            if eligible.count > available {
                guard allowTruncation else { throw ExternalLeaseFailure.limit }
                refreshTruncated = true
            }
            let additions = Array(eligible.prefix(available))
            if !destinations.isEmpty {
                snapshot = try remove(destinations)
                try checkSnapshot(snapshot)
            }
            // Write-ahead: the marker names the post-refresh owned set before any ADD.
            if (!destinations.isEmpty || !additions.isEmpty), !owned.isEmpty || !additions.isEmpty {
                guard journalStarted else { throw ExternalLeaseFailure.journalFailed }
                let intended = owned.map(\.route) + additions
                guard (1...maximum).contains(intended.count) else { throw ExternalLeaseFailure.limit }
                try amend(intended)
                for position in owned.indices { owned[position].index = position }
            }
            if additions.isEmpty {
                try checkLive()
                verifiedAt = snapshot.capturedAtUptime
            } else {
                try install(additions, before: snapshot) { _ in true }
            }
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
        }
    }

    /// Delete a validated set while active: receipts one by one, one table after.
    /// The caller has just matched every owned row, so no row is read again here;
    /// the driver compares the kernel's live entry with the receipt before each DELETE.
    private func remove(_ destinations: Set<IPv4CIDR>) throws -> ExternalObservation {
        let items = try destinations.sorted().map { destination -> Owned in
            guard let item = owned.first(where: { $0.route.destination == destination }), item.refreshable else {
                throw ExternalLeaseFailure.invalidState
            }
            return item
        }
        var gone: [(Owned, String)] = []
        for item in items {
            try checkLive()
            guard driver.drainEvents() else { throw ExternalLeaseFailure.networkChanged }
            guard driver.owns(item.token) else {
                // Somebody else touched this key. Only its absence lets the lease continue.
                gone.append((item, "alreadyAbsent")); continue
            }
            try note("willRemove", item.index)
            guard case .acknowledged = driver.remove(item.token) else { throw ExternalLeaseFailure.routeRejected }
            gone.append((item, "removeReadback"))
        }
        let after = try driver.observe()
        try after.checkFresh(now: uptime())
        for (item, event) in gone {
            guard !after.routes.contains(where: { $0.destination == item.route.destination }) else {
                throw event == "alreadyAbsent" ? ExternalLeaseFailure.networkChanged : .readbackFailed
            }
            try note(event, item.index)
            owned.removeAll { $0.token == item.token }
        }
        return after
    }
    private func amend(_ routes: [ExternalLeaseRoute]) throws {
        do { try journal.amend(routes: routes) }
        catch { journalHealthy = false; throw ExternalLeaseFailure.journalFailed }
    }
    public func stop() {
        guard state == .active || state == .applying || state == .idle else { return }
        state = .stopping
        owned = Array(cleanup(owned.reversed()).reversed())
        if let final = try? driver.observe() {
            // Snapshot comparison only, not DNS query behavior, packet egress or a
            // proof that another privileged process cannot modify routes afterwards.
            if (try? final.checkFresh(now: uptime())) != nil {
                postObservation = Self.same(plan.baseline, final) ? .unchanged : .changed
            }
        }
        guard owned.isEmpty, !uncertainWrite, journalHealthy else {
            state = .recoveryRequired; if failure == nil { failure = .recoveryRequired }; return
        }
        if journalStarted {
            do { try journal.finish() }
            catch { recordCleanupFailure("finishJournal", "journalFailed"); state = .recoveryRequired; failure = .journalFailed; return }
        }
        state = .closed
    }
    /// One table before, one receipt per DELETE, one table after. If the first table
    /// cannot be read nothing was written yet, so the items are then taken one at a
    /// time and a passing read failure cannot leave the whole set behind.
    private func cleanup(_ items: [Owned]) -> [Owned] {
        guard !items.isEmpty else { return [] }
        let before: ExternalObservation
        do {
            before = try driver.observe()
            try before.checkFresh(now: uptime())
        } catch {
            guard items.count == 1 else { return items.flatMap { cleanup([$0]) } }
            recordCleanupFailure("beforeDeleteObservation", Self.category(error))
            return items
        }
        var kept: Set<UInt64> = []
        var deleted: [Owned] = []
        for item in items {
            var stage = "alreadyAbsentJournal"
            do {
                let rows = before.routes.filter { $0.destination == item.route.destination }
                // All-scope absence is sufficient to refrain from deletion, regardless
                // of which actor removed it. It does not recreate deletion authority.
                if rows.isEmpty { try note("alreadyAbsent", item.index); continue }
                guard rows.count == 1, let row = rows.first, item.route.matches(row),
                      item.row == nil || row == item.row, driver.drainEvents(), driver.owns(item.token) else {
                    recordCleanupFailure("ownershipCheck", "unconfirmed")
                    kept.insert(item.token); continue
                }
                stage = "willRemoveJournal"
                try note("willRemove", item.index)
                guard case .acknowledged = driver.remove(item.token) else {
                    recordCleanupFailure("delete", "unconfirmed")
                    kept.insert(item.token); continue
                }
                deleted.append(item)
            } catch {
                recordCleanupFailure(stage, Self.category(error))
                kept.insert(item.token)
            }
        }
        if !deleted.isEmpty {
            do {
                let after = try driver.observe()
                try after.checkFresh(now: uptime())
                for item in deleted {
                    if after.routes.contains(where: { $0.destination == item.route.destination }) {
                        recordCleanupFailure("afterDeleteReadback", "stillPresent")
                        kept.insert(item.token); continue
                    }
                    do { try note("removeReadback", item.index) }
                    catch {
                        recordCleanupFailure("removeReadbackJournal", Self.category(error))
                        kept.insert(item.token)
                    }
                }
            } catch {
                recordCleanupFailure("afterDeleteObservation", Self.category(error))
                kept.formUnion(deleted.map(\.token))
            }
        }
        return items.filter { kept.contains($0.token) }
    }
    private static func category(_ error: any Error) -> String {
        (error as? ExternalError)?.rawValue ?? (error as? ExternalLeaseFailure)?.rawValue ??
            (error is ExternalRouteParseDiagnostic ? "routeParse" : "unknown")
    }
    private func recordCleanupFailure(_ stage: String, _ category: String) {
        if cleanupDiagnostic == nil { cleanupDiagnostic = "stage=\(stage) reason=\(category)" }
    }
    private func checkLive(review: Bool = false) throws {
        let time = now()
        guard time.isFinite, time >= lastClock else { throw ExternalLeaseFailure.expired }
        lastClock = time
        guard !cancelled() else { throw ExternalLeaseFailure.cancelled }
        if review, time - plan.reviewedAt >= 30 { throw ExternalLeaseFailure.expired }
        if let deadline, time >= deadline { throw ExternalLeaseFailure.expired }
    }
    private func note(_ event: String, _ index: Int) throws {
        do { try journal.record(event, index: index) }
        catch { journalHealthy = false; throw ExternalLeaseFailure.journalFailed }
    }
    private func recordObservationError(_ error: any Error) {
        if let observed = error as? ExternalError { observationErrorCode = observed.rawValue }
        else if error is ExternalRouteParseDiagnostic { observationErrorCode = "routeParse" }
    }
    private func checkSnapshot(_ observed: ExternalObservation) throws {
        try observed.checkFresh(now: uptime())
        var rows = observed.routes
        for item in owned {
            guard let row = item.row, rows.remove(row) != nil else { throw ExternalLeaseFailure.readbackFailed }
        }
        let interfacesChanged = Set(observed.interfaces) != Set(plan.baseline.interfaces)
        let physicalPathsChanged = Set(observed.physicalPaths) != Set(plan.baseline.physicalPaths)
        let dnsChanged = Set(observed.observedDNSServers) != Set(plan.baseline.observedDNSServers)
        let epochRows = ExternalRouteEpoch.rows(rows)
        let epochBaseline = ExternalRouteEpoch.rows(plan.baseline.routes)
        guard !interfacesChanged, !physicalPathsChanged, !dnsChanged,
              epochRows == epochBaseline else {
            let added = rows.subtracting(plan.baseline.routes)
            let removed = plan.baseline.routes.subtracting(rows)
            snapshotChangeSummary = "interfaces_changed=\(interfacesChanged) physical_paths_changed=\(physicalPathsChanged) " +
                "dns_changed=\(dnsChanged) routes_added=\(added.count) routes_removed=\(removed.count)"
            func ignoringInterfaceReference(_ values: Set<ExternalRoute>) -> Set<ExternalRoute> {
                Set(values.map { row in
                    ExternalRoute(destination: row.destination, gateway: row.gateway, interface: row.interface,
                                  flags: row.flags.filter { $0 != "i" }, isExpired: row.isExpired)
                })
            }
            let ifrefOnly = ignoringInterfaceReference(rows) == ignoringInterfaceReference(plan.baseline.routes)
            snapshotRouteChangeShapes = "ifref_only=\(ifrefOnly);added=[\(ExternalRouteEpoch.shapes(added))];removed=[\(ExternalRouteEpoch.shapes(removed))];" +
                "epoch_added=[\(ExternalRouteEpoch.shapes(epochRows.subtracting(epochBaseline), limit: 4))];" +
                "epoch_removed=[\(ExternalRouteEpoch.shapes(epochBaseline.subtracting(epochRows), limit: 4))]"
            throw ExternalLeaseFailure.networkChanged
        }
    }
    private static func same(_ a: ExternalObservation, _ b: ExternalObservation) -> Bool {
        Set(a.interfaces) == Set(b.interfaces) && Set(a.physicalPaths) == Set(b.physicalPaths) &&
        Set(a.observedDNSServers) == Set(b.observedDNSServers) && ExternalRouteEpoch.rows(a.routes) == ExternalRouteEpoch.rows(b.routes)
    }
}
