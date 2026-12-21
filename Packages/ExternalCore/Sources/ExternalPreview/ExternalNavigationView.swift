// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import ExternalControl

enum ExternalSidebarSection: String {
    case rules, connections, diagnostics, recovery, flow, permission
}

struct ExternalRootView: View {
    @ObservedObject var model: ExternalModel
    @ObservedObject var profiles: ExternalProfilesModel
    @ObservedObject var connections: ConnectionSelection
    @ObservedObject var tunnel: UnifiedTunnel
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var flowBridge: ExternalFlowBridgeModel
    @ObservedObject var watchdog: ExternalWatchdogModel
    @Binding var selection: ExternalSidebarSection
    @Environment(\.openSettings) private var openSettings
    @State private var showBlocked = false
    @State private var showTunnel = false

    private var switchLocked: Bool {
        tunnel.locked || helper.locksRules || helper.active || profiles.busy || profiles.hasUnsavedChanges || connections.locked
    }
    private var selectedRules: [ExternalSavedRule] { profiles.editor.draft?.enabledRules ?? [] }
    private var title: String {
        if helper.active { return "关闭分流" }
        if helper.prepared { return helper.cleanupUnconfirmed ? "正在开启…" : "请确认规则" }
        if helper.needsRecovery { return "检查恢复状态" }
        if tunnel.submitted { return "停止 WireGuard" }
        if tunnel.working || tunnel.activating { return "正在处理…" }
        if tunnel.recovery { return "核查停止恢复" }
        if helper.busy { return "正在检查…" }
        if connections.busy { return "正在检查…" }
        if let rules = connections.selected?.rules {
            if rules.hasUnsavedChanges { return "完成编辑" }
            if tunnel.trial && connections.canReview {
                return tunnel.matches(connections) ? "连接 WireGuard…" : "设置 WireGuard…"
            }
            return connections.canReview ? "检查分流范围" : "添加 IPv4 目标"
        }
        if !profiles.batchText.isEmpty { return "完成添加" }
        if profiles.hasRouteUnsupportedRules { return "检查规则" }
        if profiles.hasUnsavedChanges { return "完成编辑" }
        if selectedRules.isEmpty { return "添加规则" }
        return ExternalDetection.hasEmbeddedHelper ? "开启分流" : "预览规则"
    }
    private var status: String {
        if helper.active { return "分流已开启" }
        if helper.needsRecovery { return "上次清理未确认" }
        if helper.prepared { return "正在核对本次变更" }
        if tunnel.trial && (connections.managed || tunnel.locked) { return tunnel.status }
        if connections.managed { return "WireGuard 草稿 · 未连接" }
        if !ExternalDetection.hasEmbeddedHelper { return "只读预览" }
        if profiles.hasUnsavedChanges { return "有未保存的修改" }
        return "分流未开启"
    }
    private var disabled: Bool {
        if helper.active || helper.needsRecovery { return helper.busy }
        if tunnel.submitted { return false }
        if connections.busy || tunnel.working || tunnel.activating { return true }
        if tunnel.recovery { return helper.busy }
        if let rules = connections.selected?.rules {
            return helper.locksRules || rules.busy || rules.editor.mustReload || !rules.editor.loaded
        }
        return helper.busy || helper.prepared || profiles.busy || !profiles.editor.loaded || profiles.editor.mustReload
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 294)
            Rectangle().fill(SplitStyle.separator).frame(width: 1)
            VStack(alignment: .leading, spacing: 14) {
                if let event = watchdog.activeAlert {
                    ExternalWatchdogAlertBanner(event: event, watchdog: watchdog, helper: helper)
                }
                if let feedback = helper.feedback, !connections.managed, !helper.needsRecovery, !helper.prepared {
                    HStack {
                        SplitNotice(text: feedback, warning: true)
                        Button { helper.dismissFeedback() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("关闭提示")
                    }
                }
                if helper.prepared {
                    ExternalHelperSessionPanel(helper: helper, profiles: profiles)
                } else {
                    page
                }
            }.padding(.horizontal, 28).padding(.bottom, 26).padding(.top, 38)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(SplitStyle.background)
        }
        .frame(minWidth: 832, minHeight: 570)
        .background(SplitStyle.paper)
        .tint(SplitStyle.tint)
        .sheet(isPresented: $showTunnel) {
            UnifiedTunnelPanel(tunnel: tunnel, connections: connections, helper: helper)
        }
        .modifier(ExternalDetection(model: model, helper: helper, externalSelected: connections.externalSelected))
        .onChange(of: connections.selected?.draft.id) {
            model.cancel()
            if connections.managed { watchdog.stop() }
            showBlocked = false
            if !helper.locksRules && !helper.active { helper.invalidate() }
            selection = .rules
        }
        .onChange(of: profiles.changeID) { _, _ in
            model.rules = profiles.enabledRules
            if !helper.cleanupUnconfirmed && !helper.busy { helper.invalidate() }
            showBlocked = false
        }
        .onChange(of: helper.needsRecovery) { _, value in if value { selection = .recovery } }
        .onChange(of: helper.active) { _, value in if value { selection = .rules } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if selection == .permission { helper.refresh() }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                SplitLandscape(active: helper.active || tunnel.submitted)
                Label("VPN Splitter", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 19, weight: .bold, design: .rounded)).padding(.top, 42)
            }
            .frame(height: 197)
            .overlay(alignment: .bottom) {
                Button(action: primary) {
                    Image(systemName: helper.needsRecovery ? "exclamationmark.shield" : connections.managed && !tunnel.trial ? "checklist" : "power")
                        .font(.system(size: 42, weight: .medium))
                        .foregroundStyle(helper.active ? .white : helper.needsRecovery ? Color.orange : SplitStyle.tint)
                        .frame(width: 104, height: 104)
                        .background(helper.active ? Color.teal : SplitStyle.paper, in: .circle)
                        .overlay(Circle().strokeBorder(.white.opacity(0.26), lineWidth: 1))
                        .shadow(color: .indigo.opacity(0.14), radius: 14, y: 6)
                        .background(Circle().fill(.white.opacity(0.22)).padding(-8))
                        .contentShape(.circle)
                }.buttonStyle(.plain).offset(y: 52).accessibilityLabel(title)
                    .disabled(disabled)
            }
            Button(title, action: primary).buttonStyle(.plain).font(.system(size: 23, weight: .semibold))
                .disabled(disabled).padding(.top, 70)
            HStack(spacing: 7) {
                Circle().fill(helper.active ? Color.teal : helper.needsRecovery ? .orange : .secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(status).foregroundStyle(.secondary)
            }.padding(.top, 7)
            if helper.active {
                Text("实际出口待验证").font(.caption).foregroundStyle(.secondary).padding(.top, 3)
            }
            if let reason = model.detectionError, !helper.active, connections.externalSelected {
                Text(reason == .tunnelUnknown ? "请先在原 VPN 应用中连接" : "请检查原 VPN，点击下方连接卡片重试")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.top, 10)
            }
            Spacer(minLength: 18)
            Button {
                if !helper.prepared { selection = .connections }
                if !connections.managed { model.detect(previewRules: false) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: connections.managed ? "shield" : model.busy ? "clock" : "point.3.connected.trianglepath.dotted")
                        .font(.title2).foregroundStyle(connections.managed || model.detectionError == nil ? SplitStyle.tint : .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(connections.managed ? "WireGuard" : "使用已有 VPN").fontWeight(.semibold)
                        Text(connections.selected?.draft.name ?? model.detectionTitle).lineLimit(1).truncationMode(.middle)
                        Text(connections.managed ? "切换连接方式" : "切换连接方式 · WireGuard").font(.caption).foregroundStyle(SplitStyle.tint)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.padding(14).background(SplitStyle.tint.opacity(0.065), in: .rect(cornerRadius: 13))
                    .contentShape(.rect)
            }.buttonStyle(.plain).disabled(helper.prepared).padding(.horizontal, 20)
            HStack {
                Button { selection = .rules } label: { Label("规则", systemImage: "list.bullet") }
                Spacer()
                Button { openSettings() } label: { Label("设置", systemImage: "gearshape") }
                Spacer()
                Menu {
                    Button("诊断与监测") { selection = .diagnostics }
                    Button("恢复检查") { selection = .recovery }
                    Divider()
                    Button("Flow 实验") { selection = .flow }.disabled(connections.managed)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("更多工具")
            }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 30)
                .padding(.vertical, 24).disabled(helper.prepared)
        }.background(SplitStyle.paper)
    }

    @ViewBuilder private var page: some View {
        if selection != .rules {
            Button("返回分流规则", systemImage: "chevron.left") { selection = .rules }.buttonStyle(.borderless)
        }
        switch selection {
        case .rules:
            if tunnel.trial && (connections.managed || tunnel.locked) {
                HStack {
                    Text(tunnel.message).font(.callout).foregroundStyle(tunnel.problem ? Color.orange : .secondary)
                        .lineLimit(2).help(tunnel.message)
                    Spacer()
                    if connections.managed && !tunnel.locked {
                        Button("检查范围") { connections.review() }.disabled(!connections.canReview)
                    }
                    Button("连接详情…") { showTunnel = true }
                }.disabled(helper.locksRules)
            }
            if let notice = connections.notice, !tunnel.locked {
                SplitNotice(text: notice, warning: connections.warning)
            }
            if showBlocked && !connections.managed && profiles.hasRouteUnsupportedRules {
                Button("停用全部不支持的规则并保存") {
                    for item in selectedRules where !item.kind.routeResolvable {
                        profiles.editRule(item.id, enabled: false)
                    }
                    profiles.save()
                }.disabled(helper.locksRules || profiles.hasUnsavedChanges || !profiles.canSave)
            }
            if let chosen = connections.selected {
                ExternalProfilesPanel(profiles: chosen.rules, locked: tunnel.locked || connections.busy || helper.locksRules)
                    .id(chosen.draft.id)
            } else {
                ExternalProfilesPanel(profiles: profiles, locked: helper.locksRules)
                    .disabled(tunnel.locked || connections.busy)
            }
        case .connections:
            ExternalConnections(model: model, connections: connections, locked: switchLocked, trial: tunnel.trial) { selection = .rules }
        case .diagnostics:
            diagnostics
        case .recovery:
            Text("恢复检查").font(.title.bold())
            Text("核查上次分流是否已清理。只处理本应用添加的例外，不会断开原 VPN。")
                .foregroundStyle(.secondary)
            ExternalRecoveryPanel(helper: helper).disabled(tunnel.locked)
        case .flow:
            if !connections.managed && !tunnel.locked {
                ExternalFlowPage(profiles: profiles, flowBridge: flowBridge, locked: helper.locksRules)
            }
        case .permission:
            permission
        }
    }

    private func primary() {
        guard !disabled else { return }
        if helper.active { helper.stop(); return }
        if helper.needsRecovery { selection = .recovery; helper.auditRecovery(); return }
        selection = .rules
        if tunnel.submitted { tunnel.stop(); return }
        if tunnel.recovery || (connections.managed && tunnel.trial && connections.canReview) {
            showTunnel = true
            return
        }
        if connections.managed {
            if connections.canReview { connections.review() }
            else { NotificationCenter.default.post(name: .splitFocusTarget, object: nil) }
            return
        }
        if profiles.hasRouteUnsupportedRules && !profiles.hasUnsavedChanges { showBlocked = true; return }
        if profiles.hasUnsavedChanges || selectedRules.isEmpty {
            NotificationCenter.default.post(name: .splitFocusTarget, object: nil)
            return
        }
        guard ExternalDetection.hasEmbeddedHelper else {
            preview(); return
        }
        helper.refresh()
        guard helper.registration == "enabled" else { selection = .permission; return }
        helper.prepare(profiles)
    }

    private func preview() {
        selection = .diagnostics
        model.rules = profiles.enabledRules
        model.detect(previewRules: !profiles.enabledRules.isEmpty)
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("允许管理分流").font(.title.bold())
            Text("首次使用需批准本机辅助服务。它只能管理有限的直连例外，开启前你还可以核对目标。")
            switch helper.registration {
            case "enabled":
                Label("已获得系统授权", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                Button("继续核对规则") { primary() }.buttonStyle(.borderedProminent)
            case "requiresApproval":
                Text("在系统设置中允许 VPN Splitter 的后台项目，然后回到这里。")
                Button("打开系统设置") { helper.openSettings() }
            case "requiresSignedBuild":
                SplitNotice(text: "请使用签名控制版，普通预览版不能授权。", warning: true)
            default:
                Text("请先将签名控制版放入“应用程序”文件夹，再申请授权。")
                Button("申请系统授权") { helper.register() }.buttonStyle(.borderedProminent)
            }
            HStack {
                Button("检查授权状态") { helper.refresh() }
                Button("应用设置") { openSettings() }
            }
            if helper.registration != "enabled" { Text(helper.message).foregroundStyle(.secondary) }
        }.disabled(helper.locksRules)
    }

    private var diagnostics: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("诊断与监测").font(.title.bold())
                HStack {
                    Button("检测当前网络") { model.detect(previewRules: false) }.disabled(model.busy)
                    if !connections.managed {
                        Button("预览 IPv4 规则") { model.rules = profiles.enabledRules; model.detect(previewRules: true) }
                            .disabled(model.busy || profiles.busy || profiles.hasUnsavedChanges ||
                                      profiles.hasRouteUnsupportedRules || profiles.enabledRules.isEmpty)
                    }
                    Button(watchdog.running ? "停止监测" : "开始只读监测") {
                        if watchdog.running { watchdog.stop() } else { watchdog.start() }
                    }
                }
                Text(model.message).textSelection(.enabled)
                if model.notificationsUnavailable { SplitNotice(text: "网络变化通知不可用，请手动重新检测。", warning: true) }
                if let snapshot = model.observation {
                    Text("IPv4 路由 \(snapshot.routes.count) 条")
                    ForEach(snapshot.physicalPaths, id: \.self) { path in Text("\(path.interface) → \(path.gateway.description)") }
                    Text("隧道候选 " + snapshot.interfaces.filter { $0.isUp && $0.isTunnelCandidate }.map(\.name).joined(separator: ", "))
                }
                if let preview = model.preview {
                    ForEach(preview.proposals) { item in
                        Text("\(String(describing: item.destination)) → \(String(describing: item.gateway)) / \(item.interface) · \(item.disposition.rawValue)")
                    }
                }
                Text(connections.managed ? "这里显示第三方 VPN 的网络诊断。WireGuard 目标请在规则页检查。" : "此处只预览 IPv4 地址和网段，域名由签名控制版开启前解析。").foregroundStyle(.secondary)
                Divider()
                Text("系统服务").font(.headline)
                Text(helper.message).textSelection(.enabled)
                if let result = helper.response?.result {
                    Text("\(result.state.rawValue) · \(result.code) · \(result.diagnostic)").font(.caption.monospaced()).textSelection(.enabled)
                }
                Divider()
                Text(watchdog.healthTitle).font(.headline)
                Text(watchdog.healthDetail)
                ForEach(watchdog.events.prefix(8)) { record in Text(watchdog.eventSummary(record.event)).font(.caption) }
                Text(ExternalCore.ExternalPreview.boundary).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ExternalPageHeader: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.largeTitle).bold()
            Text(subtitle).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// ADR-EX-INT-08: VPN anomaly banner. Responses are explicit clicks only:
