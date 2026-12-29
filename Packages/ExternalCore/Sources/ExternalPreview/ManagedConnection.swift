// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppCore
import ExternalCore
import CryptoKit
import SystemConfiguration
import ProviderConfiguration

/// What the product needs from the delivery layer, for either protocol.
@MainActor
protocol ManagedConnectionPort: AnyObject {
    var selectedProfile: ManagedProfileDescriptor? { get }
    var state: ManagedTunnelState { get }
    var changed: (@MainActor () -> Void)? { get set }
    func refresh() async throws
    func select(_ applications: [ManagedApplicationRule]) -> Bool
    func releaseApplications() async throws
    func save(configuration: Data, policyArchive: Data, binding: ManagedDraftBinding?) async throws
    func holds(_ configuration: Data) async -> Bool
    func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                 revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID
    func report() async throws -> ManagedRunReport
    func lastFailure() async -> ManagedRunFailure?
    func cancel()
    /// Takes the configuration out of the system. The saved connections stay.
    func remove() async throws
}
extension ManagedAppWorkflow: ManagedConnectionPort {}

/// What the system uses for every program that nothing else was decided for.
struct NetworkDefaults: Equatable, Sendable {
    var interface: String?
    var resolvers: [String] = []

    static func current() -> Self {
        func value(_ key: String) -> [String: Any]? {
            SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(key)" as CFString) as? [String: Any]
        }
        return .init(interface: value("IPv4")?["PrimaryInterface"] as? String,
                     resolvers: value("DNS")?["ServerAddresses"] as? [String] ?? [])
    }
    /// A tunnel for some programs must not become the way, or the name lookup, of all others.
    /// Without knowing the tunnel's resolvers, others on the same network interface are taken for them.
    func taken(from old: Self, resolvers tunnel: [String]?) -> Bool {
        interface != old.interface && interface?.hasPrefix("utun") == true ||
            resolvers != old.resolvers && (tunnel.map { resolvers.contains(where: $0.contains) } ?? (interface == old.interface))
    }
}

/// What one connection is made with, read once and checked again right before the start.
struct ManagedRun {
    enum Failure: Error { case changed }
    let draft: ProfileDraft
    let way: SplitWay
    let effect: SplitEffect
    let scope: ManagedTrafficScope
    let binding: ManagedDraftBinding
    /// The applications of the list, for the scope that needs them.
    let list: SavedSplitList?
    var source: SplitSource { .init(binding.kind) }

    init(_ draft: ProfileDraft, _ way: SplitWay, _ lists: SplitLists) throws {
        guard let metadata = ManagedConnectionMetadata(draft) else { throw Failure.changed }
        let lists = lists.projected(SplitSource(metadata.kind).rawValue)
        effect = SplitEffect(lists[way].rules, way, .init(metadata.kind))
        guard !effect.rules.contains(where: { $0.kind == .ipCIDR6 }) else { throw RuleInputError.ipv6Mode }
        guard way == .except || !effect.rules.isEmpty else { throw RuleInputError.empty }
        guard !effect.ordered || metadata.takesEverything else { throw RuleInputError.orderedRange }
        guard way == .except || !effect.regions || metadata.takesEverything else { throw RuleInputError.regionRange }
        scope = effect.scope(way)
        self.draft = draft; self.way = way; list = lists.saved(way)
        // Without any saved entry, everything uses the VPN; the connection stands for that list.
        binding = try ManagedDraftBinding(draft: draft.id, revision: Self.revision(lists.revision ?? draft.id, scope), metadata: metadata,
                                          targets: effect.ordered ? "" : effect.rules.filter { !$0.kind.isProxied }.map(\.text).joined(separator: "\n"), scope: scope)
    }
    /// Both lists are one document with one revision. What the system keeps for one of them
    /// must not pass for the other.
    private static func revision(_ document: UUID, _ scope: ManagedTrafficScope) -> UUID {
        let d = Array(SHA256.hash(data: Data("\(document.uuidString) \(scope)".utf8)))
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7], d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }
}

