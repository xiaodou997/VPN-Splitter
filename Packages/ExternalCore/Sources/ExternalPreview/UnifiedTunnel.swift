// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import CryptoKit
import ExternalControl
import ExternalCore
import Foundation
import ProviderConfiguration
import SwiftUI
@preconcurrency import SystemExtensions

/// No network snapshot or credential material is published in view state.
@MainActor
protocol TunnelPort: AnyObject {
    var selectedProfile: ManagedProfileDescriptor? { get }
    var pendingDelivery: Bool { get }
    var publicationUnconfirmed: Bool { get }
    func observe() async throws -> ManagedTunnelState
    func refresh() async throws
    func save(configuration: Data, policyArchive: Data, binding: ManagedDraftBinding?) async throws
    func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                 revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID
    func handshakeObserved() async throws -> Bool
    func cancel()
}
extension ManagedAppWorkflow: TunnelPort {}

enum UnifiedFailure: Error {
    case notInstalled, helperBusy, networkBusy, changed, recovery, foreignSession, disabled

    var isChanged: Bool { if case .changed = self { true } else { false } }
    var message: String {
        switch self {
        case .notInstalled: "请在隔离测试环境中从「应用程序」打开匹配的签名版本。"
        case .helperBusy: "无法确认直连服务空闲。请先停止分流并核查恢复和服务版本。"
        case .networkBusy: "请先在原客户端断开其他 VPN，并确认只有一条可用的 IPv4 物理路径。"
        case .changed: "配置或方案已变化。请重新读取并核对当前版本。"
        case .recovery: "IPv4 路由或 DNS 尚未确认恢复，请保留当前状态并重新核查。"
        case .foreignSession: "系统仍有活动或未确认的隧道。请先从发起连接的应用停止会话。"
        case .disabled: "此构建未开放连接或分流。"
        }
    }
}

struct TunnelBaseline {
    /// Compare the independently sampled IPv4 routing and resolver view, excluding
    /// only cloned link-neighbor cache rows. This grants no delete authority.
    static func digest(_ snapshot: ExternalObservation) throws -> Data {
        let defaults = snapshot.routes.filter { $0.destination.prefixLength == 0 && $0.usable && !$0.scoped }
        guard snapshot.physicalPaths.count == 1, let physical = snapshot.physicalPaths.first,
              defaults.count == 1, let route = defaults.first,
              route.interface == physical.interface, route.gateway == physical.gateway.description,
              snapshot.interfaces.contains(where: { $0.name == physical.interface && $0.isUp &&
                  !$0.isTunnelCandidate && !$0.addresses.isEmpty }),
              !snapshot.interfaces.contains(where: { $0.isUp && $0.isTunnelCandidate && !$0.addresses.isEmpty }),
              !snapshot.routes.contains(where: { $0.usable && ($0.interface.hasPrefix("utun") || $0.interface.hasPrefix("tun")) })
        else { throw UnifiedFailure.networkBusy }
        var fields = [physical.service, physical.interface, physical.gateway.description]
        fields += snapshot.observedDNSServers.map { "dns=" + $0.description }
        fields += ExternalRouteEpoch.rows(snapshot.routes)
            .map { "\($0.destination)|\($0.gateway)|\($0.interface)|\($0.flags)|\($0.isExpired)" }.sorted()
        return Data(SHA256.hash(data: try JSONEncoder().encode(fields)))
    }
}

@MainActor
struct TunnelDocument {
    let source: ConnectionSelection
    let choice: ConnectionSelection.Selection
    let workspace: ExternalProfileWorkspace
    let binding: ManagedDraftBinding

    init(_ source: ConnectionSelection) throws {
        guard source.canReview, let selected = source.selected, let metadata = selected.draft.wireGuard,
              let revision = selected.rules.editor.workspace.revision,
              let profile = selected.rules.editor.workspace.selected else { throw UnifiedFailure.changed }
        self.source = source
        choice = selected
        workspace = selected.rules.editor.workspace
        binding = try ManagedDraftBinding(draft: selected.draft.id, revision: revision,
                                         metadata: metadata, targets: profile.wireGuardReviewTargets())
    }

    func verify() async throws {
        guard try await source.drafts.update().contains(choice.draft),
              try await choice.store.load() == workspace,
              source.selected?.rules === choice.rules, source.canReview,
              choice.rules.editor.workspace == workspace else { throw UnifiedFailure.changed }
        try Task.checkCancellation()
    }
}

