// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import Combine
import ServiceManagement
import SwiftUI
import ExternalCore
import ExternalControl
import PolicyCore
import ExternalFlowWire

enum ApplicationSplitFailure: Error {
    case conflict, unsupported, missing, changed, network, ownership, approval, install, response, timeout, capacity, bindings
    case vpnMissing, ambiguous, restart, cancelled, invalidExtension, interfaceMissing, restricted
    case originalRoute, noDirectRoute, handshake, repeatedFailures, scopeUnavailable, scopeRecovery
    var message: String {
        switch self {
        case .scopeUnavailable: "按需网卡路由不可用或已到达上限。请核查终端中的签名执行器及原 VPN。"
        case .scopeRecovery: "请在终端核查网卡路由执行器是否已撤销本次路由。"
        case .originalRoute: "无法确认普通连接仍由原 VPN 处理。应用分流已停止，请检查当前网络和已有路由。"
        case .noDirectRoute: "网卡直连路径不可用，应用沿用原网络。可在隔离环境中验证按需网卡路由。"
        case .handshake: "直连测试未能连接 223.5.5.5 的 443 端口。未开启分流，应用仍使用原网络。"
        case .repeatedFailures: "连续 5 条连接转发失败，已关闭应用分流。新连接沿用原网络，请重新加载网页。"
        case .vpnMissing: "未检测到原 VPN。请先在原客户端连接，再回来重试。"
        case .ambiguous: "检测到多条网络路径，无法确定原 VPN 和直连网络。本次未开启。"
        case .restart: "macOS 要求重新启动才能使用网络扩展。重启后请再次开启应用分流。"
        case .cancelled: "已取消系统授权。你的应用方案已保留。"
        case .invalidExtension: "系统未接受此扩展。请核对安装位置、签名和公证状态，不要关闭系统保护。"
        case .restricted: "此 Mac 的系统策略禁止启用该网络扩展。请联系管理员。"
        case .interfaceMissing: "扩展未能确认直连网络。请检查 Wi-Fi 或有线网络后重试。"
        case .conflict: "请先退出其他版本的 VPN Splitter，并用原版本核查上次分流是否已清理。"
        case .unsupported: "请仅开启应用规则。网站、IP 和关键字不能与应用一起开启。"
        case .capacity: "所选组件超出会话容量，请减少选择后重试。"
        case .bindings: "组件身份冲突或无效。请检查是否有多个应用共用同一组件。"
        case .missing: "有应用无法确认身份或存在多个版本。请重新选择已签名的应用。"
        case .changed: "方案或应用已变化，请重新载入后再试。"
        case .network: "无法确认原 VPN 和本机网络，或网络已变化。请检查原 VPN 后重试。"
        case .ownership: "已有其他代理配置或配置归属不明。请在原版本中停止并移除配置。"
        case .approval: "网络扩展尚未就绪。请在「设置 → 网络与安全」重新配置应用直连扩展。"
        case .install: "请使用「应用程序」中的签名联调版。"
        case .response: "无法确认扩展已载入本次应用列表，已请求停止。"
        case .timeout: "网络扩展没有及时响应，请核对系统授权。"
        }
    }
}

struct ApplicationSelection: Equatable, Sendable {
    let revision: UUID
    let profile: UUID
    let rules: [ExternalSavedRule]
    let inspectionOnly: Bool

    init(_ workspace: ExternalProfileWorkspace, inspectionOnly: Bool = false) throws {
        guard let revision = workspace.revision,
              let profile = try workspace.validated(persisted: true).selected else {
            throw ApplicationSplitFailure.unsupported
        }
        // A control build can inspect its saved, disabled applications without
        // toggling the user's rules. This selection cannot authorize a session.
        let selected = inspectionOnly ? profile.rules.filter { $0.kind == .application } : profile.enabledRules
        guard !selected.isEmpty, selected.allSatisfy({ $0.kind == .application }) else {
            throw ApplicationSplitFailure.unsupported
        }
        let ids = selected.compactMap(\.applicationIdentifier)
        guard Set(ids).count == selected.count,
              !ids.contains(where: { $0.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") }) else {
            throw ApplicationSplitFailure.missing
        }
        self.revision = revision
        self.profile = profile.id
        rules = selected
        self.inspectionOnly = inspectionOnly
    }

    func inventory() async throws -> ApplicationReview {
        let apps = try await ExternalApplicationCatalog.shared.scan(verifying: Set(rules.compactMap(\.applicationIdentifier)))
        return try ApplicationReview(selection: self, installed: apps)
    }
}

struct ApplicationPath: Equatable, Sendable {
    let physical: ExternalPhysicalPath
    let link: ExternalInterface
    let vpn: ExternalInterface
    let pattern: ExternalRoutingPattern
    let routes: Set<ExternalRoute>
    let dns: [String]

