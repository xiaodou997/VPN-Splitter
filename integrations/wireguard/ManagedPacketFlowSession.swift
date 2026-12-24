// SPDX-License-Identifier: MIT
import Foundation
@preconcurrency import NetworkExtension
import PolicyCore
import ManagedSettings
import ManagedSettingsApple
import ProviderConfiguration
import ProviderSession
import WireGuardKit

/// One live run bound to the authenticated connection of the app that asked for it.
private final class FlowEpoch: @unchecked Sendable {
    let identity: ProviderSessionIdentity
    let authorization: ManagedRunAuthorization
    private let lock = NSLock()
    private var valid = true
    init(identity: ProviderSessionIdentity, authorization: ManagedRunAuthorization) {
        self.identity = identity; self.authorization = authorization
    }
    func current() -> ProviderSessionIdentity? {
        lock.lock(); let permitted = valid; lock.unlock()
        return permitted && authorization.isCurrent() ? identity : nil
    }
    func invalidate() { lock.lock(); valid = false; lock.unlock(); authorization.invalidate() }
}

/// Owns the actual WG-INT-09 backend. All potentially blocking C/Go work is confined
/// to this worker; stop is queued only after start settles. No actor blocks on Go.
private final class FlowEngineWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vpnsplitter.flow-engine")
    private weak var provider: NEPacketTunnelProvider?
    private var backend: SplitterPacketFlowBackend?
    let mtu: Int
    private let epoch: FlowEpoch
    private let failure: @Sendable () -> Void
    init(provider: NEPacketTunnelProvider, mtu: Int, epoch: FlowEpoch, failure: @escaping @Sendable () -> Void) {
        self.provider = provider; self.mtu = mtu; self.epoch = epoch; self.failure = failure
    }
    /// The box moves a configuration nobody else keeps to this queue.
    struct Configuration: @unchecked Sendable { let value: TunnelConfiguration }

    func start(_ configuration: Configuration, _ reply: @escaping @Sendable (Result<Void, ProviderSessionFailure>) -> Void) {
        queue.async { [self] in
            guard let provider, epoch.current() != nil else { reply(.failure(.staleIdentity)); return }
            do {
                backend = try SplitterPacketFlowBackend.start(provider: provider, configuration: configuration.value,
                    mtu: mtu, isCurrent: { [epoch] in epoch.current() != nil }, failure: { [failure] _ in failure() })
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

/// What one network needs: the engine's configuration and the system settings.
@MainActor
private struct FlowPlan {
    let network: ManagedUnderlaySnapshot
    let servers: [String?]
    let configuration: FlowEngineWorker.Configuration
    let draft: ManagedSettingsDraft
    let mtu: Int

    init(_ native: ManagedWireGuardNativeInput, input: CheckedManagedWireGuardInput, servers: [String?], network: ManagedUnderlaySnapshot,
         limit: Int?, context: PlanContext) throws {
        guard zip(native.serverNames, servers).allSatisfy({ $0 == nil || $1 != nil }) else { throw ManagedRunFailure.serverName }
        self.network = network; self.servers = servers
        // The engine's buffers keep the size of the first network.
        mtu = min(try network.resolvedMTU(input.metadata.mtu), limit ?? .max)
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
            // Only a connection that carries everything uses the file's resolvers. One that
            // is reached directly on this network cannot be used through the tunnel.
            let outside = direct.map(\.cidr) + native.policy.rules.compactMap { rule in
                if rule.action == .direct, case .ipv4(let cidr) = rule.match { cidr } else { nil }
            }
            let resolvers = native.policy.defaultAction == .direct ? [] : input.part.dnsServers.filter { text in
                (try? IPv4Address(text)).map { address in !outside.contains { $0.contains(address) } } ?? false
            }
            let source = WireGuardPlanSource(addresses: value.interface.addresses.map(\.stringRepresentation),
                dnsServers: resolvers, searchDomains: [], mtu: mtu,
                peers: value.peers.map { .init(endpoint: $0.endpoint?.stringRepresentation, allowedIPs: $0.allowedIPs.map(\.stringRepresentation)) })
            draft = try PreparedWireGuardPlan.prepare(source: source, policy: ManagedWireGuardInput.keepingDirect(native.policy, direct),
                context: context, underlay: underlay, dnsSelection: resolvers.isEmpty ? .keepSystemExplicitly : .useConfigurationAsDefault).settings
        } catch let error as PolicyCompilationError {
            throw error.diagnostics.contains { $0.code == .infrastructureConflict } ? ManagedRunFailure.ruleConflict : .configuration
        } catch { throw ManagedRunFailure.configuration }
    }
    func needsSettings(after old: FlowPlan) -> Bool {
        mtu != old.mtu || draft.includedRoutes != old.draft.includedRoutes || draft.excludedRoutes != old.draft.excludedRoutes ||
            draft.input.dns != old.draft.input.dns || draft.input.endpoints.first != old.draft.input.endpoints.first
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
    init(provider: NEPacketTunnelProvider, plan: FlowPlan, epoch: FlowEpoch,
         event: @escaping (String) -> Void, failed: @escaping @Sendable () -> Void) throws {
        identity = epoch.identity; self.epoch = epoch; self.provider = provider; configuration = plan.configuration
        worker = FlowEngineWorker(provider: provider, mtu: plan.mtu, epoch: epoch, failure: failed)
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
/// the engine new sockets, and new routes where the network needs them. Without a usable
/// network it waits. Only the app, a rule that the network makes impossible, or an engine
/// failure ends it. Success means settings and engine are up, NOT a handshake.
@MainActor
final class ManagedPacketFlowSession {
    private static var retained: ManagedPacketFlowSession?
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
    private var controller: ProviderSessionController!
    /// The most specific reason seen, for the error the system hands to the app.
    private(set) var reason: ManagedRunFailure?

    private init(provider: NEPacketTunnelProvider, input: CheckedManagedWireGuardInput,
                 received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws {
        guard received.purpose == .run, let authorization = received.authorization, authorization.isCurrent() else {
            throw ManagedRunFailure.unavailable
        }
        // The system, not the app, says whether it separates programs or addresses here.
        guard provider.routingMethod == (input.scope == .applications ? .sourceApplication : .destinationIP) else {
            throw ManagedRunFailure.routing
        }
        self.provider = provider; self.input = input; self.event = event
        let p = received.request.profile
        let id = ProviderSessionIdentity(provider: UUID(), session: received.request.attemptID,
            profile: p.profileID, credential: p.credentialID, ownershipNonce: p.policyRevision,
            generation: p.generation, networkEpoch: 1)
        epoch = FlowEpoch(identity: id, authorization: authorization)
        context = PlanContext(sessionID: id.session.uuidString, backendID: "wireguard", generation: id.generation, networkEpoch: 1)
        controller = ProviderSessionController(identity: id, currentIdentity: { [epoch] in epoch.current() },
            timeouts: try .init(load: .seconds(20), start: .seconds(15), stop: .seconds(10)),
            event: { [weak self] in self?.handle($0) })
    }
    static func make(provider: NEPacketTunnelProvider, input: CheckedManagedWireGuardInput,
                     received: ManagedReceivedConfiguration, event: @escaping (String) -> Void) throws -> ManagedPacketFlowSession {
        guard retained == nil else { throw ManagedRunFailure.unavailable }
        let session = try ManagedPacketFlowSession(provider: provider, input: input, received: received, event: event)
        retained = session // Retain pending native callbacks and block replacement on uncertainty.
        return session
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
                    let plan = try FlowPlan(native, input: self.input, servers: servers,
                                            network: self.monitor.state.get(), limit: nil, context: self.context)
                    guard let provider = self.provider, self.epoch.current() != nil else { throw ManagedRunFailure.unavailable }
                    let backend = try FlowPreparedBackend(provider: provider, plan: plan, epoch: self.epoch, event: self.event,
                        failed: { [weak self] in Task { @MainActor in self?.end(.engine) } })
                    self.plan = plan; self.backend = backend
                    ready(.success(backend))
                } catch {
                    self.reason = error as? ManagedRunFailure ?? .configuration
                    ready(.failure(.configurationRejected))
                }
            }
        }, completion: completion)
    }
    func stop(completion: @escaping ProviderSessionController.Completion) {
        epoch.invalidate(); monitor.stop(); lookup?.cancel()
        controller.stop(completion: completion)
    }
    /// Also without a changed network: the sockets and the server's view are old.
    func woke() { changed = true; follow() }

    /// One change at a time. A later one waits for the settings, never for a lookup.
    private func follow() {
        guard started, following == nil else { return }
        following = Task { @MainActor [weak self] in
            while let self, self.epoch.current() != nil, self.changed || self.found != nil {
                if self.changed { self.changed = false; await self.useNetwork() }
                else if let servers = self.found { self.found = nil; await self.useServers(servers) }
            }
            self?.following = nil
        }
    }
    private func useNetwork() async {
        guard let provider, let native, let old = plan else { return }
        guard case .success(let network) = monitor.state else {
            event("network_waiting"); provider.reasserting = true
            return
        }
        event("network_changed"); lookup?.cancel(); found = nil
        // The known addresses first: a server rarely moves, and a lookup may need the tunnel.
        await use(native, servers: old.servers, network: network)
        guard epoch.current() != nil else { return }
        event("network_followed")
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
    private func use(_ native: ManagedWireGuardNativeInput, servers: [String?], network: ManagedUnderlaySnapshot) async {
        guard let provider, let backend, let old = plan else { return }
        do {
            let next = try FlowPlan(native, input: input, servers: servers, network: network, limit: backend.worker.mtu, context: context)
            if next.needsSettings(after: old) {
                provider.reasserting = true
                do { try await backend.replace(with: next) } catch { throw ManagedRunFailure.settings }
            }
            guard epoch.current() != nil else { return }
            plan = next
            backend.worker.refresh(next.configuration)
            provider.reasserting = false
        } catch { end(error as? ManagedRunFailure ?? .settings) }
    }
    private func end(_ failure: ManagedRunFailure?) {
        if reason == nil { reason = failure }
        epoch.invalidate(); monitor.stop(); lookup?.cancel()
        controller.contextChanged()
    }
    private func handle(_ value: ProviderSessionEvent) {
        switch value {
        case .backendReady:
            started = true
            event("engine_ready_handshake_unverified")
            // The network may have changed between the plan and this moment.
            if let plan, monitor.state != .success(plan.network) { changed = true }
            follow()
        case .failed(let failure):
            event("failed_" + failure.rawValue + (reason.map { "_\($0)" } ?? ""))
            if failure == .cleanupUnconfirmed { reason = .cleanup }
            else if reason == nil, failure == .startTimeout || failure == .backendStart {
                reason = backend?.settingsApplied == true ? .engine : .settings
            }
            if started || failure == .cleanupUnconfirmed { provider?.cancelTunnelWithError((reason ?? .unavailable).error) }
        case .backendQuiescent:
            epoch.invalidate(); monitor.stop()
            ManagedExtensionRuntime.shared?.finishRun(epoch.identity.session)
            event("backend_quiescent_network_restore_NOT_OBSERVED")
            if Self.retained === self { Self.retained = nil }
        case .systemTeardownObserved:
            // No caller fabricates this event from a stop callback or nil-settings ACK.
            event("independent_system_teardown_observed")
        }
    }
}
