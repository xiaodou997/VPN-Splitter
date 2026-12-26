// SPDX-License-Identifier: MIT
import AppCore
import Foundation
@preconcurrency import NetworkExtension
import PolicyCore
import ManagedSettings
import ManagedSettingsApple
import ProviderConfiguration
import ProviderSession

/// What the server assigned. Its IPv4 routes and its wish for all traffic are only counted.
/// Its IPv6 routes say what it carries of IPv6, and are not installed either.
struct OpenVPNAssignment: Equatable, Sendable {
    let address: String
    let prefix: Int
    let server: String
    let mtu: Int
    let dns: [String]
    let routes: Int
    let defaultRoute: Bool
    /// Nil: the server assigned none.
    let address6: String?
    let routes6: [String]

    var ranges6: [IPv6CIDR] { address6 == nil ? [] : routes6.compactMap { try? IPv6CIDR($0) } }
}
enum OpenVPNSignal: Sendable {
    /// The protocol is up. Packets wait for the settings of this epoch.
    case assigned(UInt64, OpenVPNAssignment)
    case reconnecting
    case ended(ManagedRunFailure)
}
/// Everything the core needs, with addresses in place of names: it never resolves one.
struct OpenVPNRequest: Sendable {
    let profile: String
    let username: String
    let password: String
    let keyPassword: String
    let allowsCBC: Bool
}

/// The system settings for one assignment on one network, with what the websites stand for.
@MainActor
private struct OpenVPNPlan {
    let assignment: OpenVPNAssignment
    let draft: ManagedSettingsDraft
    let resolvers: [PolicyCore.IPv4Address]
    let sites: [ManagedSiteState]
    let gate: ManagedIPv6Gate
    let filter: ManagedTrafficRules.Filter
    let mtu: Int

    init(_ assignment: OpenVPNAssignment, input: CheckedManagedOpenVPNInput, answers: ManagedSiteAnswers, wild: ManagedWildcardAnswers, servers: [String],
         network: ManagedUnderlaySnapshot, context: PlanContext) throws {
        self.assignment = assignment
        guard ManagedWireGuardInput.isUnicast(assignment.address) else { throw ManagedRunFailure.noAddress }
        let mtu = try network.resolvedMTU((576...65_535).contains(assignment.mtu) ? assignment.mtu : nil)
        let own = assignment.address6.flatMap { try? PolicyCore.IPv6Address($0) }.flatMap { ManagedIPv6Gate.isRoutable($0) ? $0 : nil }
        self.mtu = mtu
        gate = ManagedIPv6Gate(own == nil || mtu < minimumIPv6MTU ? [] : assignment.ranges6)
        do {
            let underlay = try network.constraints(context: context)
            let outside = [assignment.server] + servers.filter { $0 != assignment.server }
            let direct = try underlay.infrastructure + [.init(id: "own", role: .localAddress, cidr: IPv4CIDR(assignment.address + "/32"))] +
                outside.enumerated().map { .init(id: "server-\($0)", role: .vpnEndpoint, cidr: try IPv4CIDR($1 + "/32")) }
            let rules = input.rules, elsewhere = direct.map(\.cidr)
            resolvers = rules.resolvers(assignment.dns, direct: elsewhere)
            filter = rules.filter(direct: elsewhere, resolvers: resolvers)
            let (policy, sites6, sites) = rules.resolved(answers, wild: wild, filter: filter, ranges6: gate.ranges)
            self.sites = sites
            guard rules.suffices(policy, resolvers: resolvers) else { throw ManagedRunFailure.siteName }
            draft = try PreparedOpenVPNPlan.prepare(
                source: .init(address: assignment.address, prefix: assignment.prefix, servers: outside,
                              dnsServers: resolvers.map(\.description), domains: policy.defaultAction == .vpn ? [] : rules.domains,
                              answered: rules.wildcards, mtu: mtu,
                              ipv6: TunnelIPv6(defaultAction: policy.defaultAction, sites: sites6, assigned: own.map { [$0] } ?? [], mtu: mtu)),
                policy: ManagedWireGuardInput.keepingDirect(policy, direct), context: context, underlay: underlay, standsAlone: rules.standsAlone)
        } catch let error as ManagedRunFailure { throw error } catch let error as PolicyCompilationError {
            throw error.diagnostics.contains { $0.code == .infrastructureConflict } ? ManagedRunFailure.ruleConflict : .configuration
        } catch { throw ManagedRunFailure.configuration }
    }
    func needsSettings(after old: OpenVPNPlan) -> Bool {
        draft.includedRoutes != old.draft.includedRoutes || draft.excludedRoutes != old.draft.excludedRoutes ||
            draft.input.dns != old.draft.input.dns || draft.input.ipv6 != old.draft.input.ipv6 || draft.input.mtu != old.draft.input.mtu ||
            draft.input.addresses != old.draft.input.addresses || draft.input.endpoints.first != old.draft.input.endpoints.first
    }
}

