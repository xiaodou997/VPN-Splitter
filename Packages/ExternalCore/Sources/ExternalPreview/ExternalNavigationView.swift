// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers
import ExternalCore
import ExternalControl

enum ExternalSidebarSection: String {
    case rules, connections, diagnostics, recovery, flow, permission, start, applicationAuthorization, help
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
    @ObservedObject var preferences: ConsumerPreferences
    @ObservedObject var split: ApplicationSplit
    @ObservedObject var sites: SiteSplit
    @ObservedObject var wireGuard: ManagedConnection
    @State private var importing = false
    @State private var missedVPN = false
    @State private var stopped: String?
    @Environment(\.openSettings) private var openSettings
    @State private var showBlocked = false
    @State private var showTunnel = false
    @State private var reviewingApplications = false
    @State private var confirmApplicationAuthorization = false
    @State private var startsSites = false

    private var parts: SplitParts { .init(apps: split, sites: sites) }
    private var hasApplications: Bool { selectedRules.contains { $0.kind == .application } }
    private var hasSites: Bool { selectedRules.contains { $0.kind != .application } }
    private var switchLocked: Bool {
        parts.locked || split.phase == .authorizing || wireGuard.locked || tunnel.locked || helper.locksRules || helper.active || profiles.busy || profiles.hasUnsavedChanges || connections.locked
    }
    private var selectedRules: [ExternalSavedRule] { profiles.editor.draft?.enabledRules ?? [] }
    private var title: String {
        if parts.recovery { return "检查网络" }
        if parts.canStop { return "关闭分流" }
        if parts.stopping { return "正在关闭…" }
        if wireGuard.locked { return wireGuard.title }
        if split.phase == .authorizing { return "取消等待授权" }
        if helper.active { return "关闭分流" }
        if helper.prepared { return helper.cleanupUnconfirmed ? "正在开启…" : "请确认规则" }
        if helper.needsRecovery { return "检查网络" }
        if tunnel.submitted { return "断开连接" }
        if tunnel.working || tunnel.activating { return "正在处理…" }
        if tunnel.recovery { return "检查网络" }
        if helper.busy { return "正在检查…" }
        if connections.busy { return "正在检查…" }
        if let rules = connections.selected?.rules {
            if rules.hasUnsavedChanges { return "完成编辑" }
            if (tunnel.trial || wireGuard.enabled) && connections.canReview {
                return "连接 VPN"
            }
            if connections.selected?.mode.listsApplications == true, !connections.canReview { return "选择应用" }
            return connections.canReview ? "检查分流范围" : rules.editor.draft?.rules.contains(where: { $0.kind == .ipCIDR }) == true ? "选择规则" : "添加规则"
        }
        if !profiles.batchText.isEmpty { return "完成添加" }
        if ApplicationSplit.available {
            if profiles.hasUnsavedChanges { return "完成编辑" }
            return selectedRules.isEmpty ? "选择应用或网站" : "开启分流"
        }
        if profiles.hasRouteUnsupportedRules { return "检查规则" }
        if profiles.hasUnsavedChanges { return "完成编辑" }
        if selectedRules.isEmpty { return profiles.editor.draft?.rules.contains(where: { $0.kind != .application }) == true ? "选择规则" : "添加规则" }
        return ExternalDetection.hasEmbeddedHelper ? "开启分流" : "预览规则"
    }
    private var status: String {
        if parts.locked || (ApplicationSplit.available && !connections.managed) { return parts.status }
        if helper.active { return "分流已开启" }
        if helper.needsRecovery { return "上次清理未确认" }
        if helper.prepared { return "正在核对本次变更" }
        if tunnel.trial && (connections.managed || tunnel.locked) { return tunnel.status }
        if wireGuard.enabled && connections.managed { return wireGuard.status }
        if connections.managed { return "仅检查范围 · 未连接" }
        if !ExternalDetection.hasEmbeddedHelper { return "只读预览" }
        if profiles.hasUnsavedChanges { return "有未保存的修改" }
        return "分流未开启"
    }
    private var disabled: Bool {
        if split.phase == .authorizing { return false }
        if split.checkingExtension && !connections.managed { return true }
        if parts.locked { return !parts.canStop && !parts.recovery }
        if wireGuard.locked { return wireGuard.phase == .stopping }
        if helper.active || helper.needsRecovery { return helper.busy }
        if tunnel.submitted { return false }
        if connections.busy || tunnel.working || tunnel.activating { return true }
        if tunnel.recovery { return helper.busy }
        if let rules = connections.selected?.rules {
            return helper.locksRules || rules.busy || rules.editor.mustReload || !rules.editor.loaded
        }
        return helper.busy || helper.prepared || profiles.busy || !profiles.editor.loaded || profiles.editor.mustReload
    }

