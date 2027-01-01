// SPDX-License-Identifier: MIT
#if VPN_APPLICATION_HOST
import Foundation
import ExternalFlowWire
import PolicyCore
import ProviderConfiguration
@preconcurrency import NetworkExtension
@preconcurrency import SystemExtensions

/// Only the signed P3 integration target links this adapter. The probe and
/// route builds cannot acquire a policy through the report bridge.
@MainActor
final class NativeApplicationProxy: NSObject, ApplicationProxyPort, @preconcurrency OSSystemExtensionRequestDelegate {
    private static let providerID = "io.github.xiaodou997.VPNSplitter.FlowProbeExtension"
    private var pending: (request: OSSystemExtensionRequest, removes: Bool)?
    private var approval: (id: UUID, continuation: CheckedContinuation<Void, Error>)?
    private var statusQuery: (request: OSSystemExtensionRequest, version: String,
                              continuation: CheckedContinuation<ApplicationExtensionStatus, Error>)?
    private var outstanding: (UUID, CheckedContinuation<Data, Error>)?
    /// The configuration of the running session as last read from the system.
    /// Its connection status stays current; its ownership is read again after
    /// every configuration change and at the latest after 15 seconds.
    private var live: (id: UUID, manager: NETransparentProxyManager, read: ContinuousClock.Instant)?
    private var configurationChanges = 0