/// Connects first and asks for settings afterwards, because the server assigns the address.
@MainActor
private final class OpenVPNPreparedBackend: PreparedProviderBackend {
    let identity: ProviderSessionIdentity
    let engine: OpenVPNEngine
    private let epoch: FlowEpoch
    private weak var provider: NEPacketTunnelProvider?
    private let event: (String) -> Void
    private let connect: () -> Void
    private var settings: PacketFlowSettingsGate?
    private var started: (@Sendable (Result<Void, ProviderSessionFailure>) -> Void)?

    init(provider: NEPacketTunnelProvider, epoch: FlowEpoch, engine: OpenVPNEngine,
         event: @escaping (String) -> Void, connect: @escaping () -> Void) {
        identity = epoch.identity; self.epoch = epoch; self.provider = provider; self.engine = engine
        self.event = event; self.connect = connect
    }
    func start(completion: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        started = completion
        connect()
    }
    func finishStart(_ result: Result<Void, ProviderSessionFailure>) {
        let reply = started
        started = nil
        reply?(result)
    }
    func install(_ plan: OpenVPNPlan) async throws {
        let object = try PacketTunnelSettingsFactory.makeForInspection(plan.draft, current: plan.draft.input)
        let operation: PacketFlowSettingsGate.Operation = { [weak provider, epoch] reply in
            guard epoch.current() != nil, let provider else { reply(false); return }
            // The system calls back on a queue of its own, not on the main actor.
            provider.setTunnelNetworkSettings(object) { @Sendable error in reply(error == nil) }
        }
        let gate: PacketFlowSettingsGate, first = settings == nil
        if let settings { gate = settings }
        else {
            gate = try PacketFlowSettingsGate(apply: operation, clear: { [weak provider] reply in
                guard let provider else { reply(false); return }
                provider.setTunnelNetworkSettings(nil) { @Sendable error in reply(error == nil) }
            }, event: { [event] in event("settings_" + $0.rawValue) })
            settings = gate
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let reply: PacketFlowSettingsGate.Reply = { done.resume(with: $0.mapError { $0 as any Error }) }
            if first { gate.apply(completion: reply) } else { gate.replace(operation, completion: reply) }
        }
    }
    func invalidate() {
        epoch.invalidate(); settings?.invalidate()
        finishStart(.failure(.cancelled))
    }
    func stop(completion: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        engine.stop { [self] in
            Task { @MainActor in
                guard let settings else { completion(.success(())); return } // The system was never asked for any.
                settings.remove { completion($0) }
            }
        }
    }
    func discard() { invalidate(); engine.stop {} }
}