@MainActor
final class UnifiedTunnel: NSObject, ObservableObject, @preconcurrency OSSystemExtensionRequestDelegate {
    enum Action { case reload, save(URL), check, connect, recover, activate }
    static let key = "p2.pendingIPv4Baseline"
    let integrated: Bool
    let trial: Bool
    @Published private(set) var working = false
    @Published private(set) var submitted = false
    @Published private(set) var recovery = false
    @Published private(set) var loaded = false
    @Published private(set) var profile: ManagedProfileDescriptor?
    @Published private(set) var message = "先读取已存配置，再选择原始文件并确认保存。"
    @Published private(set) var problem = false
    @Published private(set) var activating = false
    @Published private(set) var status = "未连接"
    private var pending: OSSystemExtensionRequest?
    private var port: (any TunnelPort)?
    private var operation: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private let defaults: UserDefaults
    private let openPort: @MainActor () throws -> any TunnelPort
    private let verifyHelper: @MainActor () async throws -> Void
    private let capture: @MainActor () async throws -> Data

    var locked: Bool { working || submitted || recovery || activating }

    override convenience init() {
        #if VPN_UNIFIED_HOST
        let enabled = ExternalControlIdentity.unified
        #else
        let enabled = false
        #endif
        self.init(integrated: enabled, trial: enabled && Bundle.main.object(forInfoDictionaryKey: "VPNUnifiedTrial") as? Bool == true,
                  defaults: .standard, openPort: {
            guard Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications" else {
                throw UnifiedFailure.notInstalled
            }
            _ = try ExternalControlIdentity.currentTeam(helper: false)
            return try ManagedAppWorkflow.open()
        }, verifyHelper: {
            let client = ExternalHelperClient()
            defer { client.close() }
            switch client.registrationStatus() {
            case "notRegistered": return
            case "enabled":
                let hello = try await client.connect()
                let reply = try await client.send(.init(.recoveryAudit, instance: hello.instance))
                guard reply.instance == hello.instance, reply.result.state == .idle,
                      reply.result.code == "noRecovery", reply.result.owned == 0 else { throw UnifiedFailure.helperBusy }
            default: throw UnifiedFailure.helperBusy
            }
        }, capture: {
            try TunnelBaseline.digest(await ExternalSystemReader().capture())
        })
    }

    init(integrated: Bool, trial: Bool, defaults: UserDefaults,
         openPort: @escaping @MainActor () throws -> any TunnelPort,
         verifyHelper: @escaping @MainActor () async throws -> Void,
         capture: @escaping @MainActor () async throws -> Data) {
        self.integrated = integrated
        self.trial = trial
        self.defaults = defaults
        self.openPort = openPort
        self.verifyHelper = verifyHelper
        self.capture = capture
        super.init()
        recovery = integrated && defaults.object(forKey: Self.key) != nil
        if recovery { status = "恢复待核查"; message = UnifiedFailure.recovery.message }
        else if trial { status = "状态待核查" }
    }

    func matches(_ source: ConnectionSelection) -> Bool {
        guard loaded, let selected = source.selected, let profile, source.canReview else { return false }
        return profile.profileID == selected.draft.id && profile.policyRevision == selected.rules.editor.workspace.revision
    }

    private func control() throws -> any TunnelPort {
        guard integrated && trial else { throw UnifiedFailure.disabled }
        if let port { return port }
        let value = try openPort()
        port = value
        return value
    }

    /// Called again before apply. Holding the app lease excludes the old
    /// standalone writer. Never infer inactivity from a missing window.
    func verifyExternal() async throws {
        guard !locked else { throw ManagedTransferError.busy }
        let value = try control()
        guard !value.pendingDelivery, !value.publicationUnconfirmed,
              try await value.observe() == .idle, !locked else { throw ManagedTransferError.busy }
        try Task.checkCancellation()
    }

    func perform(_ action: Action, source: ConnectionSelection, helper: ExternalHelperModel) {
        guard integrated, trial, !working, !activating, !submitted, !helper.locksRules, !helper.active else { return }
        guard recovery || (source.managed && !source.locked) else { return }
        if recovery { guard case .recover = action else { return } }
        working = true
        problem = false
        operation = Task {
            defer { working = false; operation = nil }
            do {
                let value = try control()
                if case .reload = action { loaded = false }
                guard !value.pendingDelivery, try await value.observe() == .idle else {
                    status = "系统会话待核查"
                    throw UnifiedFailure.foreignSession
                }
                if !recovery { status = "未连接" }
                try Task.checkCancellation()
                switch action {
                case .reload:
                    try await value.refresh()
                    profile = value.selectedProfile
                    loaded = true
                    message = profile == nil ? "系统中没有已保存版本。请选择原始配置保存。" :
                        "已读取系统 VPN 配置，请核对当前方案和保存的版本。"
                case .recover:
                    guard recovery, let expected = defaults.data(forKey: Self.key),
                          try await capture() == expected else { throw UnifiedFailure.recovery }
                    try await Task.sleep(for: .milliseconds(500))
                    guard try await value.observe() == .idle, try await capture() == expected else {
                        throw UnifiedFailure.recovery
                    }
                    try Task.checkCancellation()
                    defaults.removeObject(forKey: Self.key)
                    recovery = false
                    status = "未连接"
                    message = "已断开。两次核查的 IPv4 路由与 DNS 摘要都与启动前一致。"
                case .activate:
                    try await verifyHelper()
                    _ = try await capture()
                    try Task.checkCancellation()
                    try activate()
                case .save(let url):
                    guard loaded else { throw UnifiedFailure.changed }
                    let doc = try TunnelDocument(source)
                    let bytes = try await Task.detached { try ManagedWireGuardInput.readConfigurationFile(url) }.value
                    try await doc.verify()
                    try await value.save(configuration: bytes, policyArchive: doc.binding.archive, binding: doc.binding)
                    profile = value.selectedProfile
                    message = "已保存当前配置和选中的 IPv4 规则。尚未连接。"
                case .check, .connect:
                    guard matches(source) else { throw UnifiedFailure.changed }
                    let doc = try TunnelDocument(source)
                    let purpose: ManagedDeliveryPurpose
                    if case .connect = action { purpose = .run } else { purpose = .check }
                    try await doc.verify()
                    try await verifyHelper()
                    let baseline = try await capture()
                    try Task.checkCancellation()
                    _ = try await value.deliver(purpose, binding: doc.binding) { [self] in
                        try await verifyHelper()
                        guard !helper.locksRules, !helper.active, try await capture() == baseline else {
                            throw UnifiedFailure.networkBusy
                        }
                        try await doc.verify()
                        if purpose == .run {
                            defaults.set(baseline, forKey: Self.key)
                            recovery = true
                        }
                    }
                    submitted = true
                    status = purpose == .run ? "正在连接" : "连接前检查中"
                    message = purpose == .run ? "连接请求已提交，等待系统状态。" : "已提交连接前检查。本次不建立隧道。"
                    if Task.isCancelled { stop() }
                    else { observe(value, purpose: purpose) }
                }
            } catch {
                if port?.publicationUnconfirmed == true {
                    loaded = false
                    fail("系统保存结果尚未确认，请重新读取后核对。")
                } else if let failure = error as? UnifiedFailure { fail(failure.message) }
                else if let failure = error as? ManagedWireGuardInputError { fail(failure.consumerMessage) }
                else if error is CancellationError { fail("操作已取消，请核查当前状态。") }
                else {
                    let code = (error as? ManagedTransferError)?.rawValue ?? (error as? ExternalControlError)?.rawValue ?? "unavailable"
                    fail("操作未完成（\(code)）。请核对服务授权和当前配置后重试。")
                }
            }
        }
    }

    private func fail(_ text: String) { message = text; problem = true }

    private func observe(_ value: any TunnelPort, purpose: ManagedDeliveryPurpose) {
        monitor?.cancel()
        monitor = Task { [weak self] in
            var observed = false
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    let state = try await value.observe()
                    try Task.checkCancellation()
                    if state == .idle && !value.pendingDelivery {
                        self.submitted = false
                        self.status = self.recovery ? "恢复待核查" : "未连接"
                        self.message = self.recovery ? "系统已断开。请核查 IPv4 路由和 DNS。" :
                            "连接前检查已结束，请核对扩展记录。未建立持续连接。"
                        return
                    }
                    switch state {
                    case .connected:
                        guard purpose == .run else {
                            self.fail("检查期间出现意外连接，正在请求停止。")
                            value.cancel()
                            continue
                        }
                        if !observed { observed = (try? await value.handshakeObserved()) == true }
                        try Task.checkCancellation()
                        self.status = observed ? "已观察到握手" : "系统已连接 · 握手待确认"
                        self.message = "系统报告已连接，实际出口仍需核实。"
                    case .connecting, .waiting: self.status = "正在连接"
                    case .stopping: self.status = "正在断开"
                    case .idle: break
                    }
                } catch {
                    if Task.isCancelled { return }
                    self?.fail("系统状态未知。请请求停止并核查恢复。")
                    return
                }
            }
        }
    }

    func stop() {
        operation?.cancel()
        if submitted, let port {
            port.cancel()
            status = "正在断开"
            observe(port, purpose: recovery ? .run : .check)
        }
    }

    private func activate() throws {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "VPNExtensionBundleIdentifier") as? String,
              id == Bundle.main.bundleIdentifier.map({ $0 + ".PacketTunnel" }) else { throw UnifiedFailure.disabled }
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: id, queue: .main)
        request.delegate = self
        pending = request
        activating = true
        message = "已请求启用 WireGuard 系统扩展。"
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        message = "请在系统设置中批准 WireGuard 扩展。"
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        pending = nil; activating = false
        message = result == .completed ? "扩展请求完成，尚未连接。" : "扩展需要重启后才能使用。"
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        pending = nil; activating = false
        fail("未能启用扩展，请核对签名和系统批准状态。")
    }
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        guard request === pending, existing.bundleIdentifier == ext.bundleIdentifier,
              let old = Int(existing.bundleVersion), let new = Int(ext.bundleVersion), new > old else { return .cancel }
        return .replace
    }
}
#endif
