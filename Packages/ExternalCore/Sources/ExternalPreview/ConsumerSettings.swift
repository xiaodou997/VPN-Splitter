// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppKit
import ExternalCore
import UniformTypeIdentifiers

enum ConsumerTab: String, CaseIterable {
    case general = "通用", connections = "VPN 连接", rules = "分流规则", network = "网络与安全", about = "关于"
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .connections: "link"
        case .rules: "list.bullet"
        case .network: "checkmark.shield"
        case .about: "info.circle"
        }
    }
}

struct ExternalSettingsView: View {
    @ObservedObject var preferences: ConsumerPreferences
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var tunnel: UnifiedTunnel
    @ObservedObject var model: ExternalModel
    @ObservedObject var profiles: ExternalProfilesModel
    @ObservedObject var connections: ConnectionSelection
    @ObservedObject var split: ApplicationSplit
    @ObservedObject var sites: SiteSplit
    @ObservedObject var wireGuard: WireGuardConnection
    @Binding var section: ExternalSidebarSection
    @State var tab = ConsumerTab.general
    @AppStorage("automaticVPNDetection") private var automatic = ExternalDetection.defaultOn
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var scope = false
    private var current: ExternalProfilesModel { connections.selected?.rules ?? profiles }
    private var editingLocked: Bool {
        split.locked || sites.locked || helper.locksRules || tunnel.locked || wireGuard.locked || connections.locked || profiles.busy || profiles.hasUnsavedChanges
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("设置").font(.system(size: 22, weight: .bold)).padding(.leading, 12).padding(.bottom, 17)
                ForEach(ConsumerTab.allCases, id: \.self) { key in
                    Button {
                        tab = key
                    } label: {
                        Label(key.rawValue, systemImage: key.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(tab == key ? SplitStyle.tint : SplitStyle.ink)
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .background(tab == key ? SplitStyle.paper : .clear, in: .rect(cornerRadius: 10))
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == key ? .isSelected : [])
                }
                Spacer()
                Button("返回主窗口", systemImage: "chevron.left") { show(.rules) }
                    .buttonStyle(.plain).foregroundStyle(SplitStyle.muted).padding(.leading, 10)
            }.padding(16).padding(.top, 22).frame(width: 208).background(SplitStyle.wash)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(tab.rawValue).font(.system(size: 25, weight: .bold))
                    switch tab {
                    case .general:
                        general
                    case .connections:
                        ExternalConnections(model: model, connections: connections,
                                            locked: editingLocked, trial: tunnel.trial) { show(.rules) }
                            .frame(minHeight: 420)
                    case .rules:
                        group("当前方案") {
                            row("square.3.layers.3d", current.editor.draft?.name ?? "日常使用",
                                connections.selected?.bypass == true ? "选中的 IP 直接连接，其他流量走 VPN。" : connections.managed ? "选中的 IP 走 VPN，其他地址直接连接。" : ApplicationSplit.available ? "选中的应用、网站和 IP 不走 VPN，其他流量跟随原 VPN。" : "选中的网站和 IP 直接连接，其他流量跟随原 VPN。") {
                                Button("管理") { show(.rules) }
                            }
                        }
                        group("规则文件") {
                            row("square.and.arrow.down", "导入和导出", "在规则页右上角的“…”中选择导入或导出。导入会创建独立方案。") {
                                Button("前往规则") { show(.rules) }
                            }
                        }
                        SplitNotice(text: ApplicationSplit.available && !connections.managed ? "应用、网站和 IP 可以一起开启，也可以只开一种。域名关键字暂时不能执行。" : "应用目前只能保存，暂时不能按应用分流。")
                    case .network:
                        security
                    case .about:
                        VStack(spacing: 12) {
                            SplitMascot(size: 106)
                            Text("VPN Splitter").font(.system(size: 25, weight: .bold, design: .rounded))
                            if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                                Text("构建号 \(build)").foregroundStyle(SplitStyle.muted)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 14)
                        group("支持") {
                            row("questionmark.circle", "使用帮助", "了解分流、连接与恢复。") { Button("查看") { show(.help) } }
                            Divider()
                            row("lock", "隐私说明", "规则和连接信息保存在本机。诊断摘要不包含密钥和访问地址，不会自动上传。") { EmptyView() }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(34)
            }.frame(maxWidth: .infinity).background(SplitStyle.background)
        }
        .frame(width: 860, height: 570).tint(SplitStyle.tint)
        .sheet(isPresented: $scope) { SplitScope(managed: connections.managed) }
    }