/// One OpenVPN run in the extension, with the same rules, start, stop and removal as a
/// WireGuard run. The core reconnects by itself and never tires of it; until it has a new
/// session the routes stay and nothing gets through, so traffic for the VPN does not leave
/// on the open network. Only the app, the server's refusal, a rule that the network makes
/// impossible, or a failure of the core ends the run.
@MainActor
final class ManagedOpenVPNSession: ManagedTunnelSession {
    private let monitor = ManagedUnderlayMonitor()
    private let epoch: FlowEpoch
    private weak var provider: NEPacketTunnelProvider?
    private let input: CheckedManagedOpenVPNInput
    private let event: (String) -> Void
    private let context: PlanContext
    private var backend: OpenVPNPreparedBackend?
    private var controller: ProviderSessionController!
    private(set) var reason: ManagedRunFailure?
    /// Addresses of the server names in the file, as far as they are known.
    private var names: [String: String] = [:]
    /// The ones that the running core was given.
    private var dialed: [String: String] = [:]
    private var run = 0
    /// Counts lost sessions. Settings that were asked for before one do not make it whole again.
    private var losses = 0
    private var next: (epoch: UInt64, value: OpenVPNAssignment)?
    private var plan: OpenVPNPlan?
    private var sites: ManagedSites!
    /// For the names below wildcards; `names` above are the servers.
    private var below: ManagedNames!
    private var moved = false
    private var up = false
    private var started = false
    private var changed = false
    private var following: Task<Void, Never>?
    private var lookup: Task<Void, Never>?

    private init(provider: NEPacketTunnelProvider, input: CheckedManagedOpenVPNInput,
                 received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws {
        epoch = try FlowEpoch(received, provider: provider, scope: input.rules.scope)
        self.provider = provider; self.input = input; self.event = event
        let id = epoch.identity
        context = PlanContext(sessionID: id.session.uuidString, backendID: BackendCapabilities.openVPN.backendID, generation: id.generation, networkEpoch: 1)
        // The start holds the whole conversation with the server, several servers included.
        controller = ProviderSessionController(identity: id, currentIdentity: { [epoch] in epoch.current() },
            timeouts: try .init(load: .seconds(12), start: .seconds(33), stop: .seconds(10)),
            event: { [weak self] in self?.handle($0) })
        below = ManagedNames(input.rules.wildcards, provider) { [weak self] in await self?.followNames() }
        sites = ManagedSites(input.rules.sites, provider, own: below.own) { [weak self] in self?.moved = true; self?.follow() }
    }
    static func make(provider: NEPacketTunnelProvider, input: CheckedManagedOpenVPNInput,
                     received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws -> ManagedOpenVPNSession {
        try ManagedSessionSlot.take { try ManagedOpenVPNSession(provider: provider, input: input, received: received, event: event) }
    }

    func start(completion: @escaping ProviderSessionController.Completion) {
        epoch.authorization.whenEnded { [weak self] in Task { @MainActor in self?.end(nil) } }
        controller.start(load: { [weak self] _, ready in
            Task { @MainActor [weak self] in
                guard let self else { ready(.failure(.invalidState)); return }
                do {
                    try self.monitor.start { [weak self] in self?.changed = true; self?.follow() }
                    _ = try self.monitor.state.get() // Say what is missing before any lookup.
                    if !self.hostnames.isEmpty { self.reason = .serverName }
                    self.names = await self.resolve()
                    guard !self.servers.isEmpty else { throw ManagedRunFailure.serverName }
                    self.reason = nil
                    guard let provider = self.provider, self.epoch.current() != nil else { throw ManagedRunFailure.unavailable }
                    // The core calls from its own thread. One queue keeps the order.
                    let engine = OpenVPNEngine(provider: provider, takes: { [tap = self.below.tap!] in tap.takes($0) }, count: { [epoch] in epoch.authorization.count(sent: $0, received: $1) }) { [weak self] run, signal in
                        DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(run, signal) } }
                    }
                    let backend = OpenVPNPreparedBackend(provider: provider, epoch: self.epoch, engine: engine, event: self.event,
                                                         connect: { [weak self] in self?.changed = false; self?.connect() })
                    self.backend = backend
                    ready(.success(backend))
                } catch {
                    self.reason = error as? ManagedRunFailure ?? .configuration
                    ready(.failure(.configurationRejected))
                }
            }
        }, completion: completion)
    }
    func stop(completion: @escaping ProviderSessionController.Completion) {
        epoch.invalidate(); monitor.stop(); lookup?.cancel(); sites.stop(); below.stop(); ManagedTunnelPaths.end()
        controller.stop(completion: completion)
    }
    /// Also without a changed network: the server has usually given up on a sleeping Mac.
    func woke() { changed = true; follow() }

