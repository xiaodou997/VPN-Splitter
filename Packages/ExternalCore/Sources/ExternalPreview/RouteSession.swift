// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalControl
import ExternalCore
import PolicyCore

/// One connection to the route service. A refused site list (`.sites`) leaves it
/// usable; after any other error it is closed and the service undoes its rows.
@MainActor protocol RoutePort: AnyObject {
    func open() async throws
    /// Returns the added hosts that got no row.
    @discardableResult
    func update(add: [UInt32], release: [UInt32], sites: [IPv4CIDR]?) async throws -> [UInt32]
    /// The system asks this port on 127.0.0.1 for the domains and all below them. Nil ends that.
    func answer(_ names: [String], port: UInt16?) async throws
    func leave() async throws
    func stop() async throws
    func close()
}

@MainActor final class NativeRoutePort: RoutePort {
    private let client: RouteServiceClient
    init(index: UInt32) { client = RouteServiceClient(session: UUID(), index: index) }
    func open() async throws { try await client.send(.open) }
    func update(add: [UInt32], release: [UInt32], sites: [IPv4CIDR]?) async throws -> [UInt32] {
        try await client.send(.update, add: add, release: release, sites: sites?.map {
            RouteBlock(address: $0.networkAddress.rawValue, prefix: UInt8($0.prefixLength))
        })
    }
    func answer(_ names: [String], port: UInt16?) async throws { try await client.send(.names, names: names, port: port) }
    func leave() async throws { try await client.send(.leave) }
    func stop() async throws {
        defer { client.close() }
        try await client.send(.stop)
    }
    func close() { client.close() }
}

/// What the app needs from the system, replaced as a whole in tests.
@MainActor struct RouteEnvironment {
    var capture: @MainActor () async throws -> ExternalObservation
    var now: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var connect: @MainActor (UInt32) -> any RoutePort
    /// After an app update the previous service still runs (ADR-EX-INT-18).
    var prepare: @MainActor () async throws -> Void
    var audit: @MainActor () async throws -> Void
    var markerAbsent: @MainActor () -> Bool
    var needsScopedHosts: @MainActor (UInt32, [IPv4CIDR]) -> Bool
    /// Takes the service itself out of the system, for an uninstall.
    var remove: @MainActor () async throws -> Void = {}
    /// Well inside the 10 seconds after which the service ends a silent session.
    var silence: Duration = .seconds(3)

    /// A refusal of a service from before an update is not the last word.
    static func audit(ask: () async throws -> Void, replace: () async throws -> Bool) async throws {
        do { try await ask() } catch let refusal as RouteServiceError where [.cleanup, .changed].contains(refusal) {
            guard try await replace() else { throw refusal }
            try await ask()
        }
    }

    nonisolated static var recoveryMarkerAbsent: Bool {
        var info = stat()
        return lstat("/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial/active", &info) == -1 && errno == ENOENT
    }

    static func system(capture: @escaping @MainActor () async throws -> ExternalObservation) -> Self {
        .init(capture: capture, connect: { NativeRoutePort(index: $0) },
              prepare: { try await RouteServiceClient.registerAgainIfUpdated() },
              audit: { try await audit(ask: {
                  let client = RouteServiceClient(session: UUID(), index: 0)
                  defer { client.close() }
                  try await client.send(.audit)
              }, replace: { try await RouteServiceClient.replaceAfterRefusal() }) },
              markerAbsent: { recoveryMarkerAbsent },
              needsScopedHosts: { ExternalIPv4PathProbe.needsScopedHosts($0, sites: $1) },
              remove: { try await RouteServiceClient.removeIfRegistered() })
    }
}

/// The one route service session, shared by the two parts that can use it: selected
/// applications and websites with addresses (ADR-EX-RULE-03). Either part may start
/// first, and either may end while the other goes on. All messages and every reading
/// that is compared with the session's rows run one after another, so a comparison
/// never meets a half finished change.
@MainActor final class RouteSession {
    enum Part: Hashable, Sendable { case applications, sites }

    private let environment: RouteEnvironment
    let ipv6 = IPv6SessionRoutes()
    private var port: (any RoutePort)?
    /// The network as it was before the session, without any row of ours.
    private var baseline: ApplicationPath?
    private(set) var parts: Set<Part> = []
    private(set) var hosts: Set<UInt32> = []
    private(set) var sites: [IPv4CIDR] = []
    private var answering = false
    private var lost: (any Error)?
    private var last: Task<Void, Never>?
    private var waiting = 0
    private var sent = ContinuousClock.Instant.now
    /// What the last comparison found changed: fixed words and row shapes, for the log.
    private(set) var mismatch: String?

    nonisolated static let hostLimit = 192
    nonisolated static let siteLimit = ExternalSites.maximumRoutes + Wildcard.maximumAddresses
    nonisolated static let anchor = ExternalIPv4PathProbe.Sample.upper.address.rawValue

    init(_ environment: RouteEnvironment) { self.environment = environment }

