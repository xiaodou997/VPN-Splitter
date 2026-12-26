// SPDX-License-Identifier: MIT
#if os(macOS)
@preconcurrency import Foundation
@preconcurrency import NetworkExtension
import Darwin

// Foundation hands these objects to a callback; they are moved in this box to
// MainActor and used only there. They are not concurrently exposed to UI/other tasks.
private struct ManagedManagerResult: @unchecked Sendable {
    let values: [NETunnelProviderManager]
}

@MainActor
private final class ManagedSystemPreferences: ManagedPreferenceStore {
    let providerID: String
    let ownerUID: UInt32
    private var cached: NETunnelProviderManager?
    private var cachedHandle: ManagedCredentialHandle?
    private var pendingWrite: UUID?
    private var submitted: NETunnelProviderManager?
    private var following: (any NSObjectProtocol)?
    /// The programs of the next published configuration. Empty: addresses decide.
    var applications: [ManagedApplicationRule] = []
    init(providerID: String, ownerUID: UInt32) { self.providerID = providerID; self.ownerUID = ownerUID }

    private func manager() async throws -> NETunnelProviderManager? {
        let own = try await managers()
        guard own.count <= 1 else { throw ManagedTransferError.selectionChanged }
        return own.first
    }
    /// The system lists the configurations of this app only.
    private func managers() async throws -> [NETunnelProviderManager] {
        guard pendingWrite == nil else { throw ManagedTransferError.publicationUnconfirmed }
        let result: ManagedManagerResult = try await withCheckedThrowingContinuation { continuation in
            let reply = ManagedReply<ManagedManagerResult>(continuation)
            NETunnelProviderManager.loadAllFromPreferences { @Sendable managers, error in
                let value = ManagedManagerResult(values: managers ?? [])
                let failed = error != nil || managers == nil
                Task { @MainActor in
                    reply.finish(failed ? .failure(ManagedTransferError.unavailable) : .success(value))
                }
            }
        }
        guard pendingWrite == nil else { throw ManagedTransferError.publicationUnconfirmed }
        return result.values.filter {
            // The application split has a configuration of its own for the same extension.
            guard let p = $0.protocolConfiguration as? NETunnelProviderProtocol else { return false }
            return p.providerBundleIdentifier == providerID && !ManagedLaunchContract.isApplicationSplit(p.providerConfiguration)
        }
    }
    func observe() async throws -> ManagedTunnelState {
        guard let current = try await manager() else { return .idle }
        switch current.connection.status {
        case .disconnected: return .idle
        case .connected: return .connected
        case .connecting: return .connecting
        case .reasserting: return .waiting
        case .disconnecting: return .stopping
        default: throw ManagedTransferError.unavailable
        }
    }
    func read() async throws -> ManagedCredentialHandle? {
        guard let manager = try await manager() else { cached = nil; cachedHandle = nil; return nil }
        // Another VPN app can switch ours off in the system. enable() turns it on again.
        guard terminal(manager), !manager.isOnDemandEnabled, (manager.onDemandRules ?? []).isEmpty,
              let p = manager.protocolConfiguration as? NETunnelProviderProtocol,
              p.username == String(ownerUID), !p.includeAllNetworks, !p.enforceRoutes,
              // An old smoke/foreign profile is rejected, not overwritten or silently adopted.
              let (profile, reference) = try? ManagedLaunchContract.saved(p.providerConfiguration, passwordReference: p.passwordReference)
        else { throw ManagedTransferError.selectionChanged }
        let handle = try ManagedCredentialHandle(profile: profile, ownerUID: ownerUID, persistentReference: reference)
        cached = manager; cachedHandle = handle
        return handle
    }
    /// How the system chooses the traffic is fixed when a configuration is made.
    private var routing: NETunnelProviderRoutingMethod { applications.isEmpty ? .destinationIP : .sourceApplication }
    var routesLikeSelected: Bool {
        guard let cached, cached.routingMethod == routing else { return false }
        guard !applications.isEmpty else { return true }
        let saved = cached.appRules.compactMap(ManagedApplicationRule.init)
        return saved.count == cached.appRules.count && Set(saved) == Set(applications)
    }
    func publish(_ new: ManagedCredentialHandle, replacing old: ManagedCredentialHandle?) async throws {
        guard new.ownerUID == ownerUID, try await read() == old else { throw ManagedTransferError.selectionChanged }
        if let other = cached, other.routingMethod != routing {
            // One configuration at a time. A refused replacement leaves none, and the next save makes it.
            guard terminal(other) else { throw ManagedTransferError.busy }
            cached = nil; cachedHandle = nil
            try await write { other.removeFromPreferences(completionHandler: $0) }
        }
        let manager = cached ?? (applications.isEmpty ? NETunnelProviderManager() : NETunnelProviderManager.forPerAppVPN())
        guard terminal(manager), manager.routingMethod == routing else { throw ManagedTransferError.busy }
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = providerID
        configuration.username = String(ownerUID) // Public owner binding, NOT an authentication claim.
        configuration.serverAddress = new.profile.kind.name // Shown by the system only. The server comes with the delivered configuration.
        configuration.providerConfiguration = ManagedLaunchContract.providerConfiguration(for: new.profile, reference: new.persistentReference)
        configuration.passwordReference = new.profile.kind == .wireGuard ? new.persistentReference : nil
        configuration.includeAllNetworks = false; configuration.enforceRoutes = false
        manager.protocolConfiguration = configuration
        manager.localizedDescription = "VPN Splitter"
        manager.isEnabled = true; manager.isOnDemandEnabled = false; manager.onDemandRules = []
        if !applications.isEmpty { manager.appRules = applications.map(\.native) }
        try await write(manager)
    }
    /// Every configuration for this extension except the one of the application split, also
    /// one of an older version or another user: the extension goes away for the whole Mac.
    func remove() async throws {
        let own = try await managers()
        guard own.allSatisfy(terminal) else { throw ManagedTransferError.busy }
        cached = nil; cachedHandle = nil; submitted = nil
        for manager in own { try await write { manager.removeFromPreferences(completionHandler: $0) } }
        guard try await managers().isEmpty else { throw ManagedTransferError.publicationUnconfirmed }
    }
    /// Nothing is written while the configuration is still switched on.
    func enable(_ handle: ManagedCredentialHandle) async throws {
        guard try await read() == handle, let manager = cached else { throw ManagedTransferError.selectionChanged }
        guard !manager.isEnabled else { return }
        manager.isEnabled = true
        try await write(manager)
    }
    /// A configuration for programs may keep holding them back from the network while its
    /// tunnel is down. Switched off, it cannot.
    func releaseApplications() async throws {
        guard let manager = try await manager(), manager.routingMethod == .sourceApplication, manager.isEnabled else { return }
        manager.isEnabled = false
        try await write(manager)
    }
    private func write(_ manager: NETunnelProviderManager) async throws {
        try await write { manager.saveToPreferences(completionHandler: $0) }
    }
    private func write(_ change: (@escaping @Sendable ((any Error)?) -> Void) -> Void) async throws {
        let write = UUID(); pendingWrite = write
        // A timeout leaves pendingWrite set until the real callback settles. No read,
        // retry, or deletion can race a known in-flight system preference write.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let reply = ManagedReply<Void>(continuation)
            change { [weak self] error in
                let failed = error != nil
                Task { @MainActor in
                    if self?.pendingWrite == write { self?.pendingWrite = nil }
                    reply.finish(failed ? .failure(ManagedTransferError.publicationUnconfirmed) : .success(()))
                }
            }
        }
    }
    func submit(_ grant: ManagedDeliveryAuthorization) throws {
        guard pendingWrite == nil, cachedHandle == grant.handle, let manager = cached,
              terminal(manager), !manager.isOnDemandEnabled, (manager.onDemandRules ?? []).isEmpty,
              manager.isEnabled, manager.routingMethod == routing,
              applications.isEmpty || Set(manager.appRules.map(\.matchSigningIdentifier)) == Set(applications.map(\.identifier)),
              let p = manager.protocolConfiguration as? NETunnelProviderProtocol,
              p.username == String(ownerUID), !p.includeAllNetworks, !p.enforceRoutes,
              let session = manager.connection as? NETunnelProviderSession else { throw ManagedTransferError.selectionChanged }
        let launch = try ManagedLaunchContract.check(providerBundleIdentifier: p.providerBundleIdentifier,
            expectedProviderBundleIdentifier: providerID, providerConfiguration: p.providerConfiguration,
            passwordReference: p.passwordReference, options: ManagedLaunchContract.startOptions(for: grant.request))
        try ManagedLaunchContract.checkExpectedReference(grant.handle.persistentReference, launch: launch)
        do { try session.startTunnel(options: ManagedLaunchContract.startOptions(for: grant.request)) }
        catch { throw ManagedTransferError.unavailable }
        submitted = manager // Submission success is not connection or handshake success.
    }
    func stopSubmitted() {
        submitted?.connection.stopVPNTunnel()
        // Keep the manager for status observation; a request is not restoration.
    }
    var submittedStatus: NEVPNStatus { submitted?.connection.status ?? .invalid }
    /// The system announces every change of a VPN's status. Nil ends it.
    func follow(_ changed: (@MainActor () -> Void)?) {
        if let following { NotificationCenter.default.removeObserver(following) }
        following = changed.map { changed in
            NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { changed() }
            }
        }
    }
    func lastFailure() async -> ManagedRunFailure? {
        guard let connection = submitted?.connection else { return nil }
        return await withCheckedContinuation { done in
            connection.fetchLastDisconnectError { @Sendable error in done.resume(returning: ManagedRunFailure(reported: error)) }
        }
    }
    private func terminal(_ manager: NETunnelProviderManager) -> Bool {
        manager.connection.status == .invalid || manager.connection.status == .disconnected
    }
}

