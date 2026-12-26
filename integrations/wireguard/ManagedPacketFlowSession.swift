// SPDX-License-Identifier: MIT
import Foundation
@preconcurrency import NetworkExtension
import PolicyCore
import ManagedSettings
import ManagedSettingsApple
import ProviderConfiguration
import ProviderSession
import WireGuardKit

/// Owns the actual WG-INT-09 backend. All potentially blocking C/Go work is confined
/// to this worker; stop is queued only after start settles. No actor blocks on Go.
private final class FlowEngineWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vpnsplitter.flow-engine")
    private weak var provider: NEPacketTunnelProvider?
    private var backend: SplitterPacketFlowBackend?
    let mtu: Int
    private let gate: ManagedIPv6Gate
    private let tap: ManagedNameTap
    private let epoch: FlowEpoch
    private let failure: @Sendable () -> Void
    init(provider: NEPacketTunnelProvider, plan: FlowPlan, tap: ManagedNameTap, epoch: FlowEpoch, failure: @escaping @Sendable () -> Void) {
        self.provider = provider; mtu = plan.mtu; gate = plan.gate; self.tap = tap; self.epoch = epoch; self.failure = failure
    }
    /// The box moves a configuration nobody else keeps to this queue.
    struct Configuration: @unchecked Sendable { let value: TunnelConfiguration }

    func start(_ configuration: Configuration, _ reply: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        queue.async { [self] in
            guard let provider, epoch.current() != nil else { reply(.failure(.staleIdentity)); return }
            do {
                backend = try SplitterPacketFlowBackend.start(provider: provider, configuration: configuration.value,
                    mtu: mtu, isCurrent: { [epoch] in epoch.current() != nil }, refuse: { [gate, tap] packet in
                        packet.first.map { $0 >> 4 } == 4 ? tap.takes(packet) ? Data() : nil : gate.refusal(packet)
                    },
                    count: { [epoch] in epoch.authorization.count(sent: $0, received: $1) }, failure: { [failure] _ in failure() })
                reply(.success(()))
                watchHandshake(0)
            } catch { reply(.failure(.backendStart)) }
        }
    }
    /// The network changed: new sockets, current server addresses and a new handshake.
    func refresh(_ configuration: Configuration) {
        queue.async { [self] in
            guard epoch.current() != nil else { return }
            backend?.refresh(configuration.value)
        }
    }
    private func watchHandshake(_ round: Int) {
        queue.asyncAfter(deadline: .now() + (round < 15 ? 2 : 10)) { [weak self] in
            guard let self, self.epoch.current() != nil, let backend = self.backend else { return }
            if backend.hasHandshake() { self.epoch.authorization.recordHandshake() }
            else { self.watchHandshake(round + 1) }
        }
    }
    func stop(_ reply: @escaping @Sendable () -> Void) {
        queue.async { [self] in backend?.stop(); backend = nil; reply() }
    }
}

/// What one network needs: the engine's configuration and the system settings. The settings
/// also follow the addresses of the websites in the list.
@MainActor
private struct FlowPlan {
    let network: ManagedUnderlaySnapshot
    let servers: [String?]
    let configuration: FlowEngineWorker.Configuration
    let draft: ManagedSettingsDraft
    let resolvers: [PolicyCore.IPv4Address]
    let sites: [ManagedSiteState]
    let gate: ManagedIPv6Gate
    let filter: ManagedTrafficRules.Filter
    let mtu: Int

