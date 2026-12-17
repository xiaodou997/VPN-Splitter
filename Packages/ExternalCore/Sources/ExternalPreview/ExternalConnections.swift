// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers
import AppCore
import ProviderConfiguration
import ExternalCore

/// A separate metadata-only workspace. Never open or upgrade LocalDev data.
actor ConnectionDrafts {
    private let directory: URL?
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

struct ExternalConnections: View {
    @ObservedObject var model: ExternalModel
    @State private var drafts = ConnectionDrafts()
    @State private var saved: [ProfileDraft] = []
    @State private var pending: ProfileDraft?
    @State private var reviewing: ProfileDraft?
    @State private var removal: ProfileDraft?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("连接方式").font(.system(size: 25, weight: .bold))
                SplitPanel {
                    HStack(spacing: 12) {
                        SplitIcon(symbol: "network")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("使用已有 VPN").font(.headline)
                            Text(model.detectionTitle).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("重新检测") { model.detect(previewRules: false) }.disabled(model.busy)
                    }.padding()
                }
                Text("请在原 VPN 应用中连接或断开。分流只管理你选择的直连目标。")
                    .foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text("WireGuard").font(.title2.bold())
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("导入配置…", systemImage: "square.and.arrow.down") { choose() }
                        .disabled(busy).buttonStyle(.bordered)
                }
                Text("当前可导入 .conf 的网络设置，暂不支持建立隧道。密钥不会保存，请保留原文件。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let error { SplitNotice(text: error, warning: true) }
                ForEach(saved) { draft in
                    SplitPanel {
                        HStack {
                            SplitIcon(symbol: "doc.badge.gearshape", color: .teal)
                            VStack(alignment: .leading) {
                                Text(draft.name).lineLimit(1)
                                Text("\(draft.wireGuard?.peers.count ?? 0) 个对端 · 仅保存配置结构")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("检查分流范围") { reviewing = draft }.disabled(busy)
                            Button("移除") { removal = draft }.disabled(busy)
                        }.padding()
                    }
                }
            }
        }
        .task { await refresh() }
        .sheet(item: $reviewing) { draft in
            if let metadata = draft.wireGuard {
                WireGuardReview(name: draft.name, metadata: metadata)
            }
        }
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
                    Button("保存配置结构") {
                        pending = nil
                        Task { await refresh(adding: draft) }
                    }.buttonStyle(.borderedProminent)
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
        do { saved = try await drafts.update(adding: adding, removing: removing) }
        catch { self.error = "无法读取或保存配置草稿，请确认其他窗口已退出并保留原文件。" }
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

private struct WireGuardReview: View {
    let name: String
    let metadata: WGMetadata
    @State private var targets = ""
    @State private var result: Result<Int, ManagedWireGuardInputError>?
    @State private var checking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("检查 WireGuard 分流范围").font(.title2.bold())
            Text(name).lineLimit(1)
            Text("填写希望通过 WireGuard 访问的 IPv4 地址或网段，每行一项。这里的方向与第三方 VPN 的直连规则相反。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $targets).font(.body.monospaced()).frame(height: 110)
                .border(.separator).disabled(checking).accessibilityLabel("通过 WireGuard 访问的目标")
                .onChange(of: targets) { result = nil }
            if let result {
                switch result {
                case .success(let count):
                    SplitNotice(text: "范围检查通过，合并为 \(count) 条 VPN 路由。尚未建立连接或验证出口。")
                case .failure(let error):
                    SplitNotice(text: error == .policy ? "请输入 IPv4 地址或对齐的网段，例如 10.0.0.7 或 10.0.0.0/24。" : error.message,
                                warning: true)
                }
            }
            Text("只检查已导入的配置结构。不会保存这些输入、访问密钥或更改网络。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(checking ? "检查中…" : "检查范围") {
                    checking = true
                    let input = targets
                    Task { @MainActor in
                        result = await Task.detached { [metadata] in
                            do { return Result<Int, ManagedWireGuardInputError>.success(
                                try ManagedWireGuardInput.reviewDraft(metadata, targets: input)) }
                            catch { return .failure(error as? ManagedWireGuardInputError ?? .configuration) }
                        }.value
                        checking = false
                    }
                }.buttonStyle(.borderedProminent).disabled(checking || targets.isEmpty)
            }
        }.frame(width: 445).padding(24)
    }
}
#endif
