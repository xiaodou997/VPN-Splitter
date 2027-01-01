// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import Combine
import OSLog
import ServiceManagement
import SwiftUI
import ExternalCore
import ExternalControl
import PolicyCore
import ExternalFlowWire

enum ApplicationSplitFailure: Error {
    case orderConflict, web
    case ipv6Unavailable
    case conflict, unsupported, missing, changed, network, ownership, approval, install, response, timeout, capacity, bindings
    case vpnMissing, ambiguous, restart, cancelled, invalidExtension, interfaceMissing, restricted, names
    case originalRoute, noDirectRoute, handshake, repeatedFailures, scopeRecovery, leftover, signer, removal, checkRefused, configurationRefused, regions
    var message: String {
        switch self {
        case .web: L("网页域名识别未能启动或续期。请确认扩展已更新，或在「设置 → 高级」关闭网页域名识别后重试。")
        case .orderConflict: L("组件设置中有应用指定了跟随原 VPN。请在「设置 → 高级 → 组件」取消该指定，再按顺序分流。")
        case .ipv6Unavailable: L("无法确认原 VPN 和物理网卡的 IPv6 路径，或扩展没有确认规则。分流已停止。可以在「设置 → 高级」关闭 IPv6 分流，再用 IPv4。")
        case .checkRefused: L("开启前要试着直接连接 223.5.5.5，但系统正用它做 DNS，或另有程序指定了它走哪条路，所以没有开启。请换一个 DNS 后再试。")
        case .configurationRefused: L("macOS 没有添加代理配置，所以没有开启。请再开启一次，并在系统窗口里点「允许」。")
        case .removal: L("macOS 没有移除网络扩展。请重试；仍不行时重启这台 Mac 再试。")
        case .regions: L("这个版本的地区数据不完整，不能按地区分流。请重新安装完整的 VPN Splitter，或先关掉清单里的地区。")
        case .signer: L("有应用换了开发者签名。请先从清单移除它，确认来源后再重新添加。")
        case .scopeRecovery: L("上次的临时设置还没有清理完。请点「检查并清理」。")
        case .leftover: L("有些临时设置被其他程序改过，所以没有动。请在方便时重启这台 Mac，重启后它们就没有了。在那之前不能分流，原来的 VPN 可以照常使用。")
        case .originalRoute: L("无法确认其他流量仍走原来的 VPN，所以没有继续。请检查原来的 VPN。")
        case .noDirectRoute: L("当前网络不能绕过 VPN 直接连接，现在都走原来的 VPN。请检查网络，或换一个网络再试。")
        case .handshake: L("试着直接连接 223.5.5.5 没有成功，所以没有开启。现在都走原来的 VPN。请检查网络后重试。")
        case .repeatedFailures: L("直接连接时连续失败，已经关闭。现在都走原来的 VPN，请重新加载网页。")
        case .names: L("没有办法回答以 *. 开头的域名，所以没有开启。请再试一次。")
        case .vpnMissing: L("没有检测到原来的 VPN。请先在它的应用里连接。")
        case .ambiguous: L("同时检测到多个 VPN 或多个网络，无法确定用哪个，所以没有开启。请只保留一个。")
        case .restart: L("macOS 要求重启才能使用网络扩展。重启后请再开启一次。")
        case .cancelled: L("已取消系统授权，清单已保留。")
        case .invalidExtension: L("系统没有接受网络扩展。请从「应用程序」重新安装完整的 VPN Splitter，不要关闭系统保护。")
        case .restricted: L("此 Mac 的系统策略禁止启用该网络扩展。请联系管理员。")
        case .interfaceMissing: L("没有找到可以直接连接的网络。请检查 Wi-Fi 或有线网络后重试。")
        case .conflict: L("请先退出其他版本的 VPN Splitter，并在那个版本里检查上次是否已正常关闭。")
        case .unsupported: L("请先在清单里打开至少一个应用或地区。")
        case .capacity: L("选中的组件太多。请减少几个应用，或在高级设置里减少组件。")
        case .bindings: L("有几个应用共用同一个组件，无法区分。请只保留其中一个应用，或在高级设置里改选组件。")
        case .missing: L("应用标识缺失或重复，请检查标出的规则。")
        case .changed: L("清单或应用刚刚有变化，请重试。")
        case .network: L("无法确认原来的 VPN 和当前网络，或网络刚刚有变化。请检查 VPN 后重试。")
        case .ownership: L("系统里有另一份分流配置，不确定是不是本应用留下的。请先退出其他版本的 VPN Splitter。")
        case .approval: L("网络扩展还没有获准。请在系统设置里允许 VPN Splitter，然后重新开启。")
        case .install: L("请从「应用程序」打开 VPN Splitter。")
        case .response: L("网络扩展没有确认收到清单，已停止。请重试。")
        case .timeout: L("网络扩展没有及时回应。请重试；仍不行时检查系统权限。")
        }
    }
}

/// The switched-on applications and regions of one list, as they were saved.
struct ApplicationSelection: Equatable, Sendable {
    let sourceList: SplitList
    let revision: UUID
    /// Of the list. The chosen components are remembered under it.
    let list: UUID
    /// The applications.
    let rules: [ExternalSavedRule]
    /// Countries and regions, which count for every application (ADR-RULE-GEO-01).
    let regions: [ExternalSavedRule]
    let dual: Bool
    let order: [ExternalSavedRule]
    let way: SplitWay
    let destinations: [ExternalSavedRule]
    var entries: [ExternalSavedRule] { order.isEmpty ? rules + regions + destinations : order }