    init(_ native: ManagedWireGuardNativeInput, input: CheckedManagedWireGuardInput, answers: ManagedSiteAnswers, wild: ManagedWildcardAnswers, servers: [String?], network: ManagedUnderlaySnapshot,
         limit: Int?, context: PlanContext) throws {
        guard zip(native.serverNames, servers).allSatisfy({ $0 == nil || $1 != nil }) else { throw ManagedRunFailure.serverName }
        self.network = network; self.servers = servers
        // The engine's buffers keep the size of the first network.
        mtu = min(try network.resolvedMTU(input.metadata.mtu), limit ?? .max)
        gate = ManagedIPv6Gate(mtu < minimumIPv6MTU ? [] : input.part.ranges6)
        let value: TunnelConfiguration
        do { value = try native.makeConfiguration(servers: servers) } catch { throw ManagedRunFailure.configuration }
        value.interface.mtu = UInt16(clamping: mtu)
        configuration = .init(value: value)
        do {
            let underlay = try network.constraints(context: context)
            var direct = underlay.infrastructure
            direct += try value.interface.addresses.enumerated().map {
                .init(id: "own-\($0)", role: .localAddress, cidr: try IPv4CIDR("\($1.address)/32"))
            }
            for (index, endpoint) in value.peers.compactMap(\.endpoint).enumerated() {
                guard case .ipv4(let address) = endpoint.host else { throw ManagedRunFailure.configuration }
                direct.append(.init(id: "server-\(index)", role: .vpnEndpoint, cidr: try IPv4CIDR("\(address)/32")))
            }
            let rules = native.rules, outside = direct.map(\.cidr)
            let accepted = value.peers.map { $0.allowedIPs.map(\.stringRepresentation).filter { !$0.contains(":") } }
            let ranges = try accepted.joined().map { try IPv4CIDR($0) }
            resolvers = rules.resolvers(input.part.dnsServers, direct: outside, ranges: ranges)
            filter = rules.filter(direct: outside, resolvers: resolvers, ranges: ranges)
            let (policy, sites6, sites) = rules.resolved(answers, wild: wild, filter: filter, ranges6: gate.ranges)
            self.sites = sites
            guard rules.suffices(policy, resolvers: resolvers) else { throw ManagedRunFailure.siteName }
            let source = WireGuardPlanSource(addresses: value.interface.addresses.map(\.stringRepresentation),
                dnsServers: resolvers.map(\.description), searchDomains: [], mtu: mtu,
                peers: zip(value.peers, accepted).map { .init(endpoint: $0.endpoint?.stringRepresentation, allowedIPs: $1) },
                ipv6: TunnelIPv6(defaultAction: policy.defaultAction, sites: sites6, assigned: input.part.addresses6, mtu: mtu))
            draft = try PreparedWireGuardPlan.prepare(source: source, policy: ManagedWireGuardInput.keepingDirect(policy, direct),
                context: context, underlay: underlay, dnsSelection: resolvers.isEmpty ? rules.wildcards.isEmpty ? .keepSystemExplicitly : .answerHere(rules.wildcards) :
                    policy.defaultAction == .vpn ? .useConfigurationAsDefault : .useConfigurationFor(rules.domains), standsAlone: rules.standsAlone).settings
        } catch let error as ManagedRunFailure { throw error } catch let error as PolicyCompilationError {
            throw error.diagnostics.contains { $0.code == .infrastructureConflict } ? ManagedRunFailure.ruleConflict : .configuration
        } catch { throw ManagedRunFailure.configuration }
    }
    func needsSettings(after old: FlowPlan) -> Bool {
        mtu != old.mtu || draft.includedRoutes != old.draft.includedRoutes || draft.excludedRoutes != old.draft.excludedRoutes ||
            draft.input.dns != old.draft.input.dns || draft.input.ipv6 != old.draft.input.ipv6 || draft.input.endpoints.first != old.draft.input.endpoints.first
    }
}