    init(_ observation: ExternalObservation, now: TimeInterval) throws {
        let path: ExternalTopology
        do { path = try ExternalPlanner.topology(observation, now: now) }
        catch ExternalError.tunnelUnknown { throw ApplicationSplitFailure.vpnMissing }
        catch ExternalError.physicalAmbiguous, ExternalError.tunnelAmbiguous { throw ApplicationSplitFailure.ambiguous }
        catch { throw ApplicationSplitFailure.network }
        guard let physical = observation.interfaces.first(where: { $0.name == path.physical.interface }),
              let index = physical.linkIndex, index != 0,
              let vpn = observation.interfaces.first(where: { $0.name == path.tunnelInterface }) else {
            throw ApplicationSplitFailure.network
        }
        self.physical = path.physical
        self.link = physical
        self.vpn = vpn
        pattern = path.pattern
        routes = ExternalRouteEpoch.rows(observation.routes)
        dns = observation.observedDNSServers.map(\.description)
    }
}

enum ApplicationExtensionStatus {
    case unknown, missing, disabled, waiting, enabled

    var label: String {
        switch self {
        case .unknown: "授权状态未确认"
        case .missing: "当前版本尚未获准"
        case .disabled: "网络扩展已关闭"
        case .waiting: "等待系统批准"
        case .enabled: "网络扩展已启用"
        }
    }
}

@MainActor
protocol ApplicationProxyPort: AnyObject {
    func extensionStatus() async throws -> ApplicationExtensionStatus
    func activate() async throws
    func inspect() async throws -> UUID?
    func checkDirectPath(_ path: ApplicationPath, scoped: Bool, handshake: Bool) async throws
    func start(_ id: UUID) async throws
    func exchange(_ request: ApplicationFlowRequest) async throws -> ApplicationFlowReply
    func remove(_ id: UUID) async throws
}

@MainActor
final class ApplicationSplit: ObservableObject {
    enum Phase { case idle, authorizing, starting, running, stopping, recovery }
    static let available: Bool = {
        #if VPN_APPLICATION_HOST
        return Bundle.main.bundleIdentifier == "io.github.xiaodou997.VPNSplitter.FlowProbe" &&
            Bundle.main.object(forInfoDictionaryKey: "VPNApplicationSplit") as? String == "TrialV6"
        #else
        return false
        #endif
    }()
    private static let recoveryKey = "applicationSplitPendingV1"
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var feedback: String?
    @Published private(set) var report: ExternalFlowProbeReport?
    @Published private(set) var selection: ApplicationSelection?
    struct ComponentRow: Identifiable {
        let id: Int
        let name: String
    }
    private(set) var components: [UUID: [ComponentRow]] = [:]
    private(set) var assignments: [UUID: ApplicationFlowPlan.Delivery] = [:]
    @Published private(set) var sourceHits: [Int] = []
    @Published private(set) var respondingFlows: [Int] = []