    init(_ saved: SavedSplitList, dual: Bool = false) throws {
        // The IPv6 proxy shares website selection with SiteSplit but receives only addresses.
        sourceList = try saved.list.validated()
        let enabled = sourceList.enabledRules
        way = saved.way
        order = saved.list.needsOrdering(saved.way) ? enabled : []
        var selected = enabled.filter { $0.kind == .application }
        var places = enabled.filter { $0.kind == .region }
        if !order.isEmpty {
            var seen = Set<String>()
            places = places.filter { seen.insert($0.target).inserted }
            for row in order {
                guard let app = row.routing?.application else { continue }
                if let existing = selected.first(where: { $0.applicationIdentifier == app.identifier }) {
                    guard existing.target == app.name else { throw ApplicationSplitFailure.changed }
                } else { selected.append(app.rule(row.id)) }
            }
        }
        regions = places
        self.dual = dual
        destinations = dual ? enabled.filter { [.ipCIDR6, .domain, .domainSuffix].contains($0.kind) } : []
        guard dual || !enabled.contains(where: { $0.kind == .ipCIDR6 }) else { throw RuleInputError.ipv6Disabled }
        guard !selected.isEmpty || !regions.isEmpty || !destinations.isEmpty || !order.isEmpty else { throw ApplicationSplitFailure.unsupported }
        guard Set(regions.map(\.target)).count == regions.count else { throw ApplicationSplitFailure.regions }
        guard selected.count <= Self.maximumCount else { throw ApplicationSplitFailure.capacity }
        let ids = selected.compactMap(\.applicationIdentifier)
        guard Set(ids).count == selected.count,
              !ids.contains(where: { $0.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") }) else {
            throw ApplicationSplitFailure.missing
        }
        revision = saved.revision
        list = saved.list.id
        rules = selected
    }
    static let maximumCount = 64

    func inventory() async throws -> ApplicationReview {
        guard !rules.isEmpty else { return try ApplicationReview(selection: self, installed: []) }
        let apps = try await ExternalApplicationCatalog.shared.scan(verifying: Set(rules.compactMap(\.applicationIdentifier)))
        return try ApplicationReview(selection: self, installed: apps, defaults: .standard)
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

    /// Public addresses that leave directly without this app, above all the server of the VPN.
    /// Rows that the system copied for a connection of the past say nothing.
    var direct: [ApplicationFlowPlan.Network] {
        let rows = routes.filter {
            $0.usable && $0.interface == physical.interface && !$0.flags.contains("W") && $0.destination.prefixLength >= 8 &&
                ExternalPlanner.publicApplicationHost($0.destination.networkAddress)
        }
        // The narrowest first: they are the ones that a VPN adds for its own server.
        return Array(Set(rows.map(\.destination)).sorted { ($1.prefixLength, $0) < ($0.prefixLength, $1) }.map { .init(address: $0.networkAddress.rawValue, prefix: $0.prefixLength) }
            .prefix(ApplicationFlowPlan.directLimit))
    }

    /// DNS servers that an application could also reach itself, such as a browser with
    /// its own encrypted DNS. They keep the original path (ADR-EX-FLOW-16).
    var publicResolvers: [UInt32] {
        Array(dns.compactMap { try? IPv4Address($0) }.filter(ExternalPlanner.publicApplicationHost)
            .map(\.rawValue).prefix(ApplicationFlowPlan.resolverLimit))
    }
}

enum ApplicationExtensionStatus {
    case unknown, missing, disabled, waiting, enabled

    var label: String {
        switch self {
        case .unknown: L("授权状态未确认")
        case .missing: L("当前版本尚未获准")
        case .disabled: L("网络扩展已关闭")
        case .waiting: L("等待系统批准")
        case .enabled: L("网络扩展已启用")
        }
    }
}

@MainActor
protocol ApplicationProxyPort: AnyObject {
    func connections(_ query: LiveQuery) -> AsyncStream<Data>
    func extensionStatus() async throws -> ApplicationExtensionStatus
    func activate() async throws
    /// True when the system finishes the removal only after a restart.
    func deactivate() async throws -> Bool
    /// The session that the system still has, if any.
    func inspect() async throws -> UUID?
    /// `sites` already leave directly, so they say nothing about the original path.
    func checkDirectPath(_ path: ApplicationPath, scoped: Bool, sites: [IPv4CIDR], handshake: Bool) async throws
    /// The first time the system asks the user, and waits for as long as they need.
    /// `beside`: next to this app's own tunnel, and not next to the VPN of another application.
    func start(_ id: UUID, beside tunnel: Bool) async throws
    func startDualStack(_ id: UUID) async throws
    func startOrdered(_ id: UUID, beside: Bool, dual: Bool) async throws
    func exchange(_ request: ApplicationFlowRequest) async throws -> ApplicationFlowReply
    /// The configuration stays in the system, switched off, so that it asks only once.
    func end(_ id: UUID) async throws
    /// Takes the configuration out of the system, for an uninstall.
    func remove() async throws
}

extension ApplicationProxyPort {
    func connections(_ query: LiveQuery) -> AsyncStream<Data> { AsyncStream { $0.finish() } }
}

@MainActor
final class ApplicationSplit: ObservableObject {
    enum Phase { case idle, authorizing, starting, running, stopping, recovery }
    static let available: Bool = {
        #if VPN_APPLICATION_HOST
        return Bundle.main.bundleIdentifier == "io.github.xiaodou997.VPNSplitter.FlowProbe" &&
            Bundle.main.object(forInfoDictionaryKey: "VPNApplicationSplit") as? String == "Product1"
        #else
        return false
        #endif
    }()
    /// Well inside the 10 second leases of the extension and the route service.
    private static let hold: UInt32 = 1_000
    private static let recoveryKey = "applicationSplitPendingV1"
    @Published private(set) var phase: Phase = .idle { didSet { onChange?() } }
    var onChange: (() -> Void)?
    /// Why the last run or request ended by itself; nil when it was asked to.
    private(set) var reason: (any Error)?
    @Published private(set) var feedback: String?
    @Published private(set) var report: ExternalFlowProbeReport?
    @Published private(set) var selection: ApplicationSelection?
    struct ComponentRow: Identifiable {
        let id: Int
        let name: String
    }
    private(set) var components: [UUID: [ComponentRow]] = [:]
    private(set) var assignments: [UUID: ApplicationFlowPlan.Delivery] = [:]
    @Published private(set) var orderedHits: [Int]?
    private static let webKey = "splitWebRecognition"
    @Published private(set) var webRecognition: Bool
    func setWebRecognition(_ enabled: Bool) {
        guard phase == .idle, webRecognition != enabled else { return }
        defaults.set(enabled, forKey: Self.webKey)
        webRecognition = enabled
    }
    @Published private(set) var webCounts: WebCounts?
    @Published private(set) var webQueries = 0
    private static let dnsKey = "splitSelectedDNSByPlanV1"
    private static let ipv6Key = "splitIPv6Enabled"
    @Published private(set) var dnsCounts: DNSCounts?
    @Published private var dnsKeys: [String: [String]] {
        didSet {
            if dnsKeys.isEmpty { defaults.removeObject(forKey: Self.dnsKey) }
            else { defaults.set(dnsKeys, forKey: Self.dnsKey) }
        }
    }

    func savedDNS(for list: SplitList) -> Set<String> {
        guard let keys = dnsKeys[list.id.uuidString], keys.count <= Wildcard.maximum else { return [] }
        let allowed = Set(keys)
        return SelectedDNS.choices(list).filter { name in
            OrderedRules.names(name)?.first.map(allowed.contains) == true
        }
    }

    func chooseDNS(_ bases: Set<String>, for list: SplitList) throws {
        guard phase == .idle, webRecognition else { throw ExternalProfileError.busy }
        guard !bases.isEmpty else { dnsKeys[list.id.uuidString] = nil; return }
        let selection = try SelectedDNS(list, bases: bases)
        let keys = selection.bases.compactMap { OrderedRules.names($0)?.first }
        guard keys.count == bases.count else { throw ExternalProfileError.invalidRules }
        dnsKeys[list.id.uuidString] = keys.sorted()
    }

    func pruneDNS(_ lists: SplitLists) {
        guard !dnsKeys.isEmpty else { return }
        let active = [lists.except] + (lists.library?.plans.filter { $0.way == .except }.map(\.list) ?? [])
        var kept: [String: [String]] = [:]
        for list in active {
            let keys = savedDNS(for: list).compactMap { OrderedRules.names($0)?.first }.sorted()
            if !keys.isEmpty { kept[list.id.uuidString] = keys }
        }
        if kept != dnsKeys { dnsKeys = kept }
    }

    func setIPv6(_ enabled: Bool) {
        guard phase == .idle else { return }
        routes.ipv6.enabled = enabled
        defaults.set(enabled, forKey: Self.ipv6Key)
    }
    var directDNS: PhysicalDNS.Send?
    var webServices: NameServices = .system
    private var web: OrderedWebSession?
    @Published private(set) var sourceHits: [Int] = []
    @Published private(set) var ipv6ApplicationHits: [Int] = []
    @Published private(set) var respondingFlows: [Int] = []

    func hits(_ row: ComponentRow) -> Int { sourceHits.indices.contains(row.id) ? sourceHits[row.id] : 0 }
    func hits6(_ row: ComponentRow) -> Int { ipv6ApplicationHits.indices.contains(row.id) ? ipv6ApplicationHits[row.id] : 0 }
    func responses(_ row: ComponentRow) -> Int {
        respondingFlows.indices.contains(row.id) ? respondingFlows[row.id] : 0
    }
    var observedSystemFlows: Int {
        assignments.filter { $0.value == .system }.keys.reduce(0) { sum, id in
            sum + (components[id] ?? []).reduce(0) { $0 + hits($1) }
        }
    }
    @Published private(set) var ipv6Unavailable = false
    @Published private(set) var unverifiedSources = 0
    @Published private(set) var scopeCount = 0
    @Published private(set) var serviceStatus: SMAppService.Status = .notRegistered
    @Published private(set) var changingService = false { didSet { onChange?() } }
    var serviceAllowed: Bool { !Self.available || serviceStatus == .enabled }
    var serviceLabel: String {
        switch serviceStatus {
        case .enabled: L("已允许，开启分流时自动运行")
        case .requiresApproval: L("请在系统设置的「登录项与扩展」中允许后台运行")
        case .notRegistered: L("首次开启时申请系统授权")
        case .notFound: RouteServiceClient.hasServiceFiles ? L("等待首次注册") : L("服务组件缺失，请重新安装 VPN Splitter")
        @unknown default: L("状态未知，请刷新")
        }
    }
    func checkService() {
        guard Self.available, phase == .idle, !routes.isOpen, !checkingExtension, !changingService, pending == nil else { return }
        changingService = true
        Task {
            defer { changingService = false }
            do {
                defer { serviceStatus = RouteServiceClient.status }
                if RouteEnvironment.recoveryMarkerAbsent { try await RouteServiceClient.registerAgainIfUpdated() }
                try await RouteServiceClient.checkConnection()
                feedback = L("后台服务正常。")
                failed = false
            } catch {
                failed = true
                feedback = Self.message(error)
            }
        }
    }

    func manageService(remove: Bool) {
        guard Self.available, phase == .idle, !routes.isOpen, !checkingExtension, !changingService, pending == nil else { return }
        changingService = true
        Task {
            defer {
                serviceStatus = RouteServiceClient.status
                changingService = false
                authorized = serviceStatus == .enabled && extensionStatus == .enabled
            }
            do {
                if remove {
                    guard RouteEnvironment.recoveryMarkerAbsent, try await port?.inspect() == nil else {
                        throw ApplicationSplitFailure.scopeRecovery
                    }
                    try await RouteServiceClient.unregister()
                } else { try RouteServiceClient.register() }
                failed = false
                reason = nil
                feedback = remove ? L("已移除后台服务，清单已保留。") : L("后台服务已允许。")
            } catch {
                failed = true
                reason = error
                feedback = Self.message(error)
                if error as? RouteServiceError == .permission { openExtensionSettings() }
            }
        }
    }
    @Published private(set) var authorized = false
    @Published private(set) var extensionStatus: ApplicationExtensionStatus = .unknown
    @Published private(set) var checkingExtension = false
    @Published private(set) var preparing = false
    @Published private(set) var failed = false
    let port: (any ApplicationProxyPort)?
    let routes: RouteSession
    /// Whether this start put the applications into the shared session.
    private var joined = false
    private let defaults: UserDefaults
    private let resolve: @MainActor (ApplicationSelection) async throws -> ApplicationReview
    private let changes: (any ExternalChangeCounting)?
    private let regions: RegionCatalog?
    private var sleepSubscription: AnyCancellable?
    private var launchSubscription: AnyCancellable?
    private var activity: NSObjectProtocol?
    private var job: Task<Void, Never>?
    var liveSession: UUID? {
        guard phase == .running, selection?.order.isEmpty == false else { return nil }
        return pending
    }

    private var pending: UUID? {
        get { defaults.string(forKey: Self.recoveryKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue { defaults.set(newValue.uuidString, forKey: Self.recoveryKey) }
            else { defaults.removeObject(forKey: Self.recoveryKey) }
        }
    }
    var locked: Bool { phase != .idle && phase != .authorizing }
    var canStop: Bool { phase == .starting || phase == .running }
    static var extensionSettingsPath: String { L("系统设置 → 通用 → 登录项与扩展 → 网络扩展") }

    func openExtensionSettings() { SMAppService.openSystemSettingsLoginItems() }

    func refreshExtensionStatus() async {
        guard let port, !checkingExtension, phase == .idle else { return }
        checkingExtension = true
        defer { checkingExtension = false }
        let status = (try? await port.extensionStatus()) ?? .unknown
        guard phase == .idle else { return }
        extensionStatus = status
        if Self.available {
            serviceStatus = RouteServiceClient.status
            authorized = status == .enabled && serviceStatus == .enabled
            if authorized && feedback == Self.message(RouteServiceError.permission) {
                feedback = L("系统权限已就绪。")
                failed = false
            }
        } else if status != .enabled { authorized = false }
    }

    var status: String {
        switch phase {
        case .idle: L("应用分流已关闭")
        case .authorizing: preparing ? L("正在检查应用和网络") : L("等待系统授权")
        case .starting: L("正在开启应用分流")
        case .running: L("应用分流已开启")
        case .stopping: L("正在关闭并核对")
        case .recovery: L("上次关闭待核对")
        }
    }

    static var isOnlyInstance: Bool {
        let base = "io.github.xiaodou997.VPNSplitter"
        return [base, base + ".ExternalControl", base + ".FlowProbe"].allSatisfy({ identifier in
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .allSatisfy { $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }
        })
    }

    convenience init() {
        #if VPN_APPLICATION_HOST
        let driver: (any ApplicationProxyPort)? = Self.available ? NativeApplicationProxy() : nil
        #else
        let driver: (any ApplicationProxyPort)? = nil
        #endif
        let reader = ExternalSystemReader()
        let changes = driver == nil ? nil : ExternalNetworkChanges()
        self.init(port: driver, defaults: .standard, changes: changes, routes: RouteSession(.system {
            guard Self.isOnlyInstance else { throw ApplicationSplitFailure.conflict }
            var info = stat()
            guard lstat("/private/var/run/io.github.xiaodou997.VPNSplitter.ExternalLease/active", &info) == -1,
                  errno == ENOENT else { throw ApplicationSplitFailure.conflict }
            guard let observation = try? await reader.capture() else { throw ApplicationSplitFailure.network }
            return observation
        }), resolve: { try await $0.inventory() })
        if driver != nil {
            sleepSubscription = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in Task { @MainActor in self?.stop() } }
            // Another version of this app is part of what a review looks for.
            launchSubscription = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
                .sink { [weak changes] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if app?.bundleIdentifier?.hasPrefix("io.github.xiaodou997.VPNSplitter") == true { changes?.note() }
                }
        }
    }

    init(port: (any ApplicationProxyPort)?, defaults: UserDefaults, changes: (any ExternalChangeCounting)? = nil,
         routes: RouteSession, regions: RegionCatalog? = .bundled,
         resolve: @escaping @MainActor (ApplicationSelection) async throws -> ApplicationReview) {
        self.regions = regions
        self.port = port
        self.defaults = defaults
        dnsKeys = defaults.dictionary(forKey: Self.dnsKey) as? [String: [String]] ?? [:]
        routes.ipv6.enabled = defaults.bool(forKey: Self.ipv6Key)
        webRecognition = defaults.object(forKey: Self.webKey) as? Bool ?? true
        self.changes = changes
        self.routes = routes
        self.resolve = resolve
        if port != nil && pending != nil { phase = .recovery }
    }

    func dismiss() {
        guard phase == .idle else { return }
        feedback = nil
    }

    /// WireGuard runs in the same extension and needs nothing else from this part.
    func requireExtension(_ asking: @MainActor () -> Void) async throws {
        guard let port, phase == .idle else { throw ApplicationSplitFailure.approval }
        if (try? await port.extensionStatus()) != .enabled {
            asking()
            try await port.activate()
        }
        extensionStatus = .enabled
    }

    func activate(_ list: SavedSplitList, consent: Bool) {
        guard let port, consent, !changingService, !checkingExtension, phase == .idle, pending == nil else { return }
        let selection: ApplicationSelection
        do { selection = try ApplicationSelection(list, dual: routes.ipv6.active) }
        catch { failed = true; reason = error; feedback = Self.message(error); return }
        reason = nil
        phase = .authorizing
        authorized = false
        preparing = true
        feedback = nil
        failed = false
        job = Task {
            do {
                try Task.checkCancellation()
                let original = try await routes.original()
                try Task.checkCancellation()
                guard let index = original.link.linkIndex else { throw ApplicationSplitFailure.network }
                var inventory = try await resolve(selection)
                for i in inventory.groups.indices {
                    inventory.groups[i].chosen = Set(inventory.groups[i].candidates.filter { $0.kind == "main" })
                }
                _ = try inventory.plan(interfaceIndex: index, ipv6Tunnel: selection.dual ? original.vpn.linkIndex : nil)
                guard try await routes.matches(original) else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                preparing = false
                let needsExtension = Self.available ? (try? await port.extensionStatus()) != .enabled : true
                if needsExtension {
                    try await port.activate()
                }
                try Task.checkCancellation()
                extensionStatus = .enabled
                if Self.available {
                    defer { serviceStatus = RouteServiceClient.status }
                    try RouteServiceClient.register()
                }
                authorized = true
                feedback = L("系统权限已就绪。")
            } catch {
                guard !Task.isCancelled else { return }
                if error as? RouteServiceError == .permission { openExtensionSettings() }
                if !(error is RouteServiceError) { extensionStatus = .unknown }
                failed = true
                reason = error
                feedback = Self.message(error)
            }
            preparing = false
            job = nil
            phase = .idle
        }
    }

    /// One task owns begin, renewals and unwind. Cancellation cannot race a
    /// late preferences write with removal, or start a second generation.
    /// Without a `review` the saved or suggested components are used, on the same
    /// inventory whose signatures this start has just checked.
    func start(_ list: SavedSplitList, review: ApplicationReview? = nil,
               current: @escaping @MainActor () async throws -> ApplicationSelection) {
        guard let port, authorized, !changingService, !checkingExtension, phase == .idle, pending == nil else { return }
        let selection: ApplicationSelection
        do {
            selection = try ApplicationSelection(list, dual: routes.ipv6.active)
            guard selection.regions.allSatisfy({ regions?.has($0.target) == true }) else { throw ApplicationSplitFailure.regions }
        } catch { failed = true; reason = error; feedback = Self.message(error); return }
        if let review {
            guard selection == review.selection, review.ready, review.groups.map(\.id) == selection.rules.map(\.id) else {
                failed = true
                reason = ApplicationSplitFailure.changed
                feedback = ApplicationSplitFailure.changed.message
                return
            }
            show(review)
        }
        let bases = webRecognition && selection.way == .except ? savedDNS(for: selection.sourceList) : []
        let dns: SelectedDNS?
        do { dns = bases.isEmpty ? nil : try SelectedDNS(selection.sourceList, bases: bases) }
        catch { failed = true; reason = error; feedback = Self.message(error); return }
        self.selection = selection
        sourceHits = []
        orderedHits = nil
        ipv6ApplicationHits = []
        respondingFlows = []
        reason = nil
        phase = .starting
        changes?.start()
        feedback = nil
        failed = false
        report = nil
        unverifiedSources = 0
        ipv6Unavailable = false
        job = Task {
            var failure: (any Error)?
            do {
                guard try await port.inspect() == nil else { throw ApplicationSplitFailure.ownership }
                try Task.checkCancellation()
                let initial = try await routes.original()
                guard let index = initial.link.linkIndex else { throw ApplicationSplitFailure.network }
                let generation = routes.ipv6.generation
                let watchesWildcards = selection.destinations.contains { $0.kind == .domainSuffix }
                let tunnel6 = selection.dual ? initial.vpn.linkIndex : nil
                guard !selection.dual || (generation != nil && tunnel6 != nil) else { throw ApplicationSplitFailure.ipv6Unavailable }
                web = try webRecognition ? OrderedWebSession(selection, tunnel: initial.vpn.linkIndex, services: webServices,
                                                             selectedDNS: dns, direct: directDNS) : nil
                let fresh = try await resolve(selection)
                let checked: ApplicationFlowPlan
                if let review { checked = try review.rechecked(fresh, interfaceIndex: index, ipv6Tunnel: tunnel6) }
                else {
                    var automatic = fresh
                    try automatic.settle(from: defaults)
                    checked = try automatic.plan(interfaceIndex: index, ipv6Tunnel: tunnel6)
                    show(automatic)
                }
                let usesIPv4 = checked.order != nil || !checked.applications.isEmpty || !checked.regions.isEmpty
                let needsService = usesIPv4 && routes.needsScopedHosts(index)
                let byRegion = !checked.regions.isEmpty || checked.order != nil
                let plan = ApplicationFlowPlan(applications: checked.applications, regions: checked.regions, interfaceIndex: checked.interfaceIndex,
                                               scoped: needsService, resolvers: needsService || byRegion ? initial.publicResolvers : [],
                                               direct: byRegion ? initial.direct : [], ipv6Tunnel: tunnel6, order: checked.order)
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
                guard try await routes.matches(initial) else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                guard routes.markerAsExpected else { throw ApplicationSplitFailure.scopeRecovery }
                let id = UUID()
                if plan.scoped {
                    let opened = try await routes.join(.applications)
                    joined = true
                    guard opened == initial else { throw ApplicationSplitFailure.network }
                    try Task.checkCancellation()
                    guard try await routes.change(add: [RouteSession.anchor], release: []).isEmpty else {
                        throw ApplicationSplitFailure.checkRefused
                    }
                    try Task.checkCancellation()
                    guard try await routes.matches(initial) else { throw ApplicationSplitFailure.network }
                }
                try await routes.steady { sites in
                    if usesIPv4 { try await port.checkDirectPath(initial, scoped: plan.scoped, sites: sites, handshake: true) }
                }
                try Task.checkCancellation()
                guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                guard try await routes.matches(initial) else { throw ApplicationSplitFailure.network }
                try Task.checkCancellation()
                pending = id
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                    reason: L("保持应用分流期间的网络核查"))
                try await start(id, with: port, dual: selection.dual, ordered: checked.order != nil)
                var sequence: UInt64 = 0
                var batch: [UInt32] = [], refused: [UInt32] = []
                var rearmAfterReceipt = false
                var supportsWebReferences = false
                var reviews = ExternalReviewSchedule(interval: .seconds(1))
                while true {
                    try Task.checkCancellation()
                    let held = routes.hosts.count
                    if scopeCount != held { scopeCount = held }
                    let now = ContinuousClock.now, seen = changes?.count
                    // The route service has just read the table back for a new batch.
                    // Read it here only after a change, or now and then without one.
                    if reviews.due(at: now, count: seen) {
                        guard try await current() == selection else { throw ApplicationSplitFailure.changed }
                        guard try await routes.matches(initial) else { throw ApplicationSplitFailure.network }
                        reviews.reviewed(at: now, count: seen)
                    }
                    // A few system calls: cheap enough for every round.
                    if plan.scoped { try routes.require(.applications) }
                    guard routes.markerAsExpected else { throw ApplicationSplitFailure.scopeRecovery }
                    try Task.checkCancellation()
                    try await routes.steady { sites in
                        if usesIPv4 { try await port.checkDirectPath(initial, scoped: plan.scoped, sites: sites, handshake: false) }
                    }
                    try Task.checkCancellation()
                    // The extension keeps this message until a connection needs an
                    // address, so a new one does not wait for the next round.
                    guard generation == routes.ipv6.generation else { throw ApplicationSplitFailure.changed }
                    if sequence > 0 { try await web?.tick(routes) }
                    let snapshot = selection.dual ? routes.ipv6.snapshot : nil
                    // Don't keep a DNS answer waiting for an unrelated route request.
                    // Always rearm the normal hold before another immediate receipt.
                    let canHold = plan.scoped && sequence > 0
                    let immediate = canHold && !rearmAfterReceipt && web?.needsReceipt == true
                    let hold: UInt32 = web != nil ? 250 : watchesWildcards ? 400 : Self.hold
                    let reference = supportsWebReferences ? web?.confirmedReference : nil
                    let request = ApplicationFlowRequest(session: id, sequence: sequence, plan: sequence == 0 ? plan : nil,
                                                         granted: batch, refused: refused,
                                                         hold: canHold && !immediate ? hold : nil,
                                                         ipv6: snapshot, web: reference == nil ? web?.snapshot : nil,
                                                         webReference: reference)
                    let asked = ContinuousClock.now
                    let response: ApplicationFlowReply
                    do { response = try await port.exchange(request) }
                    catch where selection.dual && !Task.isCancelled { throw ApplicationSplitFailure.ipv6Unavailable }
                    catch where web != nil && !Task.isCancelled { throw ApplicationSplitFailure.web }
                    try Task.checkCancellation()
                    if web != nil, response.webCounts == nil || (selection.dual && response.webCounts?.confirmedIPv6 == nil) {
                        throw ApplicationSplitFailure.web
                    }
                    show(try response.verified(for: request, plan: plan), response)
                    if let web {
                        if let sent = request.web?.reference ?? request.webReference { web.acknowledge(sent) }
                        if sequence == 0 {
                            supportsWebReferences = response.supportsWebReferences == true
                            try await web.start(routes, baseline: initial)
                        }
                        if dnsCounts != web.dnsCounts { dnsCounts = web.dnsCounts }
                        if webQueries != web.queries { webQueries = web.queries }
                    }
                    if let snapshot, let generation, !routes.ipv6.ready {
                        routes.ipv6.acknowledge(snapshot, generation: generation)
                        objectWillChange.send()
                        onChange?()
                    }
                    if response.stoppedForFailures { throw ApplicationSplitFailure.repeatedFailures }
                    batch = response.requested
                    refused = []
                    let empty = batch.isEmpty && response.released.isEmpty
                    if plan.scoped && !(immediate && empty) {
                        guard batch.allSatisfy({ ExternalPlanner.publicApplicationHost(IPv4Address(rawValue: $0)) }),
                              routes.hosts.isSuperset(of: response.released) else { throw RouteServiceError.rejected }
                        // Also with nothing to change: every round keeps the session alive.
                        refused = try await routes.change(add: batch, release: response.released)
                        batch.removeAll(where: refused.contains)
                        try Task.checkCancellation()
                    }
                    try Task.checkCancellation()
                    if phase != .running && (web?.ready ?? true) { phase = .running }
                    sequence += 1
                    // The extra empty receipt has no route work. The web listener
                    // renewed the service if due in tick(), and the next hold starts now.
                    rearmAfterReceipt = immediate
                    if empty && !immediate {
                        // Only an answer that came back early leaves anything to wait for.
                        let pause = (web != nil || plan.scoped ? .milliseconds(180) : watchesWildcards ? .milliseconds(400) : .seconds(2)) - (ContinuousClock.now - asked)
                        if pause > .zero { try await Task.sleep(for: pause) }
                    }
                }
            } catch {
                if error is RouteServiceError {
                    serviceStatus = RouteServiceClient.status
                    if error as? RouteServiceError == .permission || serviceStatus != .enabled { authorized = false }
                }
                if !Task.isCancelled { failure = error }
            }
            // Cleanup starts in an uncancelled task even on quit / sleep.
            finish(failure: failure)
        }
    }

    /// The route service ends a session that is silent for 10 seconds, and the user may
    /// take longer for the system's question. A cancelled start lets the session go.
    private func start(_ id: UUID, with port: any ApplicationProxyPort, dual: Bool, ordered: Bool) async throws {
        let alive = Task {
            while true {
                try await Task.sleep(for: .seconds(1))
                try await routes.keepAlive()
            }
        }
        defer { alive.cancel() }
        try await withTaskCancellationHandler {
            if ordered { try await port.startOrdered(id, beside: false, dual: dual) }
            else if dual { try await port.startDualStack(id) }
            else { try await port.start(id, beside: false) }
        } onCancel: { alive.cancel() }
    }

    private func show(_ review: ApplicationReview) {
        var slot = 0
        for group in review.groups {
            assignments[group.id] = group.delivery
            components[group.id] = group.selected.map { component in
                defer { slot += 1 }
                return ComponentRow(id: slot, name: component.name)
            }
        }
        // Behind the applications, each with one count of its own.
        for rule in review.selection.regions {
            components[rule.id] = [ComponentRow(id: slot, name: rule.text)]
            slot += 1
        }
    }

    /// Every write redraws the views that observe this object, also with an equal value.
    private func show(_ latest: ExternalFlowProbeReport, _ response: ApplicationFlowReply) {
        if response.ipv6Unavailable == true, !ipv6Unavailable { ipv6Unavailable = true }
        if report != latest { report = latest }
        if orderedHits != response.orderedHits { orderedHits = response.orderedHits }
        if webCounts != response.webCounts { webCounts = response.webCounts }
        if sourceHits != response.sourceHits { sourceHits = response.sourceHits }
        let six = response.ipv6ApplicationHits ?? []
        if ipv6ApplicationHits != six { ipv6ApplicationHits = six }
        if respondingFlows != response.respondingFlows { respondingFlows = response.respondingFlows }
        if unverifiedSources != response.unverifiedSources { unverifiedSources = response.unverifiedSources }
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
        web?.cancelDirect()
        phase = .stopping
        job?.cancel()
    }

    func recover(audit: Bool = true) {
        guard phase == .recovery || phase == .idle, port != nil else { return }
        finish(failure: nil, audit: audit)
    }

    // MARK: Uninstall. The caller has ended everything before (ADR-DIST-UNINST-01).

    /// The system lists the configurations of this app only, so one that no session
    /// remembers is still ours to remove.
    func removeConfiguration() async throws {
        guard let port, phase == .idle || phase == .recovery else { throw ApplicationSplitFailure.install }
        if let id = try await port.inspect() { try await port.end(id) }
        try await port.remove()
    }
    /// True when the system finishes it only after a restart.
    func removeExtension() async throws -> Bool {
        guard let port else { throw ApplicationSplitFailure.install }
        let later = try await port.deactivate()
        extensionStatus = later ? .unknown : .missing
        authorized = false
        return later
    }
    func removeService() async throws {
        changingService = true
        defer {
            if Self.available { serviceStatus = RouteServiceClient.status }
            authorized = false
            changingService = false
        }
        try await routes.removeService()
    }

    /// The window only says what to do about it. The log also says which check failed, in
    /// fixed words and row shapes. No address, name or interface.
    private func log(_ failure: any Error) {
        let word = switch failure {
        case is ApplicationIssues: "applicationIdentity"
        case let failure as ApplicationSplitFailure: "\(failure)"
        case let failure as RouteServiceError: failure.rawValue
        case is ApplicationFlowError: "flow"
        case is ExternalError, is ExternalProfileError: "observation"
        default: "other"
        }
        let network = if case ApplicationSplitFailure.network = failure { routes.mismatch ?? "" } else { "" }
        Logger(subsystem: "io.github.xiaodou997.VPNSplitter", category: "applications")
            .notice("applications_ended phase=\(self.phase == .running ? "running" : "starting", privacy: .public) reason=\(word, privacy: .public) \(network, privacy: .public)")
    }

    private func finish(failure: (any Error)?, audit: Bool = false) {
        guard let port else { return }
        if let failure { log(failure) }
        reason = failure
        web?.cancelDirect()
        phase = .stopping
        changes?.stop()
        let id = pending
        job = Task {
            defer {
                job = nil
                selection = nil
                components = [:]
                assignments = [:]
                sourceHits = []
                orderedHits = nil
                web = nil
                webCounts = nil
                webQueries = 0
                dnsCounts = nil
                ipv6ApplicationHits = []
                respondingFlows = []
                scopeCount = 0
                if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
            }
            do {
                var cleanupError: Error?
                do { try await web?.stop(routes) } catch { cleanupError = error }
                if let id {
                    do { try await port.end(id) } catch { cleanupError = error }
                }
                if joined {
                    joined = false
                    do { try await routes.leave(.applications) } catch { cleanupError = error }
                }
                if audit { try await routes.audit() }
                if let cleanupError { throw cleanupError }
                guard routes.markerAsExpected else { throw ApplicationSplitFailure.scopeRecovery }
                guard try await port.inspect() == nil else { throw ApplicationSplitFailure.ownership }
                pending = nil
                failed = failure != nil
                feedback = failure.map { Self.message($0) } ?? (id == nil ? L("已确认没有待清理的应用代理配置。") :
                    L("已关闭，都重新走原来的 VPN。"))
                phase = .idle
            } catch {
                feedback = Self.message(error)
                phase = .recovery
            }
        }
    }

    static func message(_ error: Error) -> String {
        if let issues = error as? ApplicationIssues { return issues.message }
        if let failure = error as? ApplicationSplitFailure { return failure.message }
        if (error as? CocoaError)?.code == .fileReadTooLarge { return ApplicationSplitFailure.capacity.message }
        if error is ExternalProfileError { return ApplicationSplitFailure.changed.message }
        if case ApplicationFlowError.unavailable = error { return ApplicationSplitFailure.interfaceMissing.message }
        if let issue = error as? RouteServiceError {
            switch issue {
            case .permission: return L("请在系统设置的「登录项与扩展」中允许 VPN Splitter 在后台运行，然后重新开启。")
            case .registration: return L("macOS 没有完成后台服务的注册。请在「设置 → 权限」里点后台服务的「启用」重试。")
            case .notInstalled: return L("没有找到后台服务，请从「应用程序」重新打开完整的 VPN Splitter。")
            case .identity: return L("无法验证后台服务的签名，请重新安装 VPN Splitter。")
            case .timedOut: return L("后台服务没有及时回应。请重试；仍不行时检查系统权限。")
            case .busy: return L("后台服务正被另一个 VPN Splitter 使用，请先退出它。")
            case .capacity: return L("同时直接连接的地址已达 \(RouteSession.hostLimit) 个上限。请少开几个连接后重试。")
            case .changed: return L("原来的 VPN 或网络有变化，已停止。请检查网络后重试。")
            case .cleanup: return ApplicationSplitFailure.scopeRecovery.message
            case .sites: return L("后台服务没有接受网站和 IP 清单，网络设置没有改动。请检查清单后重试。")
            case .outdated: return L("后台服务还是旧版本。请退出后重新打开 VPN Splitter 再试；仍不行时重启 Mac。")
            case .rejected: return L("后台服务拒绝了这次请求。请退出后重新打开 VPN Splitter 再试。")
            case .unavailable: return L("没有连上后台服务。请在「设置 → 权限」中检查后台服务。")
            }
        }
        if error is ApplicationFlowError { return ApplicationSplitFailure.response.message }
        return L("操作未完成。请检查系统授权、应用版本及原 VPN 状态。")
    }
}
#endif