@MainActor
private final class FlowPreparedBackend: PreparedProviderBackend {
    let identity: ProviderSessionIdentity
    let epoch: FlowEpoch
    let settings: PacketFlowSettingsGate
    let worker: FlowEngineWorker
    private(set) var settingsApplied = false
    private let configuration: FlowEngineWorker.Configuration
    private weak var provider: NEPacketTunnelProvider?
    init(provider: NEPacketTunnelProvider, plan: FlowPlan, tap: ManagedNameTap, epoch: FlowEpoch,
         event: @escaping (String) -> Void, failed: @escaping @Sendable () -> Void) throws {
        identity = epoch.identity; self.epoch = epoch; self.provider = provider; configuration = plan.configuration
        worker = FlowEngineWorker(provider: provider, plan: plan, tap: tap, epoch: epoch, failure: failed)
        settings = try PacketFlowSettingsGate(apply: Self.applying(plan, provider, epoch), clear: { [weak provider] reply in
            guard let provider else { reply(false); return }
            provider.setTunnelNetworkSettings(nil) { @Sendable error in reply(error == nil) }
        }, event: { event("settings_" + $0.rawValue) })
    }
    private static func applying(_ plan: FlowPlan, _ provider: NEPacketTunnelProvider, _ epoch: FlowEpoch) throws -> PacketFlowSettingsGate.Operation {
        let object = try PacketTunnelSettingsFactory.makeForInspection(plan.draft, current: plan.draft.input)
        return { [weak provider] reply in
            guard epoch.current() != nil, let provider else { reply(false); return }
            // The system calls back on a queue of its own, not on the main actor.
            provider.setTunnelNetworkSettings(object) { @Sendable error in reply(error == nil) }
        }
    }
    func start(completion: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        settings.apply { [self] result in
            guard case .success = result else { completion(result); return }
            settingsApplied = true
            guard epoch.current() == identity else { completion(.failure(.staleIdentity)); return }
            worker.start(configuration, completion)
        }
    }
    func replace(with plan: FlowPlan) async throws {
        guard let provider else { throw ManagedRunFailure.settings }
        let operation = try Self.applying(plan, provider, epoch)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            settings.replace(operation) { done.resume(with: $0.mapError { $0 as any Error }) }
        }
    }
    func invalidate() { epoch.invalidate(); settings.invalidate() }
    func stop(completion: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        worker.stop { [self] in Task { @MainActor in settings.remove { completion($0) } } }
    }
    func discard() { invalidate() } // A never-started worker has not opened sockets or read packets.
}

/// One WireGuard run in the extension. Start and stop go through the tested controller.
/// In between the run follows the Mac: another Wi-Fi, a cable, sleep and waking up give
/// the engine new sockets, and new routes where the network needs them. A website that moved
/// only changes the routes. Without a usable network it waits. Only the app, a rule that the
/// network makes impossible, or an engine failure ends it. Success means settings and engine
/// are up, NOT a handshake.
@MainActor
final class ManagedPacketFlowSession: ManagedTunnelSession {
    private let monitor = ManagedUnderlayMonitor()
    private let epoch: FlowEpoch
    private weak var provider: NEPacketTunnelProvider?
    private let input: CheckedManagedWireGuardInput
    private let event: (String) -> Void
    private let context: PlanContext
    private var native: ManagedWireGuardNativeInput?
    private var plan: FlowPlan?
    private var backend: FlowPreparedBackend?
    private var started = false
    private var following: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private var changed = false
    private var found: [String?]?
    private var sites: ManagedSites!
    private var names: ManagedNames!
    private var moved = false
    private var controller: ProviderSessionController!
    private(set) var reason: ManagedRunFailure?

