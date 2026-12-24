// SPDX-License-Identifier: MIT
import Foundation
import ExternalCore
import PolicyCore

public enum ExternalLeaseFailure: String, Error, Sendable {
    case invalidState, consentRequired, limit, expired, cancelled, networkChanged
    case observationFailed, routeRejected, routeUncertain, readbackFailed, journalFailed, recoveryRequired
}
public enum ExternalLeaseState: String, Sendable { case idle, applying, active, stopping, closed, recoveryRequired }
public enum ExternalPostObservation: String, Sendable { case notObserved, unchanged, changed }

public struct ExternalLeaseRoute: Hashable, Codable, Sendable {
    public let destination: IPv4CIDR
    public let gateway: IPv4Address
    public let interface: String
    public init(destination: IPv4CIDR, gateway: IPv4Address, interface: String) {
        self.destination = destination; self.gateway = gateway; self.interface = interface
    }
    init(_ proposal: ExternalRouteProposal) {
        destination = proposal.destination; gateway = proposal.gateway; interface = proposal.interface
    }
    func matches(_ route: ExternalRoute, scoped: Bool = false) -> Bool {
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

    public static func applicationSession(observation: ExternalObservation, uptime: TimeInterval,
                                          clock: TimeInterval, managed: Bool = false) throws -> Self {
        let single = try interfaceTrial(observation: observation, uptime: uptime, clock: clock, sample: .upper)
        return .init(preview: single.preview, additions: single.additions, baseline: observation, reviewedAt: clock,
                     lifetime: 120, controlledLifetime: managed, scopedTrial: true, applicationScope: true)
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
        return .init(preview: reviewed.preview, additions: reviewed.additions, baseline: observation,
                     reviewedAt: clock, lifetime: 15, controlledLifetime: false, scopedTrial: true, applicationScope: false)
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
        return Self(preview: preview, additions: preview.proposals.filter { $0.disposition == .wouldAdd }.map(ExternalLeaseRoute.init),
                    baseline: observation, reviewedAt: clock, lifetime: lifetime, controlledLifetime: controlledLifetime, scopedTrial: false, applicationScope: false)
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
}
public extension ExternalRouteOperating {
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
            if plan.additions.isEmpty { state = .closed; return }
            do { try journal.begin(session: UUID(), routes: plan.additions); journalStarted = true }
            catch { journalHealthy = false; throw ExternalLeaseFailure.journalFailed }
            try checkLive()
            deadline = plan.controlledLifetime ? nil : lastClock + plan.lifetime
            try install(plan.additions, before: before) { self.refreshableDestinations.contains($0.destination) }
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
        let hosts = routes.filter { refreshable($0) && $0.destination.prefixLength == 32 }
        guard try reviewed(hosts, observation: before) == hosts else { throw ExternalLeaseFailure.networkChanged }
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
            let rows = after.routes.filter { $0.destination == route.destination }
            guard rows.count == 1, let row = rows.first, route.matches(row, scoped: plan.scopedTrial) else {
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

    #if os(macOS)
    public func confirmApplicationPaths() throws {
        // The update that just finished ended with a full verified table. Repeat it
        // only when that is no longer the case, not for every confirmation.
        if let verifiedAt, (0..<0.25).contains(uptime() - verifiedAt), driver.drainEvents(),
           owned.allSatisfy({ driver.owns($0.token) }), (try? checkLive()) != nil {} else { poll() }
        guard state == .active, plan.applicationScope, !owned.isEmpty,
              let link = plan.baseline.interfaces.first(where: { $0.name == plan.preview.topology.physical.interface }),
              let vpn = plan.baseline.interfaces.first(where: { $0.name == plan.preview.topology.tunnelInterface }),
              let index = link.linkIndex, index > 0 else { throw ExternalLeaseFailure.invalidState }
        for item in owned {
            let address = item.route.destination.networkAddress
            guard let normal = ExternalIPv4PathProbe.selection(address, boundTo: nil).address,
                  let direct = ExternalIPv4PathProbe.selection(address, boundTo: index).address,
                  vpn.addresses.contains(IPv4Address(rawValue: normal)),
                  link.addresses.contains(IPv4Address(rawValue: direct)), normal != direct else {
                throw ExternalLeaseFailure.readbackFailed
            }
        }
    }
    #endif

    /// Releases come from a validated application session, never from a
    /// route-table hint. The fixed handshake address is not refreshable.
    public func releaseHosts(_ addresses: [UInt32]) throws {
        _ = try release(addresses)
    }
    /// Only an authorized application transaction can request exact host routes.
    public func requireHosts(_ addresses: [UInt32]) throws {
        try require(addresses, verified: nil)
    }
    /// One request that releases and adds: the table read after the deletions is
    /// also the table before the additions.
    public func updateHosts(release released: [UInt32], add added: [UInt32]) throws {
        let after = released.isEmpty ? nil : try release(released)
        if !added.isEmpty { try require(added, verified: after) }
    }

    private func release(_ addresses: [UInt32]) throws -> ExternalObservation? {
        guard state == .active, plan.applicationScope, plan.controlledLifetime,
              (1...8).contains(addresses.count), Set(addresses).count == addresses.count else {
            throw ExternalLeaseFailure.invalidState
        }
        let keys = try Set(addresses.map { try IPv4CIDR(address: IPv4Address(rawValue: $0), prefixLength: 32) })
        let after = refreshRoutes(add: [], remove: keys)
        guard state == .active else { throw failure ?? ExternalLeaseFailure.recoveryRequired }
        return after
    }

    private func require(_ addresses: [UInt32], verified: ExternalObservation?) throws {
        guard state == .active, plan.applicationScope, (1...8).contains(addresses.count),
              Set(addresses).count == addresses.count else { throw ExternalLeaseFailure.invalidState }
        do {
            try checkLive()
            guard driver.drainEvents(), owned.allSatisfy({ driver.owns($0.token) }) else {
                throw ExternalLeaseFailure.networkChanged
            }
            let before = try verified ?? driver.observe()
            try checkSnapshot(before)
            let existing = Set(owned.map { $0.route.destination.networkAddress.rawValue })
            let wants = addresses.filter { !existing.contains($0) }
            guard !wants.isEmpty else { verifiedAt = before.capturedAtUptime; return }
            guard owned.count + wants.count <= 48 else { throw ExternalLeaseFailure.limit }
            let physical = plan.preview.topology.physical
            let routes = try wants.map { address -> ExternalLeaseRoute in
                let host = IPv4Address(rawValue: address)
                guard ExternalPlanner.publicApplicationHost(host),
                      !before.routes.contains(where: {
                          $0.destination.contains(host) && $0.destination.prefixLength > 1
                      }) else { throw ExternalLeaseFailure.routeRejected }
                return .init(destination: try IPv4CIDR(address: host, prefixLength: 32),
                             gateway: physical.gateway, interface: physical.interface)
            }
            guard try reviewed(routes, observation: before) == routes else { throw ExternalLeaseFailure.routeRejected }
            try amend(owned.map(\.route) + routes)
            for position in owned.indices { owned[position].index = position }
            try install(routes, before: before) { _ in true }
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
            throw error
        }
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

    private func reviewed(_ routes: [ExternalLeaseRoute], observation: ExternalObservation) throws -> [ExternalLeaseRoute] {
        guard !routes.isEmpty else { return [] }
        let proposals = try ExternalPlanner.reviewDomainHosts(routes.map(\.destination),
                                                              observation: observation, now: uptime())
        guard proposals.map(ExternalLeaseRoute.init) == routes else { throw ExternalLeaseFailure.networkChanged }
        return proposals.filter { $0.disposition == .wouldAdd }.map(ExternalLeaseRoute.init)
    }

    /// Validate all candidates before the first change, including over-budget answers.
    /// Returns the last verified table while the lease stays active.
    @discardableResult
    func refreshRoutes(add routes: [ExternalLeaseRoute], remove destinations: Set<IPv4CIDR>,
                       allowTruncation: Bool = false) -> ExternalObservation? {
        guard state == .active, plan.controlledLifetime, !routes.isEmpty || !destinations.isEmpty else { return nil }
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
            let maximum = plan.applicationScope ? 48 : 8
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
            return snapshot
        } catch {
            recordObservationError(error)
            failure = error as? ExternalLeaseFailure ?? .observationFailed
            stop()
            return nil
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
                guard rows.count == 1, let row = rows.first, item.route.matches(row, scoped: plan.scopedTrial),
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
            func shapes(_ values: Set<ExternalRoute>, limit: Int = 2) -> String {
                let rendered = values.map { row in
                    let kind = row.interface.hasPrefix("utun") ? "utun" : (row.interface.hasPrefix("en") ? "en" : "other")
                    let flags = row.flags.filter { "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".contains($0) }.prefix(24)
                    let gateway = (try? IPv4Address(row.gateway)) != nil ? "ipv4" : (row.gateway.hasPrefix("link#") ? "link" : "other")
                    return "p\(row.destination.prefixLength)/f=\(flags)/if=\(kind)/gw=\(gateway)/expired=\(row.isExpired)"
                }.sorted()
                let head = rendered.prefix(limit).joined(separator: ",")
                return rendered.count > limit ? head + ",+\(rendered.count - limit)" : head
            }
            func ignoringInterfaceReference(_ values: Set<ExternalRoute>) -> Set<ExternalRoute> {
                Set(values.map { row in
                    ExternalRoute(destination: row.destination, gateway: row.gateway, interface: row.interface,
                                  flags: row.flags.filter { $0 != "i" }, isExpired: row.isExpired)
                })
            }
            let ifrefOnly = ignoringInterfaceReference(rows) == ignoringInterfaceReference(plan.baseline.routes)
            snapshotRouteChangeShapes = "ifref_only=\(ifrefOnly);added=[\(shapes(added))];removed=[\(shapes(removed))];epoch_added=[\(shapes(epochRows.subtracting(epochBaseline), limit: 4))];epoch_removed=[\(shapes(epochBaseline.subtracting(epochRows), limit: 4))]"
            throw ExternalLeaseFailure.networkChanged
        }
    }
    private static func same(_ a: ExternalObservation, _ b: ExternalObservation) -> Bool {
        Set(a.interfaces) == Set(b.interfaces) && Set(a.physicalPaths) == Set(b.physicalPaths) &&
        Set(a.observedDNSServers) == Set(b.observedDNSServers) && ExternalRouteEpoch.rows(a.routes) == ExternalRouteEpoch.rows(b.routes)
    }
}
