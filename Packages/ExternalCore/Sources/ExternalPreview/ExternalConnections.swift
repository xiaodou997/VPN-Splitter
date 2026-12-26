// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import Combine
import UniformTypeIdentifiers
import AppCore
import ProviderConfiguration
import ExternalCore

/// A separate metadata-only workspace. Never open or upgrade LocalDev data.
actor ConnectionDrafts {
    nonisolated let directory: URL?
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("io.github.xiaodou997.VPNSplitter.ConnectionDrafts", isDirectory: true)
    }

    func update(adding draft: ProfileDraft? = nil, removing id: UUID? = nil) throws -> [ProfileDraft] {
        guard let directory else { throw DraftError.readFailed }
        if draft == nil, id == nil, !FileManager.default.fileExists(atPath: directory.path) { return [] }
        let lease = try WorkspaceLease(directory: directory)
        defer { withExtendedLifetime(lease) {} }
        let store = DraftStore(directory: directory)
        var workspace = try store.load()
        if let draft { workspace.profiles.append(draft) }
        if let id { workspace.profiles.removeAll { $0.id == id } }
        guard workspace.schemaVersion <= 2, workspace.profiles.allSatisfy({
            $0.credential == nil && ManagedConnectionMetadata($0) != nil && $0.rules.isEmpty
        }) else { throw DraftError.invalidDraft }
        if draft != nil || id != nil {
            workspace.schemaVersion = 2
            try store.save(workspace)
        }
        return workspace.profiles
    }
}

/// The Helper always receives the External model. A connection of our own owns
/// a different instance of the same editor, keyed by the imported draft UUID.
@MainActor
final class ConnectionSelection: ObservableObject {
    struct Selection {
        let draft: ProfileDraft
        let rules: ExternalProfilesModel
        let store: ExternalProfileStore
        var mode: SplitRuleMode { store.mode }
        var metadata: ManagedConnectionMetadata? { .init(draft) }
        /// Without any saved rule, everything uses the VPN; the connection stands for that list.
        @MainActor var revision: UUID { rules.editor.workspace.revision ?? draft.id }
        /// Nil when nothing is selected that could run.
        @MainActor func targets() throws -> String? {
            guard let profile = rules.editor.workspace.selected else { return mode == .wireGuardBypass ? "" : nil }
            guard rules.editor.workspace.revision != nil else { return nil }
            return try profile.wireGuardReviewTargets(mode)
        }
    }
    let drafts: ConnectionDrafts
    /// Only where this app can connect. Elsewhere the user keeps the file.
    let files: ManagedConfigurationFiles?
    private let defaults: UserDefaults
    private let preference = "selectedWireGuardDraftID"
    /// The connections that use another list than the first choice.
    private let choices: [SplitRuleMode: String] = [.wireGuardBypass: "wireGuardBypassDraftIDs", .wireGuardApplications: "wireGuardApplicationDraftIDs"]
    private var observation: AnyCancellable?
    @Published private(set) var selected: Selection?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var warning = false