    @ViewBuilder private var general: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观").foregroundStyle(SplitStyle.muted)
            HStack(spacing: 18) {
                ForEach(SplitAppearance.allCases, id: \.self) { item in
                    Button { preferences.appearance = item } label: {
                        VStack(spacing: 8) {
                            HStack(spacing: 0) {
                                sample(dark: item == .dark)
                                sample(dark: item != .light)
                            }.frame(width: 118, height: 74).clipShape(.rect(cornerRadius: 10))
                                .overlay {
                                    HStack(spacing: 0) {
                                        (item == .dark ? Color(splitHex: 0x252331) : SplitStyle.wash).frame(width: 25)
                                        item == .light ? Color.white : Color(splitHex: 0x383644)
                                    }.frame(width: 86, height: 47).clipShape(.rect(cornerRadius: 6))
                                        .overlay(alignment: .topLeading) {
                                            HStack(spacing: 2) {
                                                ForEach([Color.red, .orange, .green], id: \.self) { c in
                                                    Circle().fill(c).frame(width: 3, height: 3)
                                                }
                                            }.padding(5)
                                        }.shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                                }
                                .overlay {
                                    if item == preferences.appearance {
                                        RoundedRectangle(cornerRadius: 12).inset(by: -3).stroke(SplitStyle.tint, lineWidth: 2)
                                    }
                                }
                            Text(item.rawValue)
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(item == preferences.appearance ? .isSelected : [])
                }
            }
        }
        group("窗口") {
            row("menubar.rectangle", "在菜单栏显示", "关闭窗口后，仍可从菜单栏查看状态。") {
                toggle("在菜单栏显示", $preferences.menuBar)
            }
            Divider()
            row("info.circle", "退出时提醒我", "有未保存的更改或网络需要检查时，仍会提醒。") {
                toggle("退出时提醒我", $preferences.remind)
            }
        }
        group("连接检测") {
            row("arrow.clockwise", "自动检查已有 VPN", "在打开窗口或网络变化时检查，不会自动开启分流。") {
                toggle("自动检查已有 VPN", $automatic)
            }
        }
    }

    @ViewBuilder private var security: some View {
        group("系统权限") {
            if ApplicationSplit.available {
                applicationExtensionSettings
            } else {
                row("checkmark.shield", "系统辅助服务", "开启和撤销已有 VPN 的直连规则。") {
                    Text(ExternalDetection.hasEmbeddedHelper ? helper.registrationTitle : "当前版本不可用").foregroundStyle(SplitStyle.muted)
                }
                if ExternalDetection.hasEmbeddedHelper {
                    ExternalHelperSettingsPanel(helper: helper)
                        .disabled(tunnel.locked).padding([.horizontal, .bottom], 12)
                }
            }
            Divider()
            row("lock", "VPN 扩展", wireGuard.enabled ? "和应用分流使用同一个网络扩展，不用另外授权。" : tunnel.trial ? "连接 WireGuard 时按提示申请权限。" : "当前版本未开放 WireGuard 连接。") {
                Button("连接方式") { tab = .connections }
            }
        }
        group("网络") {
            row("globe", "域名解析（DNS）", "保留当前设置，不更换 DNS 服务器。") { Button("了解范围") { scope = true } }
            Divider()
            row("arrow.clockwise", "检查与恢复", "检查上次分流是否还留有更改。") { Button("检查") { show(.recovery) } }
        }
        group("隐私") {
            row("chart.bar", "诊断摘要", "只在本机查看，由你决定是否导出。") { Button("查看") { show(.diagnostics) } }
        }
    }