    var isOpen: Bool { port != nil }
    /// Read-only comparison for a site query. Never a grant to start or change a session.
    var diagnosticPair: ExternalIPv6PathProbe.Pair? {
        guard isOpen, lost == nil, let baseline else { return nil }
        return .init(baseline.link, baseline.vpn)
    }
    /// Hosts that no site covers. Only these have an interface-scoped row.
    var scopedHosts: Set<UInt32> {
        hosts.filter { host in !sites.contains { $0.contains(IPv4Address(rawValue: host)) } }
    }
    /// The recovery marker exists exactly while the session owns a row. During a
    /// change nothing can be said yet.
    var markerAsExpected: Bool {
        waiting > 0 || environment.markerAbsent() == (hosts.isEmpty && sites.isEmpty)
    }
    func needsScopedHosts(_ index: UInt32) -> Bool { environment.needsScopedHosts(index, sites) }

    // MARK: Reading

    /// The current network without our rows. While a session is open it must still be
    /// the network the session was opened on.
    func original() async throws -> ApplicationPath {
        try await serially { try await self.reading().path }
    }
    /// Whether nothing but our own rows has changed since `initial`.
    func matches(_ initial: ApplicationPath) async throws -> Bool {
        try await serially {
            self.compare(try await self.current().path, with: initial)
        }
    }
    /// The capture behind `original`, for judging new targets.
    func observation() async throws -> ExternalObservation {
        try await serially { try await self.reading().observation }
    }

    /// For checks that ask the system for a path: no change can start meanwhile.
    func steady<T: Sendable>(_ check: @escaping @MainActor ([IPv4CIDR]) async throws -> T) async throws -> T {
        try await serially { try await check(self.sites) }
    }

    private func current() async throws -> (observation: ExternalObservation, path: ApplicationPath) {
        let observation: ExternalObservation
        do { observation = try await environment.capture() }
        catch let failure as ApplicationSplitFailure { throw failure }
        catch { throw ApplicationSplitFailure.network }
        return (observation, try ApplicationPath(observation, now: environment.now()))
    }
    private func reading() async throws -> (observation: ExternalObservation, path: ApplicationPath) {
        let (observation, path) = try await current()
        guard let baseline else { return (observation, path) }
        guard compare(path, with: baseline) else { throw ApplicationSplitFailure.network }
        return (observation.removing(path.routes.subtracting(baseline.routes)), baseline)
    }

    private func compare(_ path: ApplicationPath, with initial: ApplicationPath) -> Bool {
        let same = path.matches(initial, hosts: scopedHosts, sites: sites)
        mismatch = same ? nil : path.difference(from: initial)
        return same
    }

    // MARK: Changing

    /// Returns the network the session was opened on.
    @discardableResult
    func join(_ part: Part) async throws -> ApplicationPath {
        try await serially {
            if self.port != nil {
                let path = try await self.reading().path
                self.parts.insert(part)
                return path
            }
            guard self.environment.markerAbsent() else { throw ApplicationSplitFailure.scopeRecovery }
            try await self.environment.prepare()
            let path = try await self.current().path
            guard let index = path.link.linkIndex else { throw ApplicationSplitFailure.network }
            let port = self.environment.connect(index)
            do { try await port.open() } catch { port.close(); throw error }
            self.port = port
            self.baseline = path
            self.lost = nil
            self.sent = .now
            self.parts = [part]
            return path
        }
    }

    /// Throws what ended the session, also when the other part noticed it first.
    func require(_ part: Part) throws {
        guard parts.contains(part) else { throw lost ?? RouteServiceError.unavailable }
    }

    /// Returns the hosts of `add` that cannot leave directly. The session holds the others.
    @discardableResult
    func change(add: [UInt32], release: [UInt32]) async throws -> [UInt32] {
        try await serially {
            try self.require(.applications)
            let next = self.hosts.subtracting(release).union(add)
            guard next.count <= Self.hostLimit else { throw RouteServiceError.capacity }
            let refused = try await self.send { try await $0.update(add: add, release: release, sites: nil) }
            self.hosts = next.subtracting(refused)
            return refused
        }
    }

    /// `.sites` means that the service did not accept the list and kept the old one.
    func set(_ next: [IPv4CIDR]) async throws {
        try await serially {
            try self.require(.sites)
            guard next != self.sites else { return }
            try await self.send { try await $0.update(add: [], release: [], sites: next) }
            self.sites = next
        }
    }

    /// Until the part leaves or the session ends, the system asks this app for these names.
    func answer(_ names: [String], port: UInt16) async throws {
        try await serially {
            try self.require(.sites)
            try await self.send { try await $0.answer(names, port: port) }
            self.answering = true
        }
    }

    /// The service ends a session that is silent for 10 seconds.
    func keepAlive() async throws {
        guard isOpen, ContinuousClock.now - sent > environment.silence else { return }
        try await serially {
            guard self.port != nil else { throw self.lost ?? RouteServiceError.unavailable }
            try await self.send { try await $0.update(add: [], release: [], sites: nil) }
        }
    }