/// The WireGuard or OpenVPN connection of the product: one press connects, one disconnects. The
/// extension owns the routes and removes them with the tunnel, also when this app is
/// gone, so nothing here has to be recovered later. A changed network or a sleeping Mac
/// does not end the connection either.
@MainActor
final class ManagedConnection: ObservableObject {
    enum Phase { case idle, preparing, authorizing, connecting, connected, waiting, stopping }
    enum Failure: Error {
        case install, otherVPN, foreign, noFile, file, lost, noAccount, differentFile, applications, tooMany, everyone, held

        var message: String {
            switch self {
            case .install: L("请把 VPN Splitter 放进「应用程序」文件夹，再从那里打开。")
            case .otherVPN: L("检测到其他 VPN 正在运行。请先在它的应用里断开，再重新连接。")
            case .foreign: L("系统里的 VPN 配置被改动过，或属于这台 Mac 的其他用户。请在「系统设置 → VPN」中移除 VPN Splitter 后重试。")
            case .noFile: L("这个连接还缺少密钥。请选择原来的 .conf 文件，只需要一次。")
            case .file: L("无法使用钥匙串中的配置。请解锁这台 Mac 后重试，或重新选择原来的 .conf 文件。")
            case .lost: L("找不到这个连接保存的配置。请在「管理连接」里移除它，再重新导入 .ovpn 文件。")
            case .noAccount: L("请先填写这个连接的账号和密码。")
            case .applications: L("当前应用组件不支持系统按应用连接，请检查应用规则。")
            case .tooMany: L("选中的应用包含的组件太多。请减少几个应用再连接。")
            case .everyone: L("这台 Mac 没有把选中的应用和其他应用分开，已断开 VPN，所有应用恢复直接连接。")
            case .held: L("VPN 已断开，但系统还没有确认放开选中的应用。如果它们不能上网，请在「系统设置 → VPN」中移除 VPN Splitter。")
            case .differentFile: L("这个文件和添加连接时的内容不同。如果配置已更新，请移除这个连接，再重新添加。")
            }
        }
    }
    /// What the user has to give before the next try can work.
    enum Need { case file, account }
    static let available: Bool = ApplicationSplit.available &&
        Bundle.main.object(forInfoDictionaryKey: "VPNPacketFlowRuntime") as? Bool == true
    /// The OpenVPN engine is a build option of its own.
    static let takesOpenVPN = Bundle.main.object(forInfoDictionaryKey: "VPNOpenVPNRuntime") as? Bool == true

    @Published private(set) var phase = Phase.idle
    /// The server has answered since this connection started.
    @Published private(set) var answered = false
    @Published private var silent = false
    /// How the websites of the list are doing in this connection, by name.
    @Published private(set) var sites: [String: ManagedSiteState] = [:]
    private var names: [String] = []
    /// From the first answer of the server to the end of the connection.
    @Published private(set) var details: ConnectionDetails?
    /// Of the connection that exists or is on its way.
    @Published private(set) var run: ManagedRun?
    /// Set while the details are on the screen: only then are they kept up to date.
    var watched = false { didSet { if watched, !oldValue { observe() } } }
    @Published private(set) var needs: Need?
    @Published private(set) var feedback: String?
    @Published private(set) var failed = false
    /// The last failure came from the network or its timing, and can pass without the user.
    private(set) var passing = false
    /// The selected applications and regions, where the tunnel cannot tell them apart itself.
    let programs: TunnelApplications
    private var list: TunnelApplications.List = { nil }
    let enabled: Bool
    private let files: ManagedConfigurationFiles?
    private let openPort: @MainActor () throws -> any ManagedConnectionPort
    private let otherVPN: @MainActor () async throws -> Bool
    private let allowExtension: @MainActor (_ asking: @MainActor () -> Void) async throws -> Void
    private let installed: @Sendable (SavedSplitList) async throws -> [ManagedApplicationRule]
    private let network: @MainActor () -> NetworkDefaults
    private let defaults: UserDefaults
    /// Set while the system holds a switched-on configuration for programs, also after a crash.
    private let holding = "wireGuardHoldsApplications"
    private var before: NetworkDefaults?
    private var resolvers: [String]?
    private var whenIdle: (() -> Void)?
    private var port: (any ManagedConnectionPort)?
    private var job: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var connected = false
    /// Asked to end by the user, so the end needs no explanation.
    private var ending = false
    /// A failed start may come from the saved copy. The next one writes it again.
    private var saveAgain = false
    /// The system has the tunnel. The server may still have to answer.
    var onRun: (() -> Void)?
    /// It was connected and ended without a press. False when something may be left of it.
    var onStop: ((_ clean: Bool) -> Void)?