    func hits(_ row: ComponentRow) -> Int { sourceHits.indices.contains(row.id) ? sourceHits[row.id] : 0 }
    func responses(_ row: ComponentRow) -> Int {
        respondingFlows.indices.contains(row.id) ? respondingFlows[row.id] : 0
    }
    var observedSystemFlows: Int {
        assignments.filter { $0.value == .system }.keys.reduce(0) { sum, id in
            sum + (components[id] ?? []).reduce(0) { $0 + hits($1) }
        }
    }
    @Published private(set) var unverifiedSources = 0
    @Published private(set) var scopeSeconds: Int?
    @Published private(set) var scopeCount = 0
    static func scopeRemaining(start: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Int {
        max(0, 108 - Int(max(.zero, now - start).components.seconds))
    }
    @Published private(set) var authorized = false
    @Published private(set) var extensionStatus: ApplicationExtensionStatus = .unknown
    @Published private(set) var checkingExtension = false
    @Published private(set) var preparing = false
    @Published private(set) var failed = false
    private let port: (any ApplicationProxyPort)?
    private var scope: ApplicationScopeClient?
    private let defaults: UserDefaults
    private let path: @MainActor () async throws -> ApplicationPath
    private let resolve: @MainActor (ApplicationSelection) async throws -> ApplicationReview
    private var sleepSubscription: AnyCancellable?
    private var activity: NSObjectProtocol?
    private var job: Task<Void, Never>?
    private var pending: UUID? {
        get { defaults.string(forKey: Self.recoveryKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue { defaults.set(newValue.uuidString, forKey: Self.recoveryKey) }
            else { defaults.removeObject(forKey: Self.recoveryKey) }
        }
    }
    var locked: Bool { phase != .idle && phase != .authorizing }
    var canStop: Bool { phase == .starting || phase == .running }
    static let extensionSettingsPath = "系统设置 → 通用 → 登录项与扩展 → 网络扩展"

    func openExtensionSettings() { SMAppService.openSystemSettingsLoginItems() }

    func refreshExtensionStatus() async {
        guard let port, !checkingExtension, phase == .idle else { return }
        checkingExtension = true
        defer { checkingExtension = false }
        let status = (try? await port.extensionStatus()) ?? .unknown
        guard phase == .idle else { return }
        extensionStatus = status
        if status != .enabled { authorized = false }
    }

    var status: String {
        switch phase {
        case .idle: "应用分流 · 试用版"
        case .authorizing: preparing ? "正在检查应用和网络" : "等待系统授权"
        case .starting: "正在开启应用分流"
        case .running: "规则已载入 · 出口待核实"
        case .stopping: "正在关闭并核对"
        case .recovery: "上次关闭待核对"
        }
    }

    convenience init() {
        #if VPN_APPLICATION_HOST
        let driver: (any ApplicationProxyPort)? = Self.available ? NativeApplicationProxy() : nil
        #else
        let driver: (any ApplicationProxyPort)? = nil
        #endif
        let reader = ExternalSystemReader()
        self.init(port: driver, defaults: .standard, path: {
            let base = "io.github.xiaodou997.VPNSplitter"
            guard [base, base + ".ExternalControl", base + ".FlowProbe"].allSatisfy({ identifier in
                NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                    .allSatisfy { $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }
            }) else { throw ApplicationSplitFailure.conflict }
            var info = stat()
            guard lstat("/private/var/run/io.github.xiaodou997.VPNSplitter.ExternalLease/active", &info) == -1,
                  errno == ENOENT else { throw ApplicationSplitFailure.conflict }
            guard let observation = try? await reader.capture() else { throw ApplicationSplitFailure.network }
            return try ApplicationPath(observation, now: ProcessInfo.processInfo.systemUptime)
        }, resolve: { try await $0.inventory() })
        if driver != nil {
            sleepSubscription = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in Task { @MainActor in self?.stop() } }
        }
    }

    init(port: (any ApplicationProxyPort)?, defaults: UserDefaults,
         path: @escaping @MainActor () async throws -> ApplicationPath,
         resolve: @escaping @MainActor (ApplicationSelection) async throws -> ApplicationReview) {
        self.port = port
        self.defaults = defaults
        self.path = path
        self.resolve = resolve
        if port != nil && pending != nil { phase = .recovery }
    }

    func dismiss() {
        guard phase == .idle else { return }
        feedback = nil
    }

    func activate(_ workspace: ExternalProfileWorkspace, consent: Bool) {
        guard let port, consent, !checkingExtension, phase == .idle, pending == nil else { return }
        let selection: ApplicationSelection
        do { selection = try ApplicationSelection(workspace) }
        catch { failed = true; feedback = Self.message(error); return }
        phase = .authorizing
        authorized = false
        preparing = true
        feedback = nil
        failed = false
        job = Task {
            do {
                try Task.checkCancellation()
                let original = try await path()
                try Task.checkCancellation()
                guard let index = original.link.linkIndex else { throw ApplicationSplitFailure.network }
                var inventory = try await resolve(selection)
                for i in inventory.groups.indices {
                    inventory.groups[i].chosen = Set(inventory.groups[i].candidates.prefix(1))
                }
                _ = try inventory.plan(interfaceIndex: index)
                guard try await path() == original else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                preparing = false
                try await port.activate()
                try Task.checkCancellation()
                extensionStatus = .enabled
                authorized = true
                feedback = "网络扩展已获授权。准备好后，点击「开启应用分流」。"
            } catch {
                guard !Task.isCancelled else { return }
                extensionStatus = .unknown
                failed = true
                feedback = Self.message(error)
            }
            preparing = false
            job = nil
            phase = .idle
        }
    }

    /// One task owns begin, renewals and unwind. Cancellation cannot race a
    /// late preferences write with removal, or start a second generation.
    func start(_ workspace: ExternalProfileWorkspace, review: ApplicationReview,
               current: @escaping @MainActor () async throws -> ApplicationSelection) {
        guard let port, authorized, !checkingExtension, phase == .idle, pending == nil else { return }
        let selection: ApplicationSelection
        do { selection = try ApplicationSelection(workspace) }
        catch { failed = true; feedback = Self.message(error); return }
        guard selection == review.selection, review.ready, review.groups.map(\.id) == selection.rules.map(\.id) else {
            failed = true
            feedback = ApplicationSplitFailure.changed.message
            return
        }
        self.selection = selection
        sourceHits = []
        respondingFlows = []
        var slot = 0
        for group in review.groups {
            assignments[group.id] = group.delivery
            components[group.id] = group.selected.map { component in
                defer { slot += 1 }
                return ComponentRow(id: slot, name: component.name)
            }
        }
        phase = .starting
        feedback = nil
        failed = false
        report = nil
        unverifiedSources = 0
        job = Task {
            var failure: String?
            do {
                guard try await port.inspect() == nil else { throw ApplicationSplitFailure.ownership }
                try Task.checkCancellation()
                let initial = try await path()
                guard let index = initial.link.linkIndex else { throw ApplicationSplitFailure.network }
                let fresh = try await resolve(selection)
                let plan = try review.rechecked(fresh, interfaceIndex: index)
                guard plan.interfaceIndex == index, plan.applications.map(\.identifier) == selection.rules.compactMap(\.applicationIdentifier) else {
                    throw ApplicationSplitFailure.changed
                }
                try Task.checkCancellation()
                let status = (try? await port.extensionStatus()) ?? .unknown
                try Task.checkCancellation()
                extensionStatus = status
                guard status == .enabled else {
                    authorized = false
                    throw ApplicationSplitFailure.approval
                }
                guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                guard try await path() == initial else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                guard ApplicationScopeClient.markerAbsent else { throw ApplicationSplitFailure.scopeRecovery }
                let id = UUID()
                let began = ContinuousClock.now
                var granted: Set<UInt32> = []
                if plan.scoped {
                    let client = ApplicationScopeClient(id: id, index: index)
                    scope = client
                    scopeSeconds = 108
                    try await client.send([])
                    granted.insert(try IPv4Address(ExternalIPv4PathProbe.Sample.upper.rawValue).rawValue)
                    try Task.checkCancellation()
                    guard try await path().matches(initial, granted: granted) else { throw ApplicationSplitFailure.network }
                }
                try await port.checkDirectPath(initial, scoped: plan.scoped, handshake: true)
                try Task.checkCancellation()
                guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                guard try await path().matches(initial, granted: granted) else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                pending = id
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                    reason: "保持应用分流期间的网络核查")
                try await port.start(id)
                var sequence: UInt64 = 0
                var batch: [UInt32] = []
                var nextReview = ContinuousClock.now
                while true {
                    try Task.checkCancellation()
                    if plan.scoped {
                        let remaining = Self.scopeRemaining(start: began, now: .now)
                        if remaining == 0 { break }
                        if scopeSeconds != remaining { scopeSeconds = remaining }
                        if scopeCount != granted.count { scopeCount = granted.count }
                    }
                    if sequence == 0 || !batch.isEmpty || ContinuousClock.now >= nextReview {
                        guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                        guard try await path().matches(initial, granted: granted) else { throw ApplicationSplitFailure.network }
                        guard plan.scoped != ApplicationScopeClient.markerAbsent else { throw ApplicationSplitFailure.scopeRecovery }
                        try Task.checkCancellation()
                        try await port.checkDirectPath(initial, scoped: plan.scoped, handshake: false)
                        nextReview = .now + .seconds(1)
                    }
                    try Task.checkCancellation()
                    let request = ApplicationFlowRequest(session: id, sequence: sequence, plan: sequence == 0 ? plan : nil, granted: batch)
                    let response = try await port.exchange(request)
                    try Task.checkCancellation()
                    report = try response.verified(for: request, plan: plan)
                    sourceHits = response.sourceHits
                    respondingFlows = response.respondingFlows
                    unverifiedSources = response.unverifiedSources
                    if response.stoppedForFailures { throw ApplicationSplitFailure.repeatedFailures }
                    batch = response.requested
                    if let scope {
                        guard batch.allSatisfy({ ExternalPlanner.publicApplicationHost(IPv4Address(rawValue: $0)) }),
                              granted.union(batch).count <= 48 else { throw ApplicationSplitFailure.scopeUnavailable }
                        try await scope.send(batch)
                        granted.formUnion(batch)
                        try Task.checkCancellation()
                    }
                    phase = .running
                    sequence += 1
                    if batch.isEmpty { try await Task.sleep(for: plan.scoped ? .milliseconds(180) : .seconds(2)) }
                }
            } catch {
                if !Task.isCancelled { failure = Self.message(error) }
            }
            // Cleanup starts in an uncancelled task even on quit / sleep.
            finish(failure: failure)
        }
    }

