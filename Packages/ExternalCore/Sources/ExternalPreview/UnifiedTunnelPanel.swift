// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ProviderConfiguration

struct UnifiedTunnelPanel: View {
    @ObservedObject var tunnel: UnifiedTunnel
    @ObservedObject var connections: ConnectionSelection
    @ObservedObject var helper: ExternalHelperModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation: UnifiedTunnel.Action?
    @State private var choosing = false
    @State private var consent = false

    private var locked: Bool { tunnel.locked || helper.locksRules || connections.locked || choosing }
    private var published: String {
        guard tunnel.loaded else { return "尚未读取系统配置" }
        guard let profile = tunnel.profile else { return "未保存到系统" }
        let suffix = tunnel.matches(connections) ? "与当前方案一致" : "与当前方案不同，请重新保存"
        return "版本 \(profile.generation) · " + suffix
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SplitIcon(symbol: "shield")
                Text("WireGuard").font(.title.bold())
                Spacer()
                Text(tunnel.status).foregroundStyle(.secondary)
            }
            if let selected = connections.selected {
                Text(selected.draft.name + "  /  " + (selected.rules.editor.draft?.name ?? "尚未选择方案"))
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text("选中的 IPv4 目标走 WireGuard，其他目标直连。应用仅保存，不更改 DNS。")
                let targets = selected.rules.editor.draft?.enabledRules ?? []
                if !targets.isEmpty {
                    ScrollView {
                        Text(targets.map(\.target).joined(separator: "\n")).font(.body.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 78)
                }
            }
            SplitNotice(text: tunnel.message, warning: tunnel.problem)
            if !tunnel.submitted && !tunnel.recovery {
                HStack {
                    Text(published).foregroundStyle(.secondary)
                    Spacer()
                    Button("读取已存配置") { perform(.reload) }.disabled(locked)
                }
                HStack {
                    Button("启用系统扩展…") { confirmation = .activate }
                    Button("选择原始配置并保存…") { choose() }.disabled(!tunnel.loaded || !connections.canReview)
                    Button("连接前检查…") { confirmation = .check }.disabled(!tunnel.matches(connections) || !consent)
                }.disabled(locked)
                Toggle("已断开其他 VPN，获准在隔离环境测试，并有独立恢复方式", isOn: $consent)
                    .disabled(locked)
                Text("仅限单对端 IPv4。IPv6 未覆盖，不提供系统级断网保护。").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if tunnel.working || tunnel.activating { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if tunnel.submitted {
                    Button("停止 WireGuard", role: .destructive) { tunnel.stop() }
                } else if tunnel.recovery {
                    Button("核查停止恢复") { perform(.recover) }.disabled(tunnel.working)
                } else {
                    Button("连接 WireGuard…") { confirmation = .connect }
                        .buttonStyle(.borderedProminent)
                        .disabled(locked || !consent || !tunnel.matches(connections))
                }
            }
        }
        .padding(26).frame(width: 552)
        .confirmationDialog("确认本次操作", isPresented: Binding(get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }), titleVisibility: .visible, presenting: confirmation) { action in
            Button(confirmLabel(action)) { perform(action) }
            Button("取消", role: .cancel) {}
        } message: { action in Text(details(action)) }
    }

    private func confirmLabel(_ action: UnifiedTunnel.Action) -> String {
        switch action {
        case .activate: "请求系统批准"
        case .save: "保存到钥匙串和系统 VPN"
        case .check: "提交连接前检查"
        case .connect: "确认连接"
        default: "核查"
        }
    }
    private func details(_ action: UnifiedTunnel.Action) -> String {
        switch action {
        case .activate: "请求启用本应用内的 Packet Tunnel 系统扩展。系统可能要求批准替换旧版扩展。"
        case .save: "将所选文件中的凭据和当前规则保存到本机私有钥匙串，替换系统中选中的 WireGuard 配置。不会连接。"
        case .check: "向已认证的系统扩展交付已保存的配置。检查结束后扩展会退出本次启动，不运行隧道。"
        case .connect: "仅启用列表中的 IPv4 规则。重叠或共享地址也会受影响。停止后请核查路由与 DNS。"
        default: "只读核查。"
        }
    }
    private func perform(_ action: UnifiedTunnel.Action) {
        switch action {
        case .check, .connect: guard consent else { return }
        default: break
        }
        consent = false
        tunnel.perform(action, source: connections, helper: helper)
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data]
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        choosing = true
        defer { choosing = false }
        if panel.runModal() == .OK, let url = panel.url { confirmation = .save(url) }
    }
}
#endif