    private var applicationExtensionSettings: some View {
        let hasSelection = !connections.managed && (try? ApplicationSelection(profiles.editor.workspace)) != nil
        let canRequest = !editingLocked && split.phase == .idle &&
            !split.checkingExtension && hasSelection
        return VStack(alignment: .leading, spacing: 0) {
            row("point.3.connected.trianglepath.dotted", "后台路由服务", split.serviceLabel) {
                if split.serviceStatus == .enabled {
                    Button("检查连接") { split.checkService() }
                        .disabled(editingLocked || split.changingService || split.checkingExtension)
                    Button("移除服务") { split.manageService(remove: true) }
                        .disabled(editingLocked || split.changingService || split.checkingExtension)
                } else if split.serviceStatus == .requiresApproval {
                    Button("打开系统设置") { split.openExtensionSettings() }
                } else {
                    Button("启用服务") { split.manageService(remove: false) }
                        .disabled(editingLocked || split.changingService || split.checkingExtension)
                }
            }
            Divider()
            row("square.grid.2x2", "应用直连扩展",
                split.phase == .authorizing ? split.status : split.checkingExtension ? "正在读取授权状态…" : split.extensionStatus.label) {
                Button("刷新状态") { Task { await split.refreshExtensionStatus() } }
                    .disabled(split.phase != .idle || split.checkingExtension)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("在「\(ApplicationSplit.extensionSettingsPath)」中允许 VPN Splitter。若列表里没有 VPN Splitter，可重新申请授权。")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(SplitStyle.muted)
                HStack {
                    Button("打开系统设置") { split.openExtensionSettings() }
                    Button("重新申请授权") { show(.applicationAuthorization) }.disabled(!canRequest)
                }
                if !hasSelection {
                    Text("重新申请前，请回到已有 VPN 的规则页，启用并保存要直连的应用。")
                        .font(.caption).foregroundStyle(SplitStyle.muted)
                }
            }.padding([.horizontal, .bottom], 14)
        }
        .task { await split.refreshExtensionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await split.refreshExtensionStatus() }
        }
    }

    private func sample(dark: Bool) -> some View {
        LinearGradient(colors: dark ? [Color(splitHex: 0x332257), Color(splitHex: 0x7452A1)] :
                        [Color(splitHex: 0xAC9AFC), Color(splitHex: 0xFED3D0)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)

    }
    private func toggle(_ name: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { EmptyView() }.toggleStyle(SplitSwitchStyle()).accessibilityLabel(name)
    }
    private func group<Rows: View>(_ name: String, @ViewBuilder rows: @escaping () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).foregroundStyle(SplitStyle.muted)
            SplitPanel(content: rows)
        }
    }
    private func row<Trailing: View>(_ symbol: String, _ name: String, _ text: String,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            SplitIcon(symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text(text).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing()
        }.padding(15)
    }

    private func show(_ page: ExternalSidebarSection) {
        section = page
        dismiss()
        openWindow(id: "splitter")
    }
}

extension ExternalHelperModel {
    var registrationTitle: String {
        switch registration {
        case "enabled": "已允许"
        case "requiresApproval": "等待批准"
        case "notRegistered": "未申请"
        case "requiresSignedBuild": "当前版本不可用"
        default: "待检查"
        }
    }
}

struct ConsumerDiagnostics: View {
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var tunnel: UnifiedTunnel
    let managed: Bool
    var wireGuard: String? = nil
    var applicationStatus: String? = nil
    var applicationRecovery = false
    @State private var feedback: String?

    // Allow-list categorical fields only. Never export network snapshots or raw failure text.
    var summary: [(String, String)] {
        [("连接方式", managed ? "WireGuard" : "已有 VPN"),
         ("当前会话", applicationStatus ?? wireGuard ?? (helper.active ? "分流已开启" : helper.prepared ? "等待确认" :
            tunnel.submitted ? "系统处理中" : "未在运行或尚未确认")),
         ("待检查的更改", applicationRecovery || helper.needsRecovery || tunnel.recovery ? "需要核对" : "暂无提示"),
         ("分流范围", "仅指定 IPv4"), ("实际出口", "未核实")]
    }
    var body: some View {
        SplitPanel {
            ForEach(summary, id: \.0) { title, detail in
                SplitFact(title: title, value: detail)
            }
        }
        HStack {
            Text(feedback ?? "仅导出以上摘要，不包含访问地址或凭据。").foregroundStyle(SplitStyle.muted)
            Spacer()
            Button("导出摘要…") {
                let save = NSSavePanel()
                save.allowedContentTypes = [.plainText]
                save.nameFieldStringValue = "VPN-Splitter-Diagnostics.txt"
                let snapshot = summary.map { $0 + "　" + $1 }.joined(separator: "\n")
                if save.runModal() == .OK, let url = save.url, url.isFileURL {
                    do {
                        try snapshot.write(to: url, atomically: true, encoding: .utf8)
                        feedback = "摘要已导出。"
                    } catch { feedback = "未能导出，请选择其他保存位置。" }
                }
            }
        }
    }
}
#endif