    func stop() {
        if phase == .authorizing {
            job?.cancel()
            job = nil
            preparing = false
            feedback = nil
            phase = .idle
            return
        }
        guard canStop else { return }
        phase = .stopping
        job?.cancel()
    }

    func recover() {
        guard phase == .recovery || phase == .idle, port != nil else { return }
        finish(failure: nil)
    }

    private func finish(failure: String?) {
        guard let port else { return }
        phase = .stopping
        let id = pending
        job = Task {
            defer {
                job = nil
                selection = nil
                components = [:]
                assignments = [:]
                sourceHits = []
                respondingFlows = []
                scopeSeconds = nil
                scopeCount = 0
                if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
            }
            do {
                var cleanupError: Error?
                if let id {
                    do { try await port.remove(id) } catch { cleanupError = error }
                }
                if let client = scope {
                    scope = nil
                    do { try await client.close() } catch { cleanupError = ApplicationSplitFailure.scopeRecovery }
                }
                if let cleanupError { throw cleanupError }
                guard ApplicationScopeClient.markerAbsent else { throw ApplicationSplitFailure.scopeRecovery }
                guard try await port.inspect() == nil else { throw ApplicationSplitFailure.ownership }
                pending = nil
                failed = failure != nil
                feedback = failure ?? (id == nil ? "已确认没有待清理的应用代理配置。" :
                    "已关闭应用分流并核对代理配置。请重新打开测试应用，确认已恢复原网络。")
                phase = .idle
            } catch {
                feedback = "无法确认已清理。请保留记录并重新检查。\(Self.message(error))"
                phase = .recovery
            }
        }
    }

    private static func message(_ error: Error) -> String {
        if let failure = error as? ApplicationSplitFailure { return failure.message }
        if (error as? CocoaError)?.code == .fileReadTooLarge { return ApplicationSplitFailure.capacity.message }
        if error is ExternalProfileError { return ApplicationSplitFailure.changed.message }
        if case ApplicationFlowError.unavailable = error { return ApplicationSplitFailure.interfaceMissing.message }
        if error is ScopedChannel.Failure { return ApplicationSplitFailure.scopeUnavailable.message }
        if error is ApplicationFlowError { return ApplicationSplitFailure.response.message }
        return "操作未完成。请检查系统授权、应用版本及原 VPN 状态。"
    }
}
#endif