    init(drafts: ConnectionDrafts = ConnectionDrafts(), files: ManagedConfigurationFiles? = nil, defaults: UserDefaults = .standard) {
        self.drafts = drafts
        self.files = files
        self.defaults = defaults
        guard let id = defaults.string(forKey: preference).flatMap(UUID.init(uuidString:)) else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let draft = try await drafts.update().first(where: { $0.id == id }) else {
                    throw DraftError.noProfile
                }
                activate(draft)
            } catch {
                warning = true
                notice = "没有找到上次使用的 VPN 连接。请重新选择。"
            }
        }
    }

    var managed: Bool { selected != nil }
    var externalSelected: Bool { !managed && !busy }
    var locked: Bool { busy || selected?.rules.busy == true || selected?.rules.hasUnsavedChanges == true }
    var canReview: Bool {
        guard let selected, !locked else { return false }
        if selected.rules.editor.draft?.enabledRules.isEmpty == false { return selected.rules.canSave }
        return selected.mode == .wireGuardBypass && selected.rules.editor.loaded && !selected.rules.editor.mustReload && !selected.rules.busy
    }

    private func resetReview() {
        if notice != nil { notice = nil }
        if warning { warning = false }
    }

    /// With `mode`, also shows that list of it.
    func select(_ draft: ProfileDraft?, mode: SplitRuleMode? = nil) {
        guard !locked else { return }
        if let draft, let mode, mode.managed { remember(draft.id, mode) }
        activate(draft)
    }

    private func mode(_ id: UUID) -> SplitRuleMode {
        choices.first { defaults.stringArray(forKey: $0.value)?.contains(id.uuidString) == true }?.key ?? .wireGuard
    }
    /// Shows another list of the same connection. All are kept.
    func choose(_ value: SplitRuleMode) {
        guard value.managed, let draft = selected?.draft, value != mode(draft.id) else { return }
        select(draft, mode: value)
    }
    private func remember(_ id: UUID, _ value: SplitRuleMode) {
        for (mode, key) in choices {
            let others = (defaults.stringArray(forKey: key) ?? []).filter { $0 != id.uuidString }
            defaults.set(mode == value ? others + [id.uuidString] : others, forKey: key)
        }
    }

    private func activate(_ draft: ProfileDraft?) {
        observation = nil
        resetReview()
        guard let draft else {
            selected = nil
            defaults.removeObject(forKey: preference)
            return
        }
        guard let directory = drafts.directory, ManagedConnectionMetadata(draft) != nil else { return }
        let store = ExternalProfileStore(directory: directory, wireGuardDraftID: draft.id, mode: mode(draft.id))
        let rules = ExternalProfilesModel(store: store)
        selected = Selection(draft: draft, rules: rules, store: store)
        observation = rules.objectWillChange.sink { [weak self] _ in
            self?.resetReview()
            self?.objectWillChange.send()
        }
        defaults.set(draft.id.uuidString, forKey: preference)
    }

    func add(_ draft: ProfileDraft, file: Data? = nil, mode: SplitRuleMode = .wireGuard) async throws -> [ProfileDraft] {
        guard !locked else { throw ExternalProfileError.busy }
        guard let kind = ManagedConnectionMetadata(draft)?.kind else { throw DraftError.invalidDraft }
        busy = true
        defer { busy = false }
        if let files, let file { try await files.save(file, for: draft.id, kind) }
        let values: [ProfileDraft]
        do { values = try await drafts.update(adding: draft) }
        catch {
            try? await files?.remove(draft.id, kind)
            throw error
        }
        remember(draft.id, mode)
        activate(draft)
        return values
    }

    /// How many entries go away together with this connection, in all its lists.
    func ruleCount(_ id: UUID) async throws -> Int {
        var count = 0
        for store in lists(id) { count += try await store.load().profiles.reduce(0) { $0 + $1.rules.count } }
        return count
    }
    private func lists(_ id: UUID) -> [ExternalProfileStore] {
        guard let directory = drafts.directory else { return [] }
        return SplitRuleMode.connection.map { ExternalProfileStore(directory: directory, wireGuardDraftID: id, mode: $0) }
    }

    func remove(_ id: UUID) async throws -> [ProfileDraft] {
        guard !locked else { throw ExternalProfileError.busy }
        busy = true
        defer { busy = false }
        // The secrets go first: a removed connection must not leave them behind. The entry
        // itself goes last, so a removal that failed half way can be repeated.
        let kind = try await drafts.update().first { $0.id == id }.flatMap(ManagedConnectionMetadata.init)?.kind
        if let kind { try await files?.remove(id, kind) }
        for store in lists(id) { try await store.remove() }
        let values = try await drafts.update(removing: id)
        remember(id, .wireGuard)
        if selected?.draft.id == id { activate(nil) }
        return values
    }

    func openVPNFile(_ id: UUID) async throws -> ManagedOpenVPNFile {
        guard let data = try await files?.read(id, .openVPN) else { throw ManagedTransferError.selectionMissing }
        return try ManagedOpenVPNFile(data)
    }
    func save(_ file: ManagedOpenVPNFile, for id: UUID) async throws {
        guard let files else { throw ManagedTransferError.unavailable }
        try await files.save(try file.encoded(), for: id, .openVPN)
    }

    func dismissNotice() { resetReview() }

    func review() {
        guard canReview, let chosen = selected, let metadata = chosen.metadata else { return }
        let before = chosen.rules.editor.workspace
        let token = chosen.rules.changeID
        busy = true
        resetReview()
        Task {
            defer { busy = false }
            do {
                guard try await drafts.update().contains(chosen.draft),
                      try await chosen.store.load() == before else { throw ExternalProfileError.staleRevision }
                guard let targets = try chosen.targets() else { throw ExternalProfileError.staleRevision }
                let scope = chosen.mode.scope
                let count = try await Task.detached {
                    try metadata.review(targets: targets, scope: scope)
                }.value
                guard selected?.rules === chosen.rules, chosen.rules.changeID == token,
                      !chosen.rules.hasUnsavedChanges else { return }
                notice = switch scope {
                case .listed: (count > 0 ? "范围检查通过，共 \(count) 组 IPv4 地址。" : "配置检查通过。") + (targets.contains(where: \.isLetter) ? "网站的地址在连接后查询。" : "") + "此次检查不会连接 VPN。"
                case .unlisted: "范围检查通过，除选中的网站和 IP 外都可以走 VPN。此次检查不会连接 VPN。"
                case .applications: "配置检查通过，选中的应用可以走 VPN。应用的签名在连接时核对。此次检查不会连接 VPN。"
                }
            } catch {
                warning = true
                notice = (error as? ManagedWireGuardInputError)?.consumerMessage ??
                    (error as? ExternalProfileError)?.message ?? "无法核对草稿，请重新选择配置。"
            }
        }
    }
}