    init(enabled: Bool, files: ManagedConfigurationFiles?,
         openPort: @escaping @MainActor () throws -> any ManagedConnectionPort,
         otherVPN: @escaping @MainActor () async throws -> Bool,
         allowExtension: @escaping @MainActor (_ asking: @MainActor () -> Void) async throws -> Void,
         installed: @escaping @Sendable (SavedSplitList) async throws -> [ManagedApplicationRule] = ManagedConnection.installed,
         programs: TunnelApplications? = nil,
         network: @escaping @MainActor () -> NetworkDefaults = NetworkDefaults.current, defaults: UserDefaults = .standard) {
        self.enabled = enabled; self.files = files; self.openPort = openPort
        self.otherVPN = otherVPN; self.allowExtension = allowExtension
        self.installed = installed; self.network = network; self.defaults = defaults
        self.programs = programs ?? TunnelApplications(port: nil)
        guard enabled, holdsApplications else { return }
        // The last run ended without this app. Its programs may still wait for the tunnel.
        phase = .stopping
        job = Task { await settle(); job = nil }
    }

    /// Every signed part of the selected applications, checked where they are installed.
    static let installed: @Sendable (SavedSplitList) async throws -> [ManagedApplicationRule] = { list in
        let review = try await ApplicationSelection(list).inventory()
        var rules = Set<ManagedApplicationRule>()
        var issues: [ApplicationIssue] = []
        for group in review.groups {
            for part in group.candidates {
                guard let identity = part.nativeIdentity,
                      let rule = ManagedApplicationRule(identifier: part.identifier, requirement: identity.requirement) else {
                    let index = list.list.rules.firstIndex { $0.id == group.id } ?? 0
                    issues.append(.init(id: group.id, number: index + 1, name: group.title,
                                        reason: .invalid(L("系统无法按应用识别这个版本的组件"))))
                    break
                }
                rules.insert(rule)
            }
        }
        guard issues.isEmpty else { throw ApplicationIssues(items: issues) }
        guard rules.count <= ManagedApplicationRule.maximumCount else { throw Failure.tooMany }
        return rules.sorted { ($0.identifier, $0.requirement) < ($1.identifier, $1.requirement) }
    }

