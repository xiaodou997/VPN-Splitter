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
    @State private var advanced = false

    private var locked: Bool { tunnel.locked || helper.locksRules || connections.locked || choosing }
    private var stage: TunnelPanelStage {
        .resolve(submitted: tunnel.submitted, recovery: tunnel.recovery, loaded: tunnel.loaded,
                 matches: tunnel.matches(connections))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: stage == .recovery ? "exclamationmark.shield" : "checkmark.shield",
                         title: stage.title)
            if let selected = connections.selected, stage != .recovery {
                Text(selected.draft.name + "  /  " + (selected.rules.editor.draft?.name ?? "尚未选择方案"))
                    .font(.headline).lineLimit(1).truncationMode(.middle)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tunnel.problem || tunnel.working || tunnel.activating || stage == .running || stage == .recovery {
                        SplitNotice(text: tunnel.working ? "正在检查，请稍候…" : tunnel.message,
                                    warning: tunnel.problem || stage == .recovery)
                    }
                    switch stage {
                    case .running:
                        SplitFact(title: "系统状态", value: tunnel.status)
                    case .recovery:
                        Text("请回到原来的网络再检查。确认前无法开始新的分流，也不会删除其他网络的设置。")
                            .fixedSize(horizontal: false, vertical: true)
                    case .inspect:
                        Text("先核对这台 Mac 上已保存的 VPN 设置。如果缺少连接凭据，下一步会请你选择原始文件。")
                            .fixedSize(horizontal: false, vertical: true)
                    case .file:
                        Text(tunnel.profile == nil ? "这里仅保存了连接信息。请选择原来的 .conf 文件，以便核对并安全保存密钥。" :
                             "已保存的连接与当前方案不同。请重新选择原始配置文件，核对后再替换。")
                            .fixedSize(horizontal: false, vertical: true)
                        SplitNotice(text: "请选择可信来源的原始文件。名称相同的文件也可能使用不同的密钥。")
                    case .ready:
                        if let selected = connections.selected {
                            let targets = selected.rules.editor.draft?.enabledRules ?? []
                            Text("只有以下 IPv4 地址走 VPN。其他地址直接连接，域名解析（DNS）保持原样。")
                                .fixedSize(horizontal: false, vertical: true)
                            ScrollView {
                                SplitPanel {
                                    ForEach(targets) { rule in
                                        SplitFact(title: rule.target, value: "走 VPN")
                                    }
                                }
                            }.frame(height: min(97, CGFloat(targets.count) * 46))
                        }
                        SplitNotice(text: "应用不参与分流。IPv6 未覆盖，断线后不会阻止网络访问。")
                        Toggle("已断开其他 VPN，获准在隔离环境测试，并有独立恢复方式", isOn: $consent)
                            .disabled(locked)
                    }
                    if stage == .ready && !advanced {
                        Button("首次连接？查看 VPN 扩展权限") { advanced = true }.buttonStyle(.borderless)
                    }
                    if stage == .ready || stage == .file || stage == .inspect {
                        DisclosureGroup("系统扩展与连接检查", isExpanded: $advanced) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("首次连接需要允许 VPN 扩展。若已批准，无需重复申请。")
                                    .font(.callout).foregroundStyle(.secondary)
                                HStack {
                                    Button("申请扩展权限…") { confirmation = .activate }
                                    if stage != .inspect { Button("重新检查配置") { perform(.reload) } }
                                    if stage == .ready {
                                        Button("仅检查连接…") { confirmation = .check }.disabled(!consent)
                                    }
                                }.disabled(locked)
                                if !tunnel.problem && !tunnel.working { Text(tunnel.message).font(.callout) }
                            }.padding(.top, 8)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 365)
                .scrollBounceBehavior(.basedOnSize)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if tunnel.working || tunnel.activating { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                switch stage {
                case .running:
                    Button("停止 WireGuard", role: .destructive) {
                        if confirmSplitStop(managed: true) { tunnel.stop() }
                    }.buttonStyle(.bordered)
                case .recovery:
                    Button("重新检查") { perform(.recover) }.disabled(tunnel.working)
                case .inspect:
                    Button("检查已存连接") { perform(.reload) }.disabled(locked)
                case .file:
                    Button("选择原始文件…") { choose() }.disabled(locked || !connections.canReview)
                case .ready:
                    Button("连接 VPN…") { confirmation = .connect }.disabled(locked || !consent)
                }
            }.buttonStyle(SplitPrimaryStyle()).controlSize(.large)
        }
        .padding(26).frame(width: 526)
        .onChange(of: connections.selected?.rules.editor.workspace.revision) {
            consent = false
            confirmation = nil
        }
        .onChange(of: tunnel.recovery) { _, pending in
            if !pending && !tunnel.problem { dismiss() }
        }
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
        case .activate: "允许本应用的 VPN 扩展建立和断开 WireGuard 连接。系统可能要求批准替换旧版扩展。"
        case .save: "将所选文件中的凭据和当前规则保存到本机私有钥匙串，替换系统中选中的 WireGuard 配置。不会连接。"
        case .check: "将已保存的配置交给系统扩展进行检查。本次不会建立 VPN 连接。"
        case .connect: "仅启用列表中的网站和 IPv4 规则。重叠或共享地址也会受影响。停止后请核查路由与 DNS。"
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

enum TunnelPanelStage {
    case running, recovery, inspect, file, ready

    static func resolve(submitted: Bool, recovery: Bool, loaded: Bool, matches: Bool) -> Self {
        if submitted { return .running }
        if recovery { return .recovery }
        if !loaded { return .inspect }
        return matches ? .ready : .file
    }

    var title: String {
        switch self {
        case .running: "本次连接详情"
        case .recovery: "网络需要检查"
        case .inspect: "准备连接 VPN"
        case .file: "需要原始配置文件"
        case .ready: "确认连接 VPN？"
        }
    }
}
#endif