    // MARK: servers
    private var hostnames: [String] {
        var seen: Set<String> = []
        return Array(input.metadata.servers.filter { $0.isHostname && seen.insert($0.host).inserted }.map(\.host).prefix(16))
    }
    private var servers: [String] {
        var seen: Set<String> = []
        return input.metadata.servers.compactMap { $0.isHostname ? names[$0.host] : $0.host }.filter { seen.insert($0).inserted }
    }
    private func resolve() async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for name in hostnames { group.addTask { (name, await ManagedServerNames.resolve([name])[0]) } }
            var found: [String: String] = [:]
            for await (name, address) in group { found[name] = address }
            return found
        }
    }
    /// The known addresses are tried meanwhile: a server rarely moves, and a lookup may
    /// need the tunnel. A failed lookup changes nothing.
    private func lookAgain() {
        guard !hostnames.isEmpty, lookup == nil else { return }
        lookup = Task { @MainActor [weak self] in
            guard let found = await self?.resolve(), let self, !Task.isCancelled else { return }
            self.lookup = nil
            let merged = self.names.merging(found) { $1 }
            guard merged != self.names, self.epoch.current() != nil else { return }
            self.names = merged
            if !self.up { self.event("server_moved"); self.connect() }
        }
    }

    // MARK: the core
    private func connect() {
        guard let backend, epoch.current() != nil else { return }
        run += 1; next = nil; dialed = names
        let file = input.file
        backend.engine.start(run, .init(profile: file.profile.text(addresses: names), username: file.username, password: file.password,
                                        keyPassword: file.keyPassword, allowsCBC: file.profile.allowsCBC))
    }
    private func receive(_ run: Int, _ signal: OpenVPNSignal) {
        guard run == self.run, epoch.current() != nil else { return }
        switch signal {
        case .assigned(let number, let value):
            // What the server proposed, for the log: numbers only.
            event("assigned routes=\(value.routes) default=\(value.defaultRoute ? 1 : 0) dns=\(value.dns.count) mtu=\(value.mtu) ipv6=\(value.address6 == nil ? 0 : 1) routes6=\(value.routes6.count)")
            epoch.authorization.recordHandshake()
            epoch.authorization.recordServer(input.metadata.servers.firstIndex { ($0.isHostname ? dialed[$0.host] : $0.host) == value.server })
            next = (number, value)
            follow()
        case .reconnecting:
            next = nil; lost()
            event("reconnecting"); lookAgain()
        case .ended(let failure): end(failure)
        }
    }
    private func lost() {
        up = false; losses += 1
        if started { provider?.reasserting = true }
    }

    /// One change at a time, the network before what the server said on it.
    private func follow() {
        guard backend != nil, following == nil else { return }
        following = Task { @MainActor [weak self] in
            while let self, self.epoch.current() != nil {
                if self.changed { self.changed = false; await self.useNetwork() }
                else if let value = self.next { self.next = nil; await self.use(value.value, value.epoch) }
                else if self.moved { self.moved = false; await self.useSites() }
                else { break }
            }
            self?.following = nil
        }
    }
    private func useNetwork() async {
        guard let backend, run > 0 else { return }
        lost(); next = nil
        guard case .success(let network) = monitor.state else {
            event("network_waiting"); backend.engine.pause()
            if let plan { ManagedTunnelPaths.use(nil, plan.filter, plan.draft.listed, provider) }
            return
        }
        event("network_changed")
        // The new local network and the way to the server come first; the session follows.
        if let plan, await !install(plan.assignment, network) { return }
        backend.engine.reconnect()
        lookAgain()
    }
    private func use(_ assignment: OpenVPNAssignment, _ number: UInt64) async {
        guard case .success(let network) = monitor.state, let backend else { return } // The next network asks again.
        let before = losses
        guard await install(assignment, network), losses == before, let plan else { return }
        backend.engine.open(number, plan.gate)
        up = true
        sites.ask(plan.resolvers, again: started)
        if started { provider?.reasserting = false; event("resumed") }
        else { backend.finishStart(.success(())) }
    }
    /// Ends when the system has the routes for the names that were just answered.
    private func followNames() async {
        moved = true; follow()
        while let task = following, epoch.current() != nil { await task.value }
    }
    /// The session goes on; the system only gets other routes.
    private func useSites() async {
        guard up, let old = plan, case .success(let network) = monitor.state else { return } // The next session uses them.
        if await install(old.assignment, network), let plan, plan.needsSettings(after: old) { event("sites_followed") }
    }
    /// False when the run ended here.
    private func install(_ assignment: OpenVPNAssignment, _ network: ManagedUnderlaySnapshot) async -> Bool {
        guard let backend else { return false }
        do {
            func make() throws -> OpenVPNPlan {
                try OpenVPNPlan(assignment, input: input, answers: sites.answers, wild: below.answers, servers: servers, network: network, context: context)
            }
            let value: OpenVPNPlan
            do { value = try make() } catch ManagedRunFailure.siteName where plan == nil {
                // Only websites, and nothing of the VPN to ask: their addresses have to come first.
                sites.ask([]); await sites.settle()
                guard epoch.current() != nil else { return false }
                value = try make()
            }
            if plan.map(value.needsSettings) ?? true {
                do { try await backend.install(value) } catch { throw ManagedRunFailure.settings }
            }
            guard epoch.current() != nil else { return false }
            plan = value
            below.use(value.resolvers, value.filter, mtu: value.mtu)
            ManagedTunnelPaths.use(network, value.filter, value.draft.listed, provider)
            epoch.authorization.recordSites(value.sites)
            return true
        } catch { end(error as? ManagedRunFailure ?? .settings); return false }
    }
    private func end(_ failure: ManagedRunFailure?) {
        if reason == nil, epoch.current() != nil || failure == nil { reason = failure }
        epoch.invalidate(); monitor.stop(); lookup?.cancel(); sites.stop(); below.stop(); ManagedTunnelPaths.end()
        controller.contextChanged()
    }
    private func handle(_ value: ProviderSessionEvent) {
        switch value {
        case .backendReady:
            started = true
            event("connected")
            if !up { provider?.reasserting = true }
        case .failed(let failure):
            if failure == .cleanupUnconfirmed { reason = .cleanup }
            else if reason == nil, failure == .startTimeout {
                if case .failure(let network) = monitor.state { reason = network } else { reason = plan == nil ? .silent : .settings }
            }
            event("failed_" + failure.rawValue + (reason.map { "_\($0)" } ?? ""))
            if started || failure == .cleanupUnconfirmed { provider?.cancelTunnelWithError((reason ?? .unavailable).error) }
        case .backendQuiescent:
            epoch.invalidate(); monitor.stop(); lookup?.cancel(); sites.stop(); below.stop(); ManagedTunnelPaths.end()
            ManagedExtensionRuntime.shared?.finishRun(epoch.identity.session)
            event("backend_quiescent_network_restore_NOT_OBSERVED")
            ManagedSessionSlot.release(self)
        case .systemTeardownObserved:
            event("independent_system_teardown_observed")
        }
    }
}