    convenience init(split: ApplicationSplit, files: ManagedConfigurationFiles?) {
        let reader = ExternalSystemReader()
        self.init(enabled: Self.available, files: files, openPort: {
            guard Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications" else {
                throw Failure.install
            }
            return try ManagedAppWorkflow.open()
        }, otherVPN: {
            try await reader.capture().interfaces.contains { $0.isUp && $0.isTunnelCandidate && !$0.addresses.isEmpty }
        }, allowExtension: { asking in try await split.requireExtension(asking) },
           programs: TunnelApplications(port: Self.available ? split.port : nil))
    }

    /// The Keychain is not touched before the first import or connection.
    static func files() -> ManagedConfigurationFiles? {
        guard available, let id = Bundle.main.bundleIdentifier else { return nil }
        return try? ManagedConfigurationFiles.forContainingApp(expectedBundleIdentifier: id)
    }

    var locked: Bool { phase != .idle }
    var online: Bool { network().interface != nil }
    private var holdsApplications: Bool { defaults.bool(forKey: holding) }
    private(set) var quitting = false
    /// True when the app has to stay a moment: only it can release the programs. It calls
    /// back when that is done. Asked a second time, it does not wait any longer.
    func stop(beforeQuitting done: @escaping () -> Void) -> Bool {
        let waits = (holdsApplications || programs.locked) && !quitting
        stop()
        guard waits, locked else { return false }
        quitting = true; whenIdle = done
        return true
    }
    var unanswered: Bool { phase == .connected && !answered && silent }
    var running: Bool { phase == .connected || phase == .waiting }
    func dismiss() { feedback = nil; failed = false; passing = false; needs = nil }

    /// `verify` throws when what `run` was made from is not the same any more. `list` is the list on
    /// the disk: applications next to the tunnel follow it while the connection goes on.
    func connect(_ run: ManagedRun, list: TunnelApplications.List? = nil, verify: @escaping @MainActor () async throws -> Void) {
        guard enabled, phase == .idle else { return }
        self.run = run
        self.list = list ?? { run.list }
        dismiss(); phase = .preparing; answered = false; silent = false; ending = false; connected = false
        sites = [:]; names = []; details = nil
        job = Task {
            defer { job = nil }
            do {
                try await verify()
                if Self.available, run.scope != .applications, let list = run.list, list.enabledRules.contains(where: { $0.sourceApp != nil }) {
                    try await ApplicationAudit.scan(list.list).requireValid()
                }
                let applications = run.scope == .applications ? try await applications(run.list) : []
                guard let files else { throw Failure.install }
                let file: Data
                let own = run.binding.kind == .openVPN
                do {
                    guard let value = try await files.read(run.binding.draft, run.binding.kind) else { throw Failure.noFile }
                    if own, try !ManagedOpenVPNFile(value).complete { throw Failure.noAccount }
                    file = value
                } catch { throw own ? error as? Failure == .noAccount ? .noAccount : .lost : error as? Failure ?? .file }
                guard try await !otherVPN() else { throw Failure.otherVPN }
                try await allowExtension { self.phase = .authorizing }
                try Task.checkCancellation()
                phase = .preparing
                let port = try control()
                do { try await port.refresh() }
                catch ManagedTransferError.selectionChanged { throw Failure.foreign }
                let same = port.select(applications)
                if !applications.isEmpty { defaults.set(true, forKey: holding) }
                // The record may be older than the file, for instance after a new password.
                var current = !saveAgain && same && run.binding.matches(port.selectedProfile)
                if current { current = await port.holds(file) }
                if !current {
                    try await port.save(configuration: file, policyArchive: run.binding.archive, binding: run.binding)
                }
                saveAgain = true
                before = applications.isEmpty ? nil : network()
                names = run.binding.rules.entries
                resolvers = run.draft.wireGuard?.dnsServers // OpenVPN learns them from the server.
                _ = try await port.deliver(.run, binding: run.binding) { [self] in
                    // Starting ours would make the system end another VPN.
                    guard try await !otherVPN() else { throw Failure.otherVPN }
                    try await verify()
                    try Task.checkCancellation()
                }
                if Task.isCancelled { stop() } else { update() }
            } catch {
                guard phase != .stopping else { return }
                await settle()
                guard !failed, !Task.isCancelled, !(error is CancellationError) else { return }
                needs = switch error as? Failure { case .noFile, .file: .file; case .noAccount: .account; default: nil }
                fail(Self.message(error), passing: Self.passes(error))
            }
        }
    }

    /// For a connection that was added before its file was kept, or after a Keychain loss.
    func supply(_ url: URL, for draft: ProfileDraft, then connect: @escaping () -> Void) {
        guard enabled, phase == .idle, let files else { return }
        phase = .preparing
        job = Task {
            do {
                let file = try await Task.detached { try ManagedWireGuardInput.readConfigurationFile(url) }.value
                guard try ManagedWireGuardInput.inspectConfiguration(file) == draft.wireGuard else { throw Failure.differentFile }
                try await files.save(file, for: draft.id)
                phase = .idle
                job = nil
                connect()
            } catch {
                phase = .idle; job = nil
                fail(Self.message(error))
            }
        }
    }

    func stop() {
        guard phase != .idle, phase != .stopping else { return }
        ending = true
        job?.cancel()
        programs.stop()
        guard let port, port.state != .idle else { return } // The cancelled job goes back to idle.
        phase = .stopping
        port.cancel()
        update()
    }

    /// For an uninstall, after the connection has ended (ADR-DIST-UNINST-01).
    func removeConfiguration() async throws {
        guard enabled else { return }
        guard phase == .idle else { throw ManagedTransferError.busy }
        try await control().remove()
        defaults.removeObject(forKey: holding)
    }

    private func control() throws -> any ManagedConnectionPort {
        if let port { return port }
        let value = try openPort()
        value.changed = { [weak self] in self?.update() }
        port = value
        return value
    }

    private func applications(_ list: SavedSplitList?) async throws -> [ManagedApplicationRule] {
        guard let list else { throw Failure.applications }
        do {
            let rules = try await installed(list)
            guard !rules.isEmpty else { throw Failure.applications }
            return rules
        } catch let issues as ApplicationIssues { throw issues } catch let error as Failure { throw error } catch is CancellationError { throw CancellationError() }
        catch { throw Failure.applications }
    }

    /// The end of every run and every failed start. While a configuration for programs is
    /// switched on, the system may keep those programs offline without their tunnel.
    private func settle() async {
        if holdsApplications {
            phase = .stopping
            do {
                try await control().releaseApplications()
                defaults.removeObject(forKey: holding)
            } catch { fail(Failure.held.message) }
        }
        if programs.locked {
            phase = .stopping
            programs.stop()
            await programs.finished()
        }
        phase = .idle
        let next = whenIdle
        whenIdle = nil
        next?()
    }

    private func update() {
        guard let port, phase != .idle, phase != .preparing || port.state != .idle else { return }
        switch port.state {
        case .connecting: if !ending { phase = .connecting }
        case .connected:
            guard !ending else { return }
            if let before, network().taken(from: before, resolvers: resolvers) {
                stop(); fail(Failure.everyone.message)
                return
            }
            before = nil
            phase = .connected; saveAgain = false
            if !connected { connected = true; onRun?() }
            if let run, run.effect.relays { programs.start(run.way == .except ? .around : .through) { [weak self] in try await self?.list() } }
            observe()
        case .waiting: if !ending { phase = .waiting }
        case .stopping: phase = .stopping
        case .idle:
            watch?.cancel(); watch = nil; sites = [:]; details = nil
            let asked = ending
            programs.stop()
            let settles = holdsApplications || programs.locked // Either may be done before the task runs.
            phase = settles ? .stopping : .idle
            ending = false
            Task {
                let reason = asked ? nil : await port.lastFailure()
                if settles { await settle() }
                guard phase == .idle, !asked else { return }
                let clean = !failed && reason != .cleanup
                if failed {} // The end itself went wrong, which counts more than why it came.
                else if let reason {
                    fail(Self.message(reason), passing: Self.passes(reason))
                    if reason == .credentials || reason == .keyPassword { needs = .account }
                }
                else if connected { feedback = L("VPN 已断开，网络恢复为直接连接。") }
                else { fail(L("没有连接成功，网络设置没有改变。请重试。")) }
                if connected { onStop?(clean) }
            }
        }
    }

    /// Until the server has answered; with websites, or while the details can be seen, as long
    /// as the connection exists.
    private func observe() {
        guard running, !answered || !names.isEmpty || watched, watch == nil, let port else { return }
        watch = Task {
            defer { watch = nil }
            for round in 0... {
                if let report = try? await port.report(), !Task.isCancelled {
                    if report.answered, !answered { answered = true; silent = false }
                    if answered, let run {
                        let now = ConnectionDetails(server: ConnectionDetails.server(run.draft, place: report.server),
                                                    since: details?.since ?? .now, traffic: report.traffic)
                        if now != details { details = now }
                    }
                    if report.sites.count == names.count {
                        let now = Dictionary(uniqueKeysWithValues: zip(names, report.sites))
                        if now != sites { sites = now }
                    }
                }
                if answered, names.isEmpty, !watched { return }
                if round == 12, !answered { silent = true }
                let soon = round < 20 && (!answered || !names.isEmpty)
                do { try await Task.sleep(for: .seconds(soon ? 1 : watched ? 2 : 5)) } catch { return }
            }
        }
    }

    private func fail(_ text: String, passing: Bool = false) { feedback = text; failed = true; self.passing = passing }

    private static func passes(_ reason: any Error) -> Bool {
        switch reason {
        case let reason as ManagedRunFailure: [.network, .serverName, .siteName, .silent, .unavailable].contains(reason)
        case let reason as ManagedTransferError: [.unavailable, .connectionClosed].contains(reason)
        default: false
        }
    }
    static func message(_ reason: ManagedRunFailure) -> String {
        switch reason {
        case .network: L("当前网络不可用。请连接 Wi-Fi 或有线网络后重试。")
        case .otherVPN: Failure.otherVPN.message
        case .serverName: L("找不到配置里的服务器。请检查网络，或向提供方确认服务器地址。")
        case .ruleConflict: L("有规则和当前网络的地址冲突。请修改规则，或换一个网络再试。")
        case .siteName: L("清单里的网站现在都用不了：查不到地址，或地址属于 VPN 服务器、本地网络，或不在配置允许的范围里。请检查网址和网络后重试。")
        case .configuration: L("这份配置无法使用。请向提供方索取新的配置文件，再重新添加。")
        case .engine: L("VPN 意外停止，已恢复直接连接。请重新连接。")
        case .settings: L("系统没有接受 VPN 设置。请重新连接；仍不行时重启这台 Mac。")
        case .cleanup: L("VPN 已停止，但系统没有确认设置已撤销。如果上网异常，请重启这台 Mac。")
        case .routing: L("系统没有按所选的方式分流，VPN 没有启动。请重新连接。")
        case .unavailable: L("连接没有建立。请重新连接。")
        case .credentials: L("服务器没有接受账号或密码。请核对后重新输入。")
        case .oneTimeCode: L("这个服务器要求一次性验证码或网页登录，目前还不支持。")
        case .serverIdentity: L("无法确认服务器的身份，已停止连接。请向提供方索取新的配置文件。")
        case .clientIdentity: L("服务器没有接受配置里的证书，它可能已过期。请向提供方索取新的配置文件。")
        case .refused: L("服务器结束了连接。请稍后重试，或联系提供方。")
        case .keyPassword: L("私钥密码不正确。请重新输入。")
        case .noAddress: L("服务器没有分配可用的 IPv4 地址。请联系提供方。")
        case .encryption: L("服务器只支持过时的加密方式，已停止连接。请联系提供方。")
        case .silent: L("服务器没有回应。请检查网络，或向提供方确认服务器地址。")
        }
    }
    static func message(_ error: any Error) -> String {
        switch error {
        case let failure as Failure: return failure.message
        case is ManagedRun.Failure, is ExternalProfileError: return L("清单刚刚有改动，没有连接。请再试一次。")
        case let failure as RuleInputError: return failure.message
        case let failure as ManagedWireGuardInputError: return failure.consumerMessage
        case let issues as ApplicationIssues: return issues.message
        case let failure as ApplicationSplitFailure: return failure.message
        case ManagedTransferError.publicationUnconfirmed:
            return L("系统没有保存 VPN 配置。请再试一次，并在系统提示中选择「允许」。")
        case ManagedTransferError.busy: return L("已有另一个 VPN Splitter 在连接 VPN。请先退出它。")
        case ManagedTransferError.invalidIdentity: return L("此版本的签名不完整，不能连接 VPN。请重新安装。")
        case ManagedTransferError.connectionClosed, ManagedTransferError.unavailable:
            return L("网络扩展没有回应。请稍后重试；仍不行时，在「\(ApplicationSplit.extensionSettingsPath)」中确认已允许。")
        default: return L("没有连接成功，网络设置没有改变。请重试。")
        }
    }
}
#endif