    private var welcome: Bool {
        !parts.locked && !preferences.welcomed && !connections.managed && connections.notice == nil &&
        profiles.editor.workspace.profiles.isEmpty && !profiles.hasUnsavedChanges &&
        !helper.locksRules && !tunnel.locked && (selection == .rules || selection == .start)
    }
    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 611 || geo.size.width < 900
            Group {
                if welcome && (profiles.busy || connections.busy) {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if welcome && profiles.editor.loaded {
                    ConsumerWelcome {
                        preferences.welcomed = true
                        selection = .rules
                        if model.observation == nil || model.detectionError != nil { missedVPN = true }
                    } importFile: { importing = true }
                } else {
                    workspace(geo.size, compact: compact)
                }
            }.environment(\.splitCompact, compact)
        }
        .frame(minWidth: 832, minHeight: 570)
        .background(SplitStyle.paper).tint(SplitStyle.tint)
        .sheet(isPresented: $importing) {
            ExternalConnections(detected: model.detectionTitle, connections: connections, locked: switchLocked,
                                trial: tunnel.trial, importOnly: true) {
                preferences.welcomed = true
                importing = false
                selection = .rules
            }.padding(24).frame(width: 470, height: 360)
        }
        .task { if ApplicationSplit.available { await split.refreshExtensionStatus() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if ApplicationSplit.available { Task { await split.refreshExtensionStatus() } }
        }
        .alert("先连接你常用的 VPN", isPresented: $missedVPN) {
            Button("先添加规则", role: .cancel) {}
            Button("重新检查") { model.detect(previewRules: false) }
        } message: { Text("请在原来的 VPN 应用中连接，再回到这里。你也可以先添加规则。") }
        .alert("允许 VPN Splitter 管理分流？", isPresented: $confirmApplicationAuthorization) {
            Button("取消", role: .cancel) {}
            Button("继续授权") {
                guard !disabled, !connections.managed, !profiles.hasUnsavedChanges else { return }
                if hasApplications { split.activate(profiles.editor.workspace, consent: true) }
                else { split.manageService(remove: false) }
            }
        } message: {
            Text(hasApplications ? "网络扩展识别所选应用。后台路由服务仅在分流期间管理临时直连地址，关闭后撤销。原 VPN 与 DNS 保持不变。请按 macOS 提示允许这两项权限。" :
                "后台路由服务仅在分流期间让你添加的网站和 IP 不走 VPN，关闭后撤销。原 VPN 与 DNS 保持不变。请按 macOS 提示允许。")
        }
        .onChange(of: selection, initial: true) { _, next in
            if next == .start {
                selection = .rules
                if !welcome { primary() }
            } else if next == .applicationAuthorization {
                selection = .rules
                if ApplicationSplit.available, !disabled, !connections.managed, !profiles.hasUnsavedChanges {
                    confirmApplicationAuthorization = true
                }
            }
        }
        .onChange(of: profiles.editor.loaded, initial: true) { _, loaded in
            if loaded && !profiles.editor.workspace.profiles.isEmpty { preferences.welcomed = true }
        }
        .onChange(of: connections.managed, initial: true) { _, managed in
            if managed { preferences.welcomed = true; importing = false }
        }
        .sheet(isPresented: $reviewingApplications) {
            ApplicationReviewPanel(workspace: profiles.editor.workspace) { review in
                guard !split.locked, split.phase == .idle, split.authorized, !connections.managed, !profiles.hasUnsavedChanges,
                      try ApplicationSelection(profiles.editor.workspace) == review.selection else {
                    throw ApplicationSplitFailure.changed
                }
                split.start(profiles.editor.workspace, review: review) {
                    try await ApplicationSelection(profiles.confirmedWorkspace())
                }
                // Confirming the applications opens everything that is switched on.
                if startsSites { startSites() }
            }
        }
        .sheet(isPresented: $showTunnel) {
            UnifiedTunnelPanel(tunnel: tunnel, connections: connections, helper: helper)
        }
        .modifier(ExternalDetection(model: model, helper: helper, externalSelected: connections.externalSelected))
        .onChange(of: connections.selected?.draft.id) {
            model.cancel()
            if connections.managed { watchdog.stop() }
            showBlocked = false; stopped = nil
            if !helper.locksRules && !helper.active { helper.invalidate() }
            selection = .rules
        }
        .onChange(of: profiles.changeID) { _, _ in
            model.rules = profiles.enabledRules
            if !helper.cleanupUnconfirmed && !helper.busy { helper.invalidate() }
            showBlocked = false
        }
        .onChange(of: split.phase, initial: true) { previous, phase in
            if phase == .recovery { selection = .recovery }
            else if phase == .idle && previous != .authorizing && split.feedback != nil { selection = .rules }
        }
        .onChange(of: sites.phase, initial: true) { _, phase in
            if phase == .recovery { selection = .recovery }
            else if phase == .idle && sites.feedback != nil { selection = .rules }
        }
        .onChange(of: helper.needsRecovery) { _, value in if value { selection = .recovery } }
        .onChange(of: helper.active) { previous, value in
            if value { selection = .rules; stopped = nil }
            else if previous && !helper.cleanupUnconfirmed && helper.response?.result.state == .closed && helper.feedback == nil {
                stopped = "分流已关闭。原 VPN 仍由原应用管理。"
            }
        }
        .onChange(of: tunnel.recovery) { previous, pending in
            if previous && !pending && !tunnel.problem { stopped = "已断开并核对 IPv4 路由和 DNS 设置。" }
        }
        .onChange(of: tunnel.working) { if tunnel.working { stopped = nil } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if selection == .permission && ExternalDetection.hasEmbeddedHelper { helper.refresh() }
        }
    }

