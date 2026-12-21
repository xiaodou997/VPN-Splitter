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
    let directory: URL?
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
            $0.credential == nil && $0.wireGuard != nil && $0.rules.isEmpty
        }) else { throw DraftError.invalidDraft }
        if draft != nil || id != nil {
            workspace.schemaVersion = 2
            try store.save(workspace)
        }
        return workspace.profiles
    }
}

/// The Helper always receives the External model. A WireGuard selection owns
/// a different instance of the same editor, keyed by the imported draft UUID.
@MainActor
final class ConnectionSelection: ObservableObject {
    struct Selection {
        let draft: ProfileDraft
        let rules: ExternalProfilesModel
        let store: ExternalProfileStore
    }
    let drafts: ConnectionDrafts
    private let defaults: UserDefaults
    private let preference = "selectedWireGuardDraftID"
    private var observation: AnyCancellable?
    @Published private(set) var selected: Selection?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var warning = false

    init(drafts: ConnectionDrafts = ConnectionDrafts(), defaults: UserDefaults = .standard) {
        self.drafts = drafts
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
                notice = "未能恢复上次的 WireGuard 草稿。请在连接方式中重新选择。"
            }
        }
    }

    var managed: Bool { selected != nil }
    var externalSelected: Bool { !managed && !busy }
    var locked: Bool { busy || selected?.rules.busy == true || selected?.rules.hasUnsavedChanges == true }
    var canReview: Bool {
        guard let rules = selected?.rules else { return false }
        return !locked && rules.canSave && rules.editor.draft?.enabledRules.isEmpty == false
    }

    private func resetReview() {
        if notice != nil { notice = nil }
        if warning { warning = false }
    }

    func select(_ draft: ProfileDraft?) {
        guard !locked else { return }
        activate(draft)
    }

    private func activate(_ draft: ProfileDraft?) {
        observation = nil
        resetReview()
        guard let draft else {
            selected = nil
            defaults.removeObject(forKey: preference)
            return
        }
        guard let directory = drafts.directory, draft.wireGuard != nil else { return }
        let store = ExternalProfileStore(directory: directory, wireGuardDraftID: draft.id)
        let rules = ExternalProfilesModel(store: store)
        selected = Selection(draft: draft, rules: rules, store: store)
        observation = rules.objectWillChange.sink { [weak self] _ in
            self?.resetReview()
            self?.objectWillChange.send()
        }
        defaults.set(draft.id.uuidString, forKey: preference)
    }

    func add(_ draft: ProfileDraft) async throws -> [ProfileDraft] {
        guard !locked else { throw ExternalProfileError.busy }
        busy = true
        defer { busy = false }
        let values = try await drafts.update(adding: draft)
        activate(draft)
        return values
    }

    func remove(_ id: UUID) async throws -> [ProfileDraft] {
        guard !locked, let directory = drafts.directory else { throw ExternalProfileError.busy }
        busy = true
        defer { busy = false }
        let store = ExternalProfileStore(directory: directory, wireGuardDraftID: id)
        guard try await store.load().profiles.isEmpty else { throw RemovalError.hasRules }
        let values = try await drafts.update(removing: id)
        if selected?.draft.id == id { activate(nil) }
        return values
    }
    enum RemovalError: Error { case hasRules }

    func review() {
        guard canReview, let chosen = selected, let metadata = chosen.draft.wireGuard,
              let profile = chosen.rules.editor.workspace.selected else { return }
        let before = chosen.rules.editor.workspace
        let token = chosen.rules.changeID
        busy = true
        resetReview()
        Task {
            defer { busy = false }
            do {
                guard try await drafts.update().contains(chosen.draft),
                      try await chosen.store.load() == before else { throw ExternalProfileError.staleRevision }
                let targets = try profile.wireGuardReviewTargets()
                let count = try await Task.detached {
                    try ManagedWireGuardInput.reviewDraft(metadata, targets: targets)
                }.value
                guard selected?.rules === chosen.rules, chosen.rules.changeID == token,
                      !chosen.rules.hasUnsavedChanges else { return }
                notice = "范围检查通过，可合并为 \(count) 条 IPv4 路由。尚未连接 WireGuard。"
            } catch {
                warning = true
                notice = (error as? ManagedWireGuardInputError)?.message ??
                    (error as? ExternalProfileError)?.message ?? "无法核对草稿，请重新选择配置。"
            }
        }
    }
}