/// stopping the Helper session revokes applied route exceptions (recovery
/// semantics, never a blackhole); pausing the Flow relay requires the Flow
/// Probe App because this process holds no Network Extension session.
private struct ExternalWatchdogAlertBanner: View {
    let event: ExternalWatchdogEvent
    @ObservedObject var watchdog: ExternalWatchdogModel
    @ObservedObject var helper: ExternalHelperModel
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text("VPN 状态异常：" + watchdog.eventSummary(event)).font(.headline)
                Text("可在此停止 Helper 分流会话（只撤销本工具添加的路由例外，不阻断联网）；Flow DIRECT relay 的暂停需在 Flow Probe App 点「暂停 DIRECT relay」，暂停后匹配的 TCP/UDP flow 会被关闭而不是直连。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("关闭分流") { helper.stop() }.disabled(helper.busy || !helper.active)
            Button("知道了") { watchdog.dismissAlert() }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.yellow.opacity(0.12))
    }
}

struct ExternalFlowPage: View {
    @ObservedObject var profiles: ExternalProfilesModel
    @ObservedObject var flowBridge: ExternalFlowBridgeModel
    let locked: Bool
    private var flowRules: Int {
        profiles.editor.draft?.rules.filter { $0.enabled && $0.kind.requiresFlowBackend }.count ?? 0
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ExternalPageHeader(title: "Flow 实验",
                    subtitle: "仅用于隔离环境测试。常规分流不会启动实验。")
                ExternalFlowTrial(bridge: flowBridge, locked: locked)
                if let draft = profiles.editor.draft, draft.rules.contains(where: { !$0.kind.routeResolvable }) {
                    GroupBox("实验规则") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("这些规则仅用于独立探针实验，启用后整套方案将无法用于常规分流。")
                            ForEach(draft.rules.filter { !$0.kind.routeResolvable }) { rule in
                                Toggle(rule.target, isOn: Binding(get: { rule.enabled }, set: { value in
                                    profiles.editRule(rule.id, enabled: value); profiles.save()
                                }))
                            }
                        }.disabled(locked || !profiles.canSave || profiles.hasUnsavedChanges)
                    }
                }
                GroupBox("FLOW-02 · DIRECT relay 试验通道") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button("导出 DIRECT 规则到 Flow 桥") {
                                if let draft = profiles.editor.draft { flowBridge.exportRules(profile: draft) }
                            }
                            .disabled(locked || flowBridge.busy || profiles.editor.draft == nil || profiles.busy || profiles.hasUnsavedChanges)
                        }
                        Text("导出只写本机 Flow 桥文件（仅试验通道，不含凭据或流量内容）；之后到 Flow Probe App 点「重载规则并更新探针配置」，重启探针后生效。匹配 DIRECT 的 TCP/UDP flow 将由 provider 经物理接口直连，失败即关闭，不回退到 VPN；UDP 只按应用/域名规则接管，仅 IP-CIDR 命中的 UDP flow 仍走原 VPN。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("FLOW-01D · 探针状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("当前方案 Flow 规则") { Text("\(flowRules)") }
                        Text(flowBridge.message).font(.callout).textSelection(.enabled)
                        if let snapshot = flowBridge.snapshot {
                            LabeledContent("配置数量") { Text("\(snapshot.configurationCount)") }
                            LabeledContent("配置启用") { Text(snapshot.configurationEnabled ? "是" : "否") }
                            LabeledContent("连接状态") { Text(snapshot.connectionStatus) }
                            LabeledContent("Provider message") { Text(snapshot.providerMessageStatus ?? "not_attempted") }
                            LabeledContent("报告时间") { Text(snapshot.capturedAt.formatted(date: .numeric, time: .standard)) }
                            if let report = snapshot.providerReport {
                                Divider()
                                LabeledContent("观察到的 TCP flows") { Text("\(report.tcp)") }
                                LabeledContent("带 App Signing ID") { Text("\(report.withSourceSigningIdentifier)") }
                                LabeledContent("带 remoteHostname") { Text("\(report.withRemoteHostname)") }
                                LabeledContent("带 remote endpoint") { Text("\(report.withRemoteEndpoint)") }
                                LabeledContent("App 身份可观察") { Text(report.appIdentityObservable ? "部分可见" : "未证实") }
                                LabeledContent("Hostname 可观察") { Text(report.hostnameObservable ? "部分可见" : "未证实") }
                                Divider()
                                LabeledContent("DIRECT 规则已装载") { Text("\(report.rulesLoaded)") }
                                LabeledContent("Relay 开始 / 进行中") { Text("\(report.relayStarted) / \(report.relayActive)") }
                                LabeledContent("Relay 完成 / 失败 / 取消") {
                                    Text("\(report.relayCompleted) / \(report.relayFailed) / \(report.relayCancelled)")
                                }
                                LabeledContent("因接口/上限拒绝") {
                                    Text("\(report.relayRefusedInterface) / \(report.relayRefusedLimit)")
                                }
                                LabeledContent("UDP relay 开始 / 进行中") {
                                    Text("\(report.relayUDPStarted) / \(report.relayUDPActive)")
                                }
                                LabeledContent("UDP relay 完成 / 失败 / 取消") {
                                    Text("\(report.relayUDPCompleted) / \(report.relayUDPFailed) / \(report.relayUDPCancelled)")
                                }
                                LabeledContent("UDP relay 因上限拒绝") { Text("\(report.relayUDPRefusedLimit)") }
                            } else {
                                Text("当前快照没有 provider 运行报告；可能未启动、未连接，或连接对象不支持 provider message。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack {
                            Button("读取最新本机报告") { flowBridge.reload() }.disabled(flowBridge.busy)
                            Button("清除本窗口显示") { flowBridge.clearView() }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("能力边界") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("TCP DIRECT relay") { Text("已实现（试验，真机未验证）") }
                        LabeledContent("UDP DIRECT relay") { Text("已实现（试验，真机未验证）") }
                        LabeledContent("UDP 接管范围") { Text("仅应用/域名规则；IP-CIDR 不接管 UDP") }
                        LabeledContent("DNS") { Text("路径不变，未匹配 UDP/53 走原 VPN") }
                        LabeledContent("未匹配 flow") { Text("交还系统 / 原 VPN 路径") }
                        Text("主程序只读 Flow Probe App 发布的脱敏本机快照，并只在显式点击时导出规则到本机 Flow 桥；不控制其 Network Extension 配置。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("应用名称的模糊匹配用于搜索和选择；真正执行会绑定稳定 App signing identity，而不是长期保存脆弱的进程显示名。")
                    .foregroundStyle(.secondary)
            }.padding(24)
        }
    }
}

struct ExternalSettingsView: View {
    @ObservedObject var helper: ExternalHelperModel
    var body: some View {
        Form {
            DetectionPreference()
            ExternalHelperSettingsPanel(helper: helper)
            Section("安全边界") {
                Text("授权 Helper 不等于允许应用规则。实际分流仍需预检、核对和本次明确确认。")
                Text("仅管理 IPv4 直连例外，不提供全局断网保护。")
            }
        }
        .formStyle(.grouped)
        .frame(width: 650, height: 445)
        .padding()
    }
}
#endif