    private init(provider: NEPacketTunnelProvider, input: CheckedManagedWireGuardInput,
                 received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws {
        epoch = try FlowEpoch(received, provider: provider, scope: input.rules.scope)
        self.provider = provider; self.input = input; self.event = event
        let id = epoch.identity
        context = PlanContext(sessionID: id.session.uuidString, backendID: "wireguard", generation: id.generation, networkEpoch: 1)
        controller = ProviderSessionController(identity: id, currentIdentity: { [epoch] in epoch.current() },
            timeouts: try .init(load: .seconds(20), start: .seconds(15), stop: .seconds(10)),
            event: { [weak self] in self?.handle($0) })
        names = ManagedNames(input.rules.wildcards, provider) { [weak self] in await self?.followNames() }
        sites = ManagedSites(input.rules.sites, provider, own: names.own) { [weak self] in self?.moved = true; self?.follow() }
    }
    static func make(provider: NEPacketTunnelProvider, input: CheckedManagedWireGuardInput,
                     received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws -> ManagedPacketFlowSession {
        try ManagedSessionSlot.take { try ManagedPacketFlowSession(provider: provider, input: input, received: received, event: event) }
    }
    func start(completion: @escaping ProviderSessionController.Completion) {
        epoch.authorization.whenEnded { [weak self] in Task { @MainActor in self?.end(nil) } }
        controller.start(load: { [weak self] _, ready in
            Task { @MainActor [weak self] in
                guard let self else { ready(.failure(.invalidState)); return }
                do {
                    try self.monitor.start { [weak self] in self?.changed = true; self?.follow() }
                    let native: ManagedWireGuardNativeInput
                    do { native = try ManagedWireGuardNativeInput(self.input) } catch { throw ManagedRunFailure.configuration }
                    self.native = native
                    _ = try self.monitor.state.get() // Say what is missing before any lookup.
                    if native.serverNames.contains(where: { $0 != nil }) { self.reason = .serverName }
                    let servers = await ManagedServerNames.resolve(native.serverNames)
                    self.reason = nil
                    let plan = try await self.first(native, servers)
                    guard let provider = self.provider, self.epoch.current() != nil else { throw ManagedRunFailure.unavailable }
                    let backend = try FlowPreparedBackend(provider: provider, plan: plan, tap: self.names.tap, epoch: self.epoch, event: self.event,
                        failed: { [weak self] in Task { @MainActor in self?.end(.engine) } })
                    self.plan = plan; self.backend = backend
                    self.names.use(plan.resolvers, plan.filter, mtu: plan.mtu)
                    ready(.success(backend))
                } catch {
                    self.reason = error as? ManagedRunFailure ?? .configuration
                    ready(.failure(.configurationRejected))
                }
            }
        }, completion: completion)
    }
    private func first(_ native: ManagedWireGuardNativeInput, _ servers: [String?]) async throws -> FlowPlan {
        func plan() throws -> FlowPlan {
            try FlowPlan(native, input: input, answers: sites.answers, wild: names.answers, servers: servers, network: monitor.state.get(), limit: nil, context: context)
        }
        do { return try plan() } catch ManagedRunFailure.siteName {
            // Only websites, and nothing of the VPN to ask: their addresses have to come first.
            reason = .siteName
            sites.ask([]); await sites.settle()
            reason = nil
            return try plan()
        }
    }
    func stop(completion: @escaping ProviderSessionController.Completion) {
        epoch.invalidate(); monitor.stop(); lookup?.cancel(); sites.stop(); names.stop(); ManagedTunnelPaths.end()
        controller.stop(completion: completion)
    }
    /// Also without a changed network: the sockets and the server's view are old.
    func woke() { changed = true; follow() }

    /// One change at a time. A later one waits for the settings, never for a lookup.
    private func follow() {
        guard started, following == nil else { return }
        following = Task { @MainActor [weak self] in
            while let self, self.epoch.current() != nil, self.changed || self.found != nil || self.moved {
                if self.changed { self.changed = false; await self.useNetwork() }
                else if let servers = self.found { self.found = nil; await self.useServers(servers) }
                else { self.moved = false; await self.useSites() }
            }
            self?.following = nil
        }
    }
    /// Ends when the system has the routes for the names that were just answered.
    private func followNames() async {
        moved = true; follow()
        while let task = following, epoch.current() != nil { await task.value }
    }
    private func useNetwork() async {
        guard let provider, let native, let old = plan else { return }
        guard case .success(let network) = monitor.state else {
            event("network_waiting"); provider.reasserting = true
            ManagedTunnelPaths.use(nil, old.filter, old.draft.listed, provider)
            return
        }
        event("network_changed"); lookup?.cancel(); found = nil
        // The known addresses first: a server rarely moves, and a lookup may need the tunnel.
        await use(native, servers: old.servers, network: network)
        guard epoch.current() != nil else { return }
        event("network_followed")
        sites.ask(plan?.resolvers ?? [], again: true)
        guard native.serverNames.contains(where: { $0 != nil }) else { return }
        lookup = Task { @MainActor [weak self] in
            let servers = await ManagedServerNames.resolve(native.serverNames)
            guard !Task.isCancelled, let self, let current = self.plan?.servers else { return }
            // A failed lookup keeps the previous address, which usually still works.
            let next = zip(servers, current).map { $0 ?? $1 }
            if next != current { self.found = next; self.follow() }
        }
    }
    private func useServers(_ servers: [String?]) async {
        guard let native, let network = plan?.network else { return }
        await use(native, servers: servers, network: network)
        event("server_moved")
    }
    /// The engine and its connections go on; the system only gets other routes.
    private func useSites() async {
        guard let native, let old = plan, monitor.state == .success(old.network) else { return } // The next network uses them.
        await use(native, servers: old.servers, network: old.network, refresh: false)
    }
    private func use(_ native: ManagedWireGuardNativeInput, servers: [String?], network: ManagedUnderlaySnapshot, refresh: Bool = true) async {
        guard let provider, let backend, let old = plan else { return }
        do {
            let next = try FlowPlan(native, input: input, answers: sites.answers, wild: names.answers, servers: servers, network: network, limit: backend.worker.mtu, context: context)
            if next.needsSettings(after: old) {
                if refresh { provider.reasserting = true }
                do { try await backend.replace(with: next) } catch { throw ManagedRunFailure.settings }
                if !refresh { event("sites_followed") }
            }
            guard epoch.current() != nil else { return }
            plan = next
            names.use(next.resolvers, next.filter, mtu: next.mtu)
            ManagedTunnelPaths.use(next.network, next.filter, next.draft.listed, provider)
            epoch.authorization.recordSites(next.sites)
            guard refresh else { return }
            backend.worker.refresh(next.configuration)
            provider.reasserting = false
        } catch { end(error as? ManagedRunFailure ?? .settings) }
    }
    private func end(_ failure: ManagedRunFailure?) {
        if reason == nil { reason = failure }
        epoch.invalidate(); monitor.stop(); lookup?.cancel(); sites.stop(); names.stop(); ManagedTunnelPaths.end()
        controller.contextChanged()
    }
    private func handle(_ value: ProviderSessionEvent) {
        switch value {
        case .backendReady:
            started = true
            event("engine_ready_handshake_unverified")
            // The network may have changed between the plan and this moment.
            if let plan {
                if monitor.state != .success(plan.network) { changed = true }
                epoch.authorization.recordSites(plan.sites)
                sites.ask(plan.resolvers)
                ManagedTunnelPaths.use(plan.network, plan.filter, plan.draft.listed, provider)
            }
            follow()
        case .failed(let failure):
            event("failed_" + failure.rawValue + (reason.map { "_\($0)" } ?? ""))
            if failure == .cleanupUnconfirmed { reason = .cleanup }
            else if reason == nil, failure == .startTimeout || failure == .backendStart {
                reason = backend?.settingsApplied == true ? .engine : .settings
            }
            if started || failure == .cleanupUnconfirmed { provider?.cancelTunnelWithError((reason ?? .unavailable).error) }
        case .backendQuiescent:
            epoch.invalidate(); monitor.stop(); sites.stop(); names.stop(); ManagedTunnelPaths.end()
            ManagedExtensionRuntime.shared?.finishRun(epoch.identity.session)
            event("backend_quiescent_network_restore_NOT_OBSERVED")
            ManagedSessionSlot.release(self)
        case .systemTeardownObserved:
            // No caller fabricates this event from a stop callback or nil-settings ACK.
            event("independent_system_teardown_observed")
        }
    }
}