    /// End one part. The last one ends the session. Throws when the removal of our
    /// rows is not confirmed.
    func leave(_ part: Part) async throws {
        try await serially {
            let joined = self.parts.remove(part) != nil
            guard self.port != nil else { return try await self.confirmGone() }
            guard joined else { return } // Stopped before it had joined; the other part goes on.
            if !self.parts.isEmpty {
                do {
                    switch part {
                    case .applications where !self.hosts.isEmpty:
                        try await self.send { try await $0.leave() }
                        self.hosts = []
                    case .sites:
                        if self.answering { try await self.send { try await $0.answer([], port: nil) }; self.answering = false }
                        if !self.sites.isEmpty { try await self.send { try await $0.update(add: [], release: [], sites: []) }; self.sites = [] }
                    default: break
                    }
                } catch { try await self.confirmGone() } // The whole session has ended.
                return
            }
            let port = self.port
            self.drop(nil)
            do { try await port?.stop() } catch { port?.close() }
            try await self.confirmGone()
        }
    }

    func audit() async throws {
        try await serially {
            guard self.port == nil, !self.environment.markerAbsent() else { return }
            // The service has just tried. Another press would end the same way.
            do { try await self.environment.audit() }
            catch RouteServiceError.cleanup { throw ApplicationSplitFailure.leftover }
            guard self.environment.markerAbsent() else { throw ApplicationSplitFailure.scopeRecovery }
        }
    }

    /// Nothing of a session is left, as far as the system shows.
    var isClean: Bool { port == nil && environment.markerAbsent() }

    /// Only the service can undo a row that is still there, so it stays as long as one is.
    func removeService() async throws {
        try await serially {
            guard self.isClean else { throw ApplicationSplitFailure.scopeRecovery }
            try await self.environment.remove()
        }
    }

    @discardableResult
    private func send<T>(_ message: @MainActor (any RoutePort) async throws -> T) async throws -> T {
        guard let port else { throw lost ?? RouteServiceError.unavailable }
        do {
            let answer = try await message(port)
            sent = .now
            return answer
        } catch RouteServiceError.sites {
            sent = .now
            throw RouteServiceError.sites
        } catch {
            port.close()
            drop(error)
            throw error
        }
    }

    /// The service undoes its rows as soon as the connection is gone.
    private func drop(_ reason: (any Error)?) {
        port = nil
        baseline = nil
        parts = []
        hosts = []
        sites = []
        answering = false
        lost = reason
    }

    private func confirmGone() async throws {
        for _ in 0..<30 where !environment.markerAbsent() { try await Task.sleep(for: .milliseconds(100)) }
        guard environment.markerAbsent() else { throw ApplicationSplitFailure.scopeRecovery }
    }

    /// Runs whole steps in order. A cancelled caller does not interrupt its step: the
    /// service and this object must agree afterwards.
    private func serially<T: Sendable>(_ step: @escaping @MainActor () async throws -> T) async throws -> T {
        let before = last
        waiting += 1
        let task = Task { @MainActor in
            await before?.value
            defer { waiting -= 1 }
            return try await step()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }
}

extension ApplicationPath {
    /// Compare against the unmodified baseline, except for exactly the rows the
    /// session holds. No trust in an arbitrary /32 or network.
    func matches(_ initial: Self, hosts: Set<UInt32>, sites: [IPv4CIDR]) -> Bool {
        guard !hosts.isEmpty || !sites.isEmpty else { return self == initial }
        guard hosts.count <= RouteSession.hostLimit, sites.count <= RouteSession.siteLimit,
              physical == initial.physical, link == initial.link, vpn == initial.vpn,
              pattern == initial.pattern, dns == initial.dns, routes.isSuperset(of: initial.routes) else { return false }
        let additions = routes.subtracting(initial.routes)
        let scoped = additions.filter(\.scoped), ordinary = additions.subtracting(scoped)
        guard scoped.count == hosts.count, Set(scoped.map { $0.destination.networkAddress.rawValue }) == hosts,
              scoped.allSatisfy({ $0.destination.prefixLength == 32 && ExternalPlanner.publicApplicationHost($0.destination.networkAddress) }),
              ordinary.count == sites.count, Set(ordinary.map(\.destination)) == Set(sites) else { return false }
        return additions.allSatisfy { row in
            row.usable && row.gateway == physical.gateway.description && row.interface == link.name &&
            row.flags.contains("H") == (row.destination.prefixLength == 32) &&
            Set("UGS2").isSubset(of: Set(row.flags)) && !row.flags.contains { "WLDMBR".contains($0) }
        }
    }
    /// No address and no interface name. Rows of the session itself are part of it.
    func difference(from initial: Self) -> String {
        let parts = [("gateway", physical != initial.physical), ("link", link != initial.link), ("vpn", vpn != initial.vpn),
                     ("pattern", pattern != initial.pattern), ("dns", dns != initial.dns)].filter(\.1).map(\.0)
        return "changed=[\(parts.joined(separator: ","))]" +
            " added=[\(ExternalRouteEpoch.shapes(routes.subtracting(initial.routes)))]" +
            " removed=[\(ExternalRouteEpoch.shapes(initial.routes.subtracting(routes)))]"
    }
}
#endif