/// The connections of the development window, which cannot connect and keeps no file. The
/// product has its own sheets in ConnectionImport.swift.
struct ExternalConnections: View {
    /// What is known about the existing VPN.
    let detected: String
    @ObservedObject var connections: ConnectionSelection
    let locked: Bool
    let trial: Bool
    var importOnly = false
    let showRules: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saved: [ProfileDraft] = []
    @State private var pending: ProfileDraft?
    @State private var removal: ProfileDraft?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if importOnly {
                    HStack {
                        SplitHeading(symbol: "doc.text", title: "添加 WireGuard 连接")
                        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                    }
                    Text("使用公司或服务商提供的配置文件。").foregroundStyle(SplitStyle.muted)
                    VStack(spacing: 12) {
                        SplitIcon(symbol: "square.and.arrow.down", size: 52)
                        Text("选择 .conf 文件").font(.headline)
                        Text("仅在这台 Mac 上检查").foregroundStyle(SplitStyle.muted)
                        Button("选择文件…") { choose() }.buttonStyle(SplitPrimaryStyle()).disabled(busy || locked)
                    }.padding(20).frame(maxWidth: .infinity)
                        .background(SplitStyle.background, in: .rect(cornerRadius: 16))
                    if let error { SplitNotice(text: error, warning: true) }
                } else {
                    SplitHeading(symbol: "link", title: "切换连接方式")
                    if locked {
                        SplitNotice(text: "请先完成规则编辑、保存或停止当前分流，再切换连接方式。")
                    }
                    SplitPanel {
                        HStack(spacing: 12) {
                            SplitIcon(symbol: "link")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("已有 VPN").font(.headline)
                                Text(connections.managed ? "由原客户端管理" : detected).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(connections.managed ? "切换" : "当前选择") {
                                guard !locked else { return }
                                connections.select(nil)
                                showRules()
                            }.disabled(locked || busy)
                        }.padding()
                    }
                    Text("选中的网站和 IP 直接连接。请在原应用中连接或断开 VPN。")
                        .foregroundStyle(.secondary)
                    Divider()
                    HStack {
                        Text("WireGuard").font(.title2.bold())
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("导入配置…", systemImage: "square.and.arrow.down") { choose() }
                            .disabled(busy || locked).buttonStyle(.bordered)
                    }
                    Text(trial ? "仅选中的网站和 IP 走 VPN。请保留原文件，首次连接时需要再次选择。" : "当前版本可保存规则和检查地址范围，暂时不能连接 WireGuard。请保留原始 .conf 文件。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let error { SplitNotice(text: error, warning: true) }
                    ForEach(saved) { draft in
                        SplitPanel {
                            HStack {
                                SplitIcon(symbol: "doc.badge.gearshape", color: .teal)
                                VStack(alignment: .leading) {
                                    Text(draft.name).lineLimit(1).truncationMode(.middle)
                                    if saved.filter({ $0.name == draft.name }).count > 1 {
                                        Text("配置 " + draft.id.uuidString.prefix(8)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(draft.wireGuard == nil ? "OpenVPN" : "WireGuard · 仅指定网站和 IP 走 VPN")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(connections.selected?.draft.id == draft.id ? "当前选择" : "切换") {
                                    guard !locked else { return }
                                    connections.select(draft)
                                    showRules()
                                }.disabled(busy || locked)
                                Button("移除") { removal = draft }.disabled(busy || locked)
                            }.padding()
                        }
                    }
                }
            }
        }
        .task { if !importOnly { await refresh() } }
        .sheet(item: $pending) { draft in
            VStack(alignment: .leading, spacing: 14) {
                SplitHeading(symbol: "doc.text", title: "确认添加连接")
                Text("连接名称").fontWeight(.medium)
                TextField("例如 办公网络", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
                if let metadata = draft.wireGuard {
                    let ranges = metadata.peers.flatMap(\.allowedIPs)
                    SplitPanel {
                        SplitFact(title: "可以走 VPN 的地址", value: ranges.prefix(3).map(\.text).joined(separator: "、") +
                            (ranges.count > 3 ? " 等 \(ranges.count) 项" : ""))
                        Divider()
                        SplitFact(title: "连接方式", value: "仅选中的网站和 IP 走 VPN")
                    }
                }
                SplitNotice(text: "这里只保存连接信息，不保存原始文件和密钥。请保留原文件，首次连接时仍需选择。")
                HStack {
                    Spacer()
                    Button("取消") { pending = nil }.keyboardShortcut(.cancelAction)
                    Button("保存连接") {
                        guard !locked else { return }
                        var updated = draft
                        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        pending = nil
                        Task { await refresh(adding: updated) }
                    }.buttonStyle(SplitPrimaryStyle())
                        .disabled(locked || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120)
                }
            }.padding(24).frame(width: 452)
        }
        .alert("移除本机配置草稿？", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { Task { await refresh(removing: item.id) } }
        } message: { _ in Text("它的规则方案会一起删除。原始配置文件不受影响。") }
    }

    private func refresh(adding: ProfileDraft? = nil, removing: UUID? = nil) async {
        busy = true; error = nil
        defer { busy = false }
        do {
            if let adding {
                saved = try await connections.add(adding)
                showRules()
            } else if let removing {
                saved = try await connections.remove(removing)
            } else {
                saved = try await connections.drafts.update()
            }
        } catch { self.error = "无法读取或保存配置草稿，请确认其他窗口已退出并保留原文件。" }
    }

    private func choose() {
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data]
            panel.resolvesAliases = false
            guard await panel.begin() == .OK, let url = panel.url else { return }
            do {
                let metadata = try await Task.detached {
                    let projection = try WGImportFileReader.read(url)
                    try ManagedWireGuardInput.validateDraftScope(projection)
                    return projection
                }.value
                var draft = ProfileDraft(name: String(url.deletingPathExtension().lastPathComponent.prefix(120)))
                draft.wireGuard = metadata
                name = draft.name
                pending = draft
            } catch {
                self.error = (error as? ManagedWireGuardInputError)?.consumerMessage ?? (error as? WGImportError)?.message ?? "无法读取文件，请选择原始 .conf 配置。"
            }
        }
    }
}
extension ManagedWireGuardInputError {
    var consumerMessage: String {
        switch self {
        case .outsideAllowedIPs: "这个 VPN 不提供这些地址。请检查 IP 地址或网段。"
        case .infrastructureConflict: "规则中有地址属于 VPN 服务器或系统保留地址，不能走 VPN。请移除这条规则。"
        case .endpoint: "文件缺少服务器地址，或服务器只有 IPv6 地址。请向提供方确认。"
        case .partialAllowedIPs: "这份配置只允许部分地址走 VPN。请改用「\(SplitRuleMode.wireGuard.choice)」。"
        case .configuration: "文件内容不完整或格式有误。请向提供方重新索取配置文件。"
        case .file: "请选择配置文件本身，大小不超过 64 KB。"
        case .ipv6: "此文件只含 IPv6 地址，暂不支持。请向提供方索取含 IPv4 的文件。"
        default: message
        }
    }
}
#endif