    private func workspace(_ size: CGSize, compact: Bool) -> some View {
        HStack(spacing: 0) {
            sidebar(height: size.height, compact: compact).frame(width: min(400, max(278, size.width * 0.335)))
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
                if wireGuard.phase == .authorizing {
                    HStack {
                        SplitNotice(text: "请在「\(ApplicationSplit.extensionSettingsPath)」中允许 VPN Splitter，然后会自动继续连接。")
                        Button("打开系统设置") { split.openExtensionSettings() }
                    }
                }
                if split.phase == .authorizing {
                    VStack(alignment: .leading, spacing: 8) {
                        SplitNotice(text: split.preparing ? "正在检查 VPN、应用版本和签名。" :
                            "请在「\(ApplicationSplit.extensionSettingsPath)」中允许 VPN Splitter。")
                        HStack {
                            Spacer()
                            if !split.preparing {
                                Button("打开系统设置") { split.openExtensionSettings() }
                            }
                            Button("取消等待") { split.stop() }
                        }
                    }
                }
                if split.selection != nil || sites.selection != nil {
                    SplitSessionPanel(split: split, sites: sites, hasApplications: hasApplications, hasSites: hasSites,
                                      startApplications: { openApplications(withSites: false) }, startSites: { startSites() })
                } else if helper.prepared {
                    ExternalHelperSessionPanel(helper: helper, profiles: profiles)
                } else {
                    page
                }
            }.padding(.horizontal, compact ? 24 : 34).padding(.bottom, compact ? 20 : 24)
                .padding(.top, compact ? 29 : 38)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(SplitStyle.background)
        }
    }

    private func sidebar(height: CGFloat, compact: Bool) -> some View {
        let diameter: CGFloat = compact ? 104 : 116
        let live = parts.running || helper.active || tunnel.submitted || wireGuard.running
        let warning = parts.recovery || helper.needsRecovery || (tunnel.recovery && !tunnel.submitted) || tunnel.problem || wireGuard.unanswered
        return VStack(spacing: 0) {
            ZStack(alignment: .top) {
                SplitLandscape()
                HStack(spacing: 8) {
                    SplitMascot(size: 33)
                    Text("VPN Splitter").font(.system(size: 21, weight: .bold, design: .rounded))
                }.padding(.top, compact ? 45 : 53)
            }
            .frame(height: min(330, height * 0.4))
            Button(action: primary) {
                Image(systemName: warning ? "exclamationmark.triangle" : "power")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(live ? .white : warning ? SplitStyle.amber : SplitStyle.tint)
                    .frame(width: diameter, height: diameter)
                    .background {
                        if live { Circle().fill(SplitStyle.gradient) }
                        else { Circle().fill(SplitStyle.paper).overlay(Circle().fill(SplitStyle.tint.opacity(0.025))) }
                    }
                    .overlay(Circle().strokeBorder(SplitStyle.paper, lineWidth: 5))
                    .shadow(color: .indigo.opacity(0.2), radius: 15, y: 7)
                    .background(Circle().fill(.white.opacity(0.23)).padding(-8))
                    .contentShape(.circle)
            }.buttonStyle(.plain).padding(.top, -diameter/2).accessibilityLabel(title).disabled(disabled)
            Button(title, action: primary).buttonStyle(.plain).font(.system(size: 24, weight: .bold))
                .disabled(disabled).padding(.top, compact ? 17 : 24)
            HStack(spacing: 7) {
                Circle().fill(warning ? Color.orange : live ? .green : .secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(status).foregroundStyle(SplitStyle.muted)
            }.padding(.top, 7)
            if live && !parts.locked {
                Text(wireGuard.running ? connections.selected?.mode.choice ?? "" : "仅指定网站和 IP · 实际出口待核实").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            if let reason = model.detectionError, !helper.active, connections.externalSelected {
                Button(reason == .tunnelUnknown ? "请在原应用连接 VPN 后重新检查" : "检查原 VPN 后重试") {
                    model.detect(previewRules: false)
                }.font(.callout).buttonStyle(.borderless).padding(.top, 8).disabled(model.busy)
            }
            if tunnel.trial && (connections.managed || tunnel.locked) {
                HStack(spacing: 15) {
                    if connections.managed && !tunnel.locked {
                        Button("检查范围") { connections.review() }.disabled(!connections.canReview)
                    }
                    Button("连接详情…") { showTunnel = true }
                }.disabled(helper.locksRules).buttonStyle(.borderless).padding(.top, 10)
            }
            Spacer(minLength: 10)
            Button {
                selection = .connections
            } label: {
                HStack(spacing: 12) {
                    SplitIcon(symbol: connections.managed ? "shield" : "link")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(connections.selected?.draft.name ?? "已有 VPN").font(.system(size: 15, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Text(connections.managed ? "WireGuard" : model.detectionTitle)
                            .font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").foregroundStyle(SplitStyle.muted)
                }.padding(15).background(SplitStyle.background, in: .rect(cornerRadius: 15))
                    .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(SplitStyle.separator))
                    .contentShape(.rect)
            }.buttonStyle(.plain).disabled(helper.prepared || (parts.locked && !parts.recovery)).padding(.horizontal, compact ? 16 : 23)
                .accessibilityHint("切换连接方式")
            HStack {
                Button("设置", systemImage: "gearshape") { openSettings() }
                Spacer()
                Button("帮助与恢复", systemImage: "questionmark.circle") { selection = .help }
            }.buttonStyle(.plain).foregroundStyle(SplitStyle.muted).padding(.horizontal, compact ? 22 : 31)
                .frame(height: compact ? 64 : 75).disabled(helper.prepared || (parts.locked && !parts.recovery))
        }.frame(maxHeight: .infinity).background(SplitStyle.paper)
    }

    @ViewBuilder private var page: some View {
        if selection != .rules {
            Button("返回分流规则", systemImage: "chevron.left") { selection = .rules }.buttonStyle(.borderless)
        }
        switch selection {
        case .start, .applicationAuthorization:
            ProgressView()
        case .help:
            SplitHeading(symbol: "questionmark.circle", title: "帮助与恢复")
            SplitPanel {
                helpRow("恢复检查", "检查上次分流留下的更改。", "arrow.clockwise", .recovery)
                Divider()
                helpRow("诊断摘要", "查看连接状态和网络检查结果。", "waveform.path.ecg", .diagnostics)
                Divider()
                helpRow("连接方式", "切换 VPN 或添加 WireGuard 配置。", "link", .connections)
            }
        case .rules:
            if let feedback = split.feedback {
                HStack {
                    SplitNotice(text: feedback, warning: split.failed || split.phase == .recovery)
                    if !split.locked { Button("知道了") { split.dismiss() } }
                }
            }
            if let feedback = sites.feedback {
                HStack {
                    SplitNotice(text: feedback, warning: sites.failed || sites.phase == .recovery)
                    if !sites.locked { Button("知道了") { sites.dismiss() } }
                }
            }
            if let stopped, !helper.active && !tunnel.locked {
                HStack {
                    SplitNotice(text: stopped)
                    Button("知道了") { self.stopped = nil }
                }
            }
            if tunnel.trial && (tunnel.locked || connections.managed && tunnel.problem) {
                SplitNotice(text: tunnel.message, warning: tunnel.problem || (tunnel.recovery && !tunnel.submitted))
            }
            if let feedback = wireGuard.feedback, connections.managed {
                HStack {
                    SplitNotice(text: feedback, warning: wireGuard.failed)
                    if wireGuard.needs == .file { Button("选择文件…") { chooseFile() } }
                    Button("知道了") { wireGuard.dismiss() }
                }
            }
            if wireGuard.unanswered {
                SplitNotice(text: "服务器还没有回应，走 VPN 的流量暂时不通。请确认配置仍然有效，并且当前网络没有拦截 VPN。", warning: true)
            }
            if let notice = connections.notice, !tunnel.locked {
                HStack {
                    SplitNotice(text: notice, warning: connections.warning)
                    Button { connections.dismissNotice() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭检查结果")
                }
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
                ExternalProfilesPanel(profiles: chosen.rules, locked: parts.locked || tunnel.locked || wireGuard.locked || connections.busy || helper.locksRules, metadata: chosen.metadata,
                                      choose: wireGuard.enabled ? { @MainActor mode in connections.choose(mode) } : nil)
                    .id("\(chosen.draft.id) \(chosen.mode)")
            } else {
                ExternalProfilesPanel(profiles: profiles, locked: helper.locksRules || parts.locked, applications: ApplicationSplit.available)
                    .disabled(tunnel.locked || connections.busy)
            }
        case .connections:
            ExternalConnections(detected: model.detectionTitle, connections: connections, locked: switchLocked, trial: tunnel.trial) { selection = .rules }
        case .diagnostics:
            diagnostics
        case .recovery:
            SplitHeading(symbol: "arrow.clockwise", title: "检查网络")
            Text("核查上次分流是否已清理。只处理本应用添加的例外，不会断开原 VPN。")
                .foregroundStyle(.secondary)
            if ApplicationSplit.available {
                SplitNotice(text: (sites.phase == .recovery ? sites.feedback : nil) ?? split.feedback ??
                    "检查本应用留下的代理配置和临时路由，保留系统扩展与规则。", warning: parts.recovery)
                Button(parts.recovery ? "重试停止并核查" : "检查残留") { parts.recover() }
                    .buttonStyle(SplitPrimaryStyle())
            } else if tunnel.recovery || tunnel.submitted {
                SplitNotice(text: tunnel.message, warning: true)
                Button("查看 WireGuard 状态") { showTunnel = true }.buttonStyle(SplitPrimaryStyle())
            } else if ExternalDetection.hasEmbeddedHelper {
                ExternalRecoveryPanel(helper: helper).disabled(tunnel.locked)
            } else {
                SplitNotice(text: "请使用原来开启分流的签名应用检查网络。此预览版不能操作辅助服务。")

            }
        case .flow:
            if !connections.managed && !tunnel.locked {
                ExternalFlowPage(profiles: profiles, flowBridge: flowBridge, locked: helper.locksRules)
            }
        case .permission:
            permission
        }
    }

    private func helpRow(_ title: String, _ detail: String, _ icon: String, _ next: ExternalSidebarSection) -> some View {
        Button {
            selection = next
        } label: {
            HStack(spacing: 12) {
                SplitIcon(symbol: icon)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(SplitStyle.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding().contentShape(.rect)
        }.buttonStyle(.plain)
    }

    private func primary() {
        guard !disabled else { return }
        stopped = nil
        if split.phase == .authorizing { split.stop(); return }
        if parts.canStop {
            parts.stop()
            return
        }
        if parts.recovery { selection = .recovery; return }
        if helper.active { if confirmSplitStop(managed: false), helper.active { helper.stop() }; return }
        if helper.needsRecovery { selection = .recovery; helper.auditRecovery(); return }
        selection = .rules
        if wireGuard.locked { wireGuard.stop(); return }
        if tunnel.submitted { if confirmSplitStop(managed: true), tunnel.submitted { tunnel.stop() }; return }
        if tunnel.recovery || (connections.managed && tunnel.trial && connections.canReview) {
            showTunnel = true
            return
        }
        if connections.managed {
            if connections.canReview && wireGuard.enabled { wireGuard.connect(connections) }
            else if connections.canReview { connections.review() }
            else { NotificationCenter.default.post(name: .splitFocusTarget, object: nil) }
            return
        }
        if ApplicationSplit.available {
            guard !profiles.hasUnsavedChanges, !selectedRules.isEmpty else {
                NotificationCenter.default.post(name: .splitFocusTarget, object: nil)
                return
            }
            if hasApplications { openApplications(withSites: hasSites) }
            else { startSites() }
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
        if model.detectionError == .tunnelUnknown { missedVPN = true; return }
        helper.refresh()
        guard helper.registration == "enabled" else { selection = .permission; return }
        helper.prepare(profiles)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .data]
        panel.resolvesAliases = false
        if panel.runModal() == .OK, let url = panel.url { wireGuard.supply(url, connections) }
    }

    private func openApplications(withSites: Bool) {
        guard split.authorized else { confirmApplicationAuthorization = true; return }
        startsSites = withSites
        reviewingApplications = true
    }

    /// Websites and addresses need only the route service, not the extension.
    private func startSites() {
        guard split.serviceStatus == .enabled else { confirmApplicationAuthorization = true; return }
        sites.start(profiles.editor.workspace) { try await SiteSelection(profiles.confirmedWorkspace()) }
    }

    private func preview() {
        selection = .diagnostics
        model.rules = profiles.enabledRules
        model.detect(previewRules: !profiles.enabledRules.isEmpty)
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 18) {
            SplitHeading(symbol: "checkmark.shield", title: "系统辅助服务需要你的允许")
            Text("辅助服务负责让选中的地址绕过 VPN，并在停止分流时撤销更改。允许后仍需你确认本次操作。")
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
                SplitHeading(symbol: "waveform.path.ecg", title: "诊断摘要")
                ConsumerDiagnostics(helper: helper, tunnel: tunnel, managed: connections.managed, wireGuard: wireGuard.locked ? wireGuard.status : nil,
                                    applicationStatus: parts.locked ? parts.status : nil, applicationRecovery: parts.recovery)
                DisclosureGroup("详细网络信息与监测") {
                    VStack(alignment: .leading, spacing: 14) {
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
                    }
                }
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
                Text("请检查原 VPN。关闭分流只会撤销本应用添加的直连规则，不会阻止网络访问。")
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
#endif