    override init() {
        super.init()
        _ = NotificationCenter.default.addObserver(forName: .NEVPNConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.configurationChanges += 1
                self?.live = nil
            }
        }
    }

    private func running(_ id: UUID) async throws -> NETransparentProxyManager {
        if let live, live.id == id, ContinuousClock.now - live.read < .seconds(15) { return live.manager }
        let before = configurationChanges
        let manager = try await owned(id)
        live = before == configurationChanges ? (id, manager, .now) : nil
        return manager
    }

    private func requireInstall() throws {
        guard ApplicationSplit.available,
              Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications" else {
            throw ApplicationSplitFailure.install
        }
    }

    func extensionStatus() async throws -> ApplicationExtensionStatus {
        try requireInstall()
        let bundle = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions")
            .appendingPathComponent(Self.providerID + ".systemextension")
        guard let version = Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              statusQuery == nil else { throw ApplicationSplitFailure.approval }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.providerID, queue: .main)
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            self.completeStatus(request, .failure(ApplicationSplitFailure.timeout))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            statusQuery = (request, version, continuation)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard let query = statusQuery, query.request === request else { return }
        let matches = properties.filter {
            $0.bundleIdentifier == Self.providerID && $0.bundleVersion == query.version && !$0.isUninstalling
        }
        let status: ApplicationExtensionStatus
        if matches.isEmpty { status = .missing }
        else if matches.count != 1 { status = .unknown }
        else if matches[0].isAwaitingUserApproval { status = .waiting }
        else { status = matches[0].isEnabled ? .enabled : .disabled }
        completeStatus(request, .success(status))
    }

    private func completeStatus(_ request: OSSystemExtensionRequest, _ result: Result<ApplicationExtensionStatus, Error>) {
        guard let query = statusQuery, query.request === request else { return }
        statusQuery = nil
        query.continuation.resume(with: result)
    }

    func activate() async throws {
        guard try await inspect() == nil else { throw ApplicationSplitFailure.ownership }
        try await submit(removing: false)
    }

    /// macOS asks the user for a password. True when it finishes only after a restart.
    func deactivate() async throws -> Bool {
        try requireInstall()
        let work = Task { try await submit(removing: true) }
        let limit = Task {
            try await Task.sleep(for: .seconds(600))
            work.cancel()
        }
        defer { limit.cancel() }
        do {
            try await work.value
            return false
        } catch ApplicationSplitFailure.restart { return true }
        catch is CancellationError { throw ApplicationSplitFailure.timeout }
    }

    private func submit(removing: Bool) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                // A retry can reach MainActor before the previous cancellation
                // handler. Replace only the waiter, keeping the OS request.
                approval?.continuation.resume(throwing: CancellationError())
                approval = (id, continuation)
                guard pending?.removes != removing else { return }
                let request = removing ? OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: Self.providerID, queue: .main)
                    : OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.providerID, queue: .main)
                pending = (request, removing)
                request.delegate = self
                OSSystemExtensionManager.shared.submitRequest(request)
            }
        } onCancel: {
            Task { @MainActor in
                guard self.approval?.id == id else { return }
                let waiter = self.approval
                self.approval = nil
                waiter?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension old: OSSystemExtensionProperties,
                 withExtension next: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        guard pending?.request === request, old.bundleIdentifier == Self.providerID, next.bundleIdentifier == Self.providerID,
              next.bundleVersion.compare(old.bundleVersion, options: .numeric) == .orderedDescending else { return .cancel }
        return .replace
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        complete(request, failure: result == .completed ? nil : .restart)
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if statusQuery?.request === request {
            completeStatus(request, .failure(error))
            return
        }
        let code = (error as NSError).code
        if pending?.request === request, pending?.removes == true {
            // 4: there is none, for instance because it was never allowed.
            let failure: ApplicationSplitFailure? = switch code {
            case 4: nil
            case 3: .install
            case 10: .restricted
            case 11, 12, 13: .cancelled
            default: .removal
            }
            return complete(request, failure: failure)
        }
        let failure: ApplicationSplitFailure
        switch code {
        case 3: failure = .install
        case 2, 4...9: failure = .invalidExtension
        case 10: failure = .restricted
        case 11, 12: failure = .cancelled
        default: failure = .approval
        }
        complete(request, failure: failure)
    }
    private func complete(_ request: OSSystemExtensionRequest, failure: ApplicationSplitFailure?) {
        guard request === pending?.request else { return }
        let continuation = approval?.continuation
        pending = nil
        approval = nil
        if let failure { continuation?.resume(throwing: failure) }
        else { continuation?.resume() }
    }

    /// Never adopt the first manager, an existing probe, or an on-demand profile.
    private func load() async throws -> (id: UUID, manager: NETransparentProxyManager)? {
        try requireInstall()
        let managers = try await NETransparentProxyManager.loadAllFromPreferences().filter {
            // The WireGuard connection has a configuration of its own for the same extension.
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?[ManagedLaunchContract.profileKey] == nil
        }
        if managers.isEmpty { return nil }
        guard managers.count == 1, let manager = managers.first,
              !manager.isOnDemandEnabled, manager.onDemandRules?.isEmpty != false,
              let provider = manager.protocolConfiguration as? NETunnelProviderProtocol,
              provider.providerBundleIdentifier == Self.providerID, provider.serverAddress == "127.0.0.1",
              let config = provider.providerConfiguration, config.count == 1,
              // Also one that an older version left behind, so that it can be removed.
              let entry = config.first, entry.key.hasPrefix("VPNSplitterApplications"), let text = entry.value as? String,
              let id = UUID(uuidString: text) else { throw ApplicationSplitFailure.ownership }
        return (id, manager)
    }

    /// Not in use, so it takes no traffic. The user can switch it on or off in System
    /// Settings; without on-demand rules that alone does not start it.
    private static func isResting(_ manager: NETransparentProxyManager) -> Bool {
        manager.connection.status == .disconnected || manager.connection.status == .invalid
    }

    func inspect() async throws -> UUID? {
        guard let value = try await load(), !Self.isResting(value.manager) else { return nil }
        return value.id
    }

    private func owned(_ id: UUID) async throws -> NETransparentProxyManager {
        guard let value = try await load(), value.id == id else { throw ApplicationSplitFailure.ownership }
        return value.manager
    }

    func checkDirectPath(_ path: ApplicationPath, scoped: Bool, sites: [IPv4CIDR], handshake: Bool) async throws {
        try ApplicationDirectPath.verifyRoutes(path, scoped: scoped, sites: sites)
        if handshake { try await ApplicationDirectPath.handshake(path) }
    }

    func startDualStack(_ id: UUID) async throws {
        try await start(id, beside: false, dualStack: true)
    }

    func start(_ id: UUID, beside tunnel: Bool) async throws {
        try await start(id, beside: tunnel, dualStack: false)
    }

    func startOrdered(_ id: UUID, beside: Bool, dual: Bool) async throws {
        try await start(id, beside: beside, dualStack: dual, ordered: true)
    }

    private func start(_ id: UUID, beside tunnel: Bool, dualStack: Bool, ordered: Bool = false) async throws {
        // macOS asks for permission whenever an app without a configuration saves one, so
        // the one of the last session is used again (ADR-EX-FLOW-18).
        let kept = try await load()?.manager
        guard kept.map(Self.isResting) ?? true else { throw ApplicationSplitFailure.ownership }
        try Task.checkCancellation()
        let manager = kept ?? NETransparentProxyManager()
        let provider = NETunnelProviderProtocol()
        provider.providerBundleIdentifier = Self.providerID
        provider.serverAddress = "127.0.0.1"
        if ordered {
            let key = tunnel ? ApplicationFlowRequest.orderedTunnelPreference :
                dualStack ? ApplicationFlowRequest.orderedDualPreference : ApplicationFlowRequest.orderedPreference
            provider.providerConfiguration = [key: id.uuidString]
        }
        else if dualStack { provider.providerConfiguration = [ApplicationFlowRequest.ipv6Preference: id.uuidString] }
        else { provider.providerConfiguration = [tunnel ? ApplicationFlowRequest.tunnelPreference : ApplicationFlowRequest.preference: id.uuidString] }
        manager.protocolConfiguration = provider
        manager.localizedDescription = "VPN Splitter · 应用分流"
        manager.isOnDemandEnabled = false
        manager.isEnabled = true
        do { try await manager.saveToPreferences() }
        catch let error as NSError where error.domain == NEVPNErrorDomain && error.code == NEVPNError.Code.configurationReadWriteFailed.rawValue {
            throw ApplicationSplitFailure.configurationRefused
        }
        let saved = try await owned(id)
        guard saved.isEnabled, saved.connection.status == .disconnected else { throw ApplicationSplitFailure.approval }
        try Task.checkCancellation()
        try saved.connection.startVPNTunnel()
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(200))
            if saved.connection.status == .connected { return }
            if saved.connection.status == .invalid { break }
        }
        throw ApplicationSplitFailure.approval
    }

    /// Independent of the single in-flight lease renewal. Never reconnect for a diagnostic.
    func connections(_ query: LiveQuery) -> AsyncStream<Data> {
        guard let live, live.id == query.session, live.manager.connection.status == .connected,
              let session = live.manager.connection as? NETunnelProviderSession,
              let data = try? query.encoded() else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            do {
                try session.sendProviderMessage(data) { reply in
                    if let reply, reply.count <= LiveSnapshot.maximumBytes { continuation.yield(reply) }
                    continuation.finish()
                }
                let timeout = Task {
                    try await Task.sleep(for: .seconds(2))
                    continuation.finish()
                }
                continuation.onTermination = { _ in timeout.cancel() }
            } catch { continuation.finish() }
        }
    }

    func exchange(_ request: ApplicationFlowRequest) async throws -> ApplicationFlowReply {
        let manager = try await running(request.session)
        let data = try JSONEncoder().encode(request)
        guard manager.isEnabled, manager.connection.status == .connected, outstanding == nil,
              data.count <= ApplicationFlowRequest.maximumBytes,
              let session = manager.connection as? NETunnelProviderSession else { throw ApplicationSplitFailure.response }
        try Task.checkCancellation()
        let token = UUID()
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(3) + .milliseconds(Int64(request.hold ?? 0)))
            self?.finish(token, nil, .timeout)
        }
        defer { timeout.cancel() }
        // A stop does not wait for a held message. Its late reply finds no token.
        let result: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                outstanding = (token, continuation)
                do {
                    try session.sendProviderMessage(data) { [weak self] response in
                        Task { @MainActor in self?.finish(token, response, .response) }
                    }
                } catch { finish(token, nil, .response) }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(token, nil, .response) } }
        return try JSONDecoder().decode(ApplicationFlowReply.self, from: result)
    }

    private func finish(_ token: UUID, _ result: Data?, _ failure: ApplicationSplitFailure) {
        guard let (active, continuation) = outstanding, token == active else { return }
        outstanding = nil
        guard let result, (1...16_384).contains(result.count) else {
            continuation.resume(throwing: failure)
            return
        }
        continuation.resume(returning: result)
    }

    func end(_ id: UUID) async throws {
        live = nil
        guard let value = try await load() else { return }
        let connection = value.manager.connection
        if !Self.isResting(value.manager) {
            guard id == value.id else { throw ApplicationSplitFailure.ownership }
            connection.stopVPNTunnel()
            for _ in 0..<60 where connection.status != .disconnected {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        guard let saved = try await load()?.manager else { return }
        guard Self.isResting(saved) else { throw ApplicationSplitFailure.timeout }
        guard saved.isEnabled else { return }
        saved.isEnabled = false
        try await saved.saveToPreferences()
    }

    func remove() async throws {
        live = nil
        guard let value = try await load() else { return }
        guard Self.isResting(value.manager) else { throw ApplicationSplitFailure.ownership }
        try await value.manager.removeFromPreferences()
        guard try await load() == nil else { throw ApplicationSplitFailure.ownership }
    }
}
#endif