@available(macOS 26.0, *)
@MainActor
private final class ManagedClientSlot { var client: ManagedXPCClient? }

/// `waiting`: the connection is up, but the Mac has no usable network at the moment.
public enum ManagedTunnelState: Sendable { case idle, connecting, connected, waiting, stopping }

/// Formal App entry point used by the new explicit UI actions. Creating this object
/// checks signed role and takes the user-level writer lease; no Keychain/NE save occurs.
/// Saving does not activate an extension; delivery check requires separate user consent.
@available(macOS 26.0, *)
@MainActor
public final class ManagedAppWorkflow {
    private let identity: ManagedNativeIdentity
    private let lease: ManagedAppLease
    private let store: ManagedSystemPreferences
    private let transaction: ManagedSelectionTransaction
    private let slot: ManagedClientSlot
    private var deadline: Task<Void, Never>?
    /// The submitted connection as the system reports it.
    public private(set) var state: ManagedTunnelState = .idle
    public var changed: (@MainActor () -> Void)?
    private init(identity: ManagedNativeIdentity, lease: ManagedAppLease, vault: ManagedCredentialVault) {
        self.identity = identity; self.lease = lease
        let store = ManagedSystemPreferences(providerID: identity.peers.providerID, ownerUID: getuid())
        self.store = store
        let slot = ManagedClientSlot(); self.slot = slot
        transaction = ManagedSelectionTransaction(vault: vault, store: store, invalidateChannel: {
            slot.client?.close(); slot.client = nil
        })
    }
    public static func open() throws -> ManagedAppWorkflow {
        let identity = try ManagedNativeIdentity.current(provider: false)
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let lease = try ManagedAppLease(directory: base.appendingPathComponent(identity.peers.appID + ManagedAppFolder.lease, isDirectory: true), ownerUID: getuid())
        let vault = try ManagedCredentialVault.forContainingApp(expectedBundleIdentifier: identity.peers.appID)
        return ManagedAppWorkflow(identity: identity, lease: lease, vault: vault)
    }
    public var selectedProfile: ManagedProfileDescriptor? { transaction.selected?.profile }
    public func observe() async throws -> ManagedTunnelState { try await store.observe() }
    public var pendingDelivery: Bool { slot.client != nil }
    public func report() async throws -> ManagedRunReport {
        guard let client = slot.client, store.submittedStatus == .connected else { throw ManagedTransferError.connectionClosed }
        let result = try await client.report()
        guard slot.client === client, store.submittedStatus == .connected else { throw ManagedTransferError.connectionClosed }
        return result
    }
    public var selectedGeneration: UInt64? { transaction.selected?.profile.generation }
    public var publicationUnconfirmed: Bool { transaction.publicationUnconfirmed }
    public func refresh() async throws { _ = try await transaction.refresh() }
    /// The programs that use the tunnel, empty when addresses decide. False when the saved
    /// configuration does not have exactly these.
    public func select(_ applications: [ManagedApplicationRule]) -> Bool {
        store.applications = applications
        return store.routesLikeSelected
    }
    public func save(configuration: Data, policyArchive: Data, binding: ManagedDraftBinding? = nil) async throws {
        // Reject before Keychain preparation or preference publication, not just in UI.
        let kind = binding?.kind ?? .wireGuard
        let checked = try CheckedManagedInput.prepare(kind, configuration: configuration, policyArchive: policyArchive)
        let material = try checked.withValidatedSource { try ManagedCredentialMaterial(configuration: $0, policyArchive: $1) }
        try binding?.check(checked)
        guard (checked.rules.scope == .applications) == !store.applications.isEmpty,
              store.applications.count <= ManagedApplicationRule.maximumCount else { throw ManagedTransferError.capacity }
        _ = try await transaction.save(material, binding: binding.map { ($0.draft, $0.revision) }, kind: kind)
    }
    /// Whether the saved configuration was made from this file, for instance with this password.
    public func holds(_ configuration: Data) async -> Bool { await transaction.holds(configuration) }
    public var runtimeAvailable: Bool { Bundle.main.object(forInfoDictionaryKey: "VPNPacketFlowRuntime") as? Bool == true }
    public var connectionStateText: String {
        switch store.submittedStatus {
        case .connected: return "系统显示已连接；VPN 和分流尚未验证成功"
        case .connecting: return "正在连接，请稍候"
        case .disconnecting: return "正在断开；请等待网络恢复"
        case .reasserting: return "网络已断开，恢复后自动继续"
        default: return "尚未连接；停止后请确认网络已经恢复"
        }
    }
    /// Old callers remain check-only. Only the distinct explicit action sends run-v2.
    public func checkDelivery() async throws -> UUID { try await deliver(purpose: .check) }
    public func connect() async throws -> UUID {
        guard runtimeAvailable else { throw ManagedTransferError.unavailable }
        return try await deliver(purpose: .run)
    }
    /// The integrated UI cannot submit a different saved draft or skip the
    /// final local disk/other-backend check while the OS and XPC calls suspend.
    public func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                        revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID {
        guard runtimeAvailable, binding.matches(selectedProfile) else { throw ManagedTransferError.selectionChanged }
        return try await deliver(purpose: purpose, binding: binding, revalidate: revalidate)
    }
    private func deliver(purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding? = nil,
                         revalidate: (@MainActor () async throws -> Void)? = nil) async throws -> UUID {
        let grant = try await transaction.authorizeDelivery()
        let client = ManagedXPCClient(identity: identity)
        slot.client = client
        do {
            let challenge = try await client.hello(ownerUID: grant.handle.ownerUID)
            let loaded = try await transaction.material(for: grant)
            // Old 08C records are rechecked; stored revisions are not semantic validation.
            let checked = try loaded.withContents {
                try CheckedManagedInput.prepare(grant.handle.profile.kind, configuration: $0, policyArchive: $1)
            }
            try binding?.check(checked)
            let material = try checked.withValidatedSource { try ManagedCredentialMaterial(configuration: $0, policyArchive: $1) }
            let envelope = try ManagedDeliveryEnvelope(challenge: challenge, grant: grant, material: material, purpose: purpose)
            try await client.stage(envelope)
            try await store.enable(grant.handle)
            try await revalidate?()
            try await transaction.validateForStart(grant)
            guard slot.client === client else { throw ManagedTransferError.cancelled }
            try store.submit(grant)
            follow(client, grant, purpose)
            return grant.request.attemptID
        } catch {
            transaction.finishDelivery(grant); client.close()
            if slot.client === client { slot.client = nil }
            if let admission = error as? ManagedWireGuardInputError { throw admission }
            throw (error as? ManagedTransferError ?? .unavailable)
        }
    }
    /// The run keeps its authenticated channel until the system reports its end, the
    /// user stops it or this process exits. An unconsumed delivery expires by itself.
    private func follow(_ client: ManagedXPCClient, _ grant: ManagedDeliveryAuthorization, _ purpose: ManagedDeliveryPurpose) {
        state = .connecting
        var active = false
        func finish() {
            deadline?.cancel(); deadline = nil; store.follow(nil)
            client.close()
            if slot.client === client { slot.client = nil }
            transaction.finishDelivery(grant)
            state = .idle; changed?()
        }
        func update() {
            let next: ManagedTunnelState
            switch store.submittedStatus {
            case .connected: next = .connected
            case .connecting: next = .connecting
            case .reasserting: next = .waiting
            case .disconnecting: next = .stopping
            default:
                if active { finish() } // Otherwise the start has not reached the system yet.
                return
            }
            active = true
            if next == .connected { deadline?.cancel(); deadline = nil }
            guard next != state else { return }
            state = next; changed?()
        }
        store.follow { update() }
        deadline?.cancel()
        // The extension gives WireGuard 35 seconds and OpenVPN 45; a check needs far less.
        let limit = purpose == .check ? 15 : grant.handle.profile.kind == .openVPN ? 50 : 40
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(limit)) } catch { return }
            guard let self else { return }
            if purpose == .run { self.store.stopSubmitted() }
            finish()
        }
        update()
    }
    public func lastFailure() async -> ManagedRunFailure? { await store.lastFailure() }
    /// After a run for programs, and after one that this app did not see the end of.
    public func releaseApplications() async throws { try await store.releaseApplications() }
    public func cancel() { transaction.cancel(); store.stopSubmitted() }
    /// For an uninstall, after the connection has ended. The saved connections stay.
    public func remove() async throws { try await transaction.remove() }
}
#endif