struct ExternalConnections: View {
    @ObservedObject var model: ExternalModel
    @ObservedObject var connections: ConnectionSelection
    let locked: Bool
    let trial: Bool
    let showRules: () -> Void
    @State private var saved: [ProfileDraft] = []
    @State private var pending: ProfileDraft?
    @State private var removal: ProfileDraft?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("连接方式").font(.system(size: 25, weight: .bold))
                if locked {
                    SplitNotice(text: "请先完成规则编辑、保存或停止当前分流，再切换连接方式。")
                }
                SplitPanel {
                    HStack(spacing: 12) {
                        SplitIcon(symbol: "network")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("使用已有 VPN").font(.headline)
                            Text(connections.managed ? "由原客户端管理" : model.detectionTitle).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(connections.managed ? "切换到此方式" : "编辑直连规则") {
                            guard !locked else { return }
                            connections.select(nil)
                            showRules()
                        }.disabled(locked || busy)
                    }.padding()
                }
                Text("默认使用原 VPN，选中的目标直连。连接与断开仍由原客户端管理。")
                    .foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text("WireGuard").font(.title2.bold())
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("导入配置…", systemImage: "square.and.arrow.down") { choose() }
                        .disabled(busy || locked).buttonStyle(.bordered)
                }
                Text(trial ? "默认直连，选中的 IPv4 目标走 WireGuard。导入只保存结构，正式保存时需再次选择原始配置。" : "默认直连，选中的 IPv4 目标计划走 WireGuard。目前可保存规则和检查范围，暂不连接。请保留原始 .conf 文件。")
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
                                Text("\(draft.wireGuard?.peers.count ?? 0) 个对端 · 仅保存配置结构")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(connections.selected?.draft.id == draft.id ? "编辑规则" : "选择并配置") {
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
        .task { await refresh() }
        .sheet(item: $pending) { draft in
            VStack(alignment: .leading, spacing: 14) {
                Text("导入 WireGuard 设置").font(.title2.bold())
                Text(draft.name).lineLimit(2)
                if let metadata = draft.wireGuard {
                    Text("\(metadata.peers.count) 个对端 · \(metadata.addresses.count) 个接口地址")
                    if let issue = metadata.compatibilityIssues.first { SplitNotice(text: issue.message, warning: true) }
                }
                Text("仅在本机保存配置结构，不保存密钥，不改变当前连接。")
                HStack {
                    Spacer()
                    Button("取消") { pending = nil }.keyboardShortcut(.cancelAction)
                    Button("保存并配置规则") {
                        pending = nil
                        Task { await refresh(adding: draft) }
                    }.buttonStyle(.borderedProminent).disabled(locked)
                }
            }.padding(24).frame(width: 420)
        }
        .alert("移除本机配置草稿？", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { Task { await refresh(removing: item.id) } }
        } message: { _ in Text("原始 .conf 文件不受影响。") }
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
        } catch ConnectionSelection.RemovalError.hasRules {
            error = "此配置仍有规则方案。请先导出需要保留的规则并删除关联方案。"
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
                let metadata = try await Task.detached { try WGImportFileReader.read(url) }.value
                var draft = ProfileDraft(name: String(url.deletingPathExtension().lastPathComponent.prefix(120)))
                draft.wireGuard = metadata
                pending = draft
            } catch { self.error = (error as? WGImportError)?.message ?? "无法读取配置文件。" }
        }
    }
}
#endif
