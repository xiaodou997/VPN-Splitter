// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import SwiftUI
import ExternalCore

extension EnvironmentValues {
    @Entry var splitCompact = false
}

enum SplitAppearance: String, CaseIterable {
    case light = "浅色", dark = "深色", system = "跟随系统"
    var scheme: ColorScheme? {
        switch self { case .light: .light; case .dark: .dark; case .system: nil }
    }
}

@MainActor
final class ConsumerPreferences: ObservableObject {
    private let store: UserDefaults
    @Published var appearance: SplitAppearance { didSet { store.set(appearance.rawValue, forKey: "splitAppearance") } }
    @Published private var menuBarVisible: Bool
    var menuBar: Bool {
        get { menuBarVisible }
        set {
            // MenuBarExtra can echo isInserted while updating the scene. A didSet
            // guard is too late because @Published already invalidated the scene.
            guard newValue != menuBarVisible else { return }
            menuBarVisible = newValue
            store.set(newValue, forKey: "splitMenuBar")
        }
    }
    @Published var welcomed: Bool { didSet { store.set(welcomed, forKey: "splitWelcomed") } }
    @Published var remind: Bool { didSet { store.set(remind, forKey: "splitQuitReminder") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        appearance = store.string(forKey: "splitAppearance").flatMap(SplitAppearance.init(rawValue:)) ?? .system
        menuBarVisible = store.object(forKey: "splitMenuBar") as? Bool ?? true
        welcomed = store.bool(forKey: "splitWelcomed")
        remind = store.object(forKey: "splitQuitReminder") as? Bool ?? true
    }

    func confirmQuit(connection: Bool, endsConnection: Bool = false, endsSplit: Bool = false) -> Bool {
        guard remind else { return true }
        let alert = NSAlert()
        alert.messageText = endsConnection ? "退出并断开 VPN？" : endsSplit ? "退出并关闭分流？" : connection ? "先停止 VPN 连接？" : "退出 VPN Splitter？"
        alert.informativeText = endsConnection ? "VPN 会一起断开，网络恢复为直接连接。" : endsSplit ? "清单里的应用和网站会重新走原来的 VPN。" : connection ? "我们将请求断开连接。请检查网络恢复结果后再退出。" : "原 VPN 仍由原应用管理。"
        alert.addButton(withTitle: endsConnection ? "退出" : connection ? "停止连接" : "退出")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct ConsumerWelcome: View {
    let useExisting: () -> Void
    let importFile: () -> Void
    @State private var help = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ZStack(alignment: .top) {
                    SplitLandscape(tall: true).clipped()
                    VStack(spacing: 26) {
                        SplitMascot(size: 93).padding(10).background(.white, in: .circle)
                            .background(Circle().fill(.white.opacity(0.3)).padding(-8))
                            .background(Circle().fill(.white.opacity(0.14)).padding(-24))
                            .shadow(color: .indigo.opacity(0.13), radius: 16, y: 9)
                        Text("VPN Splitter").font(.system(size: 29, weight: .bold, design: .rounded))
                            .foregroundStyle(scheme == .dark ? Color.white : Color(splitHex: 0x241B4C))
                    }.padding(.top, geo.size.height * 0.12)
                }.frame(width: geo.size.width * 0.4)
                VStack(alignment: .leading, spacing: 16) {
                    Text("你平时怎么连接 VPN？").font(.system(size: 30, weight: .bold))
                    Text("选一种方式开始。稍后可以随时切换。")
                        .font(.system(size: 15)).foregroundStyle(SplitStyle.muted).padding(.bottom, 16)
                    choice("我在用其他 VPN 应用", ApplicationSplit.available ? "用原来的 VPN 连接，在这里选择不走 VPN 的应用、网站和 IP。" : "继续用原来的应用连接，在这里选择哪些网站直接访问。",
                           "link", primary: true, action: useExisting)
                    choice("我有 VPN 配置文件", "公司或服务商给你的 OpenVPN（.ovpn）或 WireGuard（.conf）文件。添加后在这里直接连接。",
                           "doc.text", primary: false, action: importFile)
                    Button("不确定怎么选？", systemImage: "questionmark.circle") { help = true }
                        .buttonStyle(.borderless).padding(.top, 12)
                }.padding(.horizontal, geo.size.width * 0.06).frame(maxWidth: .infinity)
            }
        }
        .background(SplitStyle.paper).tint(SplitStyle.tint)
        .alert("从哪里开始？", isPresented: $help) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("如果已有 VPN 应用，请使用第一项。公司或服务商给了你 .ovpn 或 .conf 文件时，请使用第二项。VPN Splitter 不提供服务器或账号。")
        }
    }

    private func choice(_ title: String, _ detail: String, _ symbol: String,
                        primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SplitPanel {
                HStack(spacing: 16) {
                    if primary {
                        Image(systemName: symbol).font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 52, height: 52).background(SplitStyle.gradient, in: .rect(cornerRadius: 16))
                    } else { SplitIcon(symbol: symbol, size: 52) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 16, weight: .semibold))
                        Text(detail).foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                }.padding(18).frame(minHeight: 96)
            }.contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

struct SplitScope: View {
    let mode: SplitRuleMode
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SplitHeading(symbol: "globe", title: "哪些连接会受影响？")
            if mode.managed {
                Text(mode.scopeDetail)
            } else if ApplicationSplit.available {
                Text("应用：只处理选中应用新建的 IPv4 连接，已经建立的不变。它启动的其他工具，以及无法确认身份的程序，继续走原来的 VPN。查询域名（DNS）不受影响，应用自己连接系统所用的 DNS 服务器时也一样。")
                Text("开启应用前，会试着连接 223.5.5.5，确认能直接上网。对方能看到你的公网 IP。需要时会添加临时设置，主动使用同一网卡的其他程序也可能用到，关闭后撤销。")
                Text("网站和 IP：对所有应用生效，每分钟更新一次地址。同一 IP 上的其他网站也会直接连接。只处理你填写的域名，子域名要单独添加。")
            } else {
                Text("网站按解析到的 IPv4 地址直接连接。共用这些 IP 的网站也可能直连。域名后缀只处理填写的域名本身，不自动包含子域名。")
            }
            Text((mode.managed ? "IPv6 也按清单处理。VPN 不支持 IPv6 时，该走 VPN 的 IPv6 连接会立刻断开，程序会改用 IPv4。" :
                "原有的域名解析（DNS）设置不变。只处理 IPv4 连接，IPv6 不受影响。") + "VPN 意外断开时，VPN Splitter 不会拦住流量，它们可能直接连接。")
            SplitNotice(text: mode.managed && !mode.listsApplications ? "想确认是否生效，可以把一个显示公网 IP 的网站加到清单里，再打开另一个不在清单里的，对比两边的地址。" :
                "想确认是否生效，可以分别在走 VPN 和不走 VPN 的应用里打开显示公网 IP 的网站，对比两边的地址。")
            HStack { Spacer(); Button("知道了") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.lineSpacing(4).padding(26).frame(width: 450)
    }
}

@MainActor
func confirmSplitStop(managed: Bool) -> Bool {
    let alert = NSAlert()
    alert.messageText = managed ? "停止 WireGuard？" : "关闭分流？"
    alert.informativeText = managed ? "将请求停止本次连接或检查。断开后请核对网络设置。" :
        "关闭后，直连规则会停止生效。原 VPN 仍由原应用管理。已保存的规则会保留。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: managed ? "停止" : "关闭分流")
    return alert.runModal() == .alertSecondButtonReturn
}

struct ConsumerMenu: View {
    @ObservedObject var connections: ConnectionSelection
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var tunnel: UnifiedTunnel
    @ObservedObject var split: ApplicationSplit
    @ObservedObject var sites: SiteSplit
    @ObservedObject var wireGuard: ManagedConnection
    private var parts: SplitParts { .init(apps: split, sites: sites) }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Binding var section: ExternalSidebarSection

    var body: some View {
        Text(parts.locked ? parts.status : wireGuard.enabled && connections.managed ? wireGuard.status : helper.active ? "分流已开启" : helper.needsRecovery ? "网络需要检查" :
             tunnel.locked || connections.managed ? tunnel.status : helper.prepared ? "等待确认" : "分流未开启")
        Text(connections.managed ? "WireGuard · " + (connections.selected?.mode.choice ?? "") : ApplicationSplit.available ? "已有 VPN · 选中的不走 VPN" : "已有 VPN · 仅指定 IPv4")
        Divider()
        Button("打开 VPN Splitter") { show(.rules) }
        if parts.canStop || tunnel.submitted || helper.active {
            Button(tunnel.submitted ? "断开 VPN" : "关闭分流") {
                let managed = tunnel.submitted
                guard confirmSplitStop(managed: managed) else { return }
                if parts.canStop { parts.stop() } else if managed { tunnel.stop() } else if helper.active { helper.stop() }
                show(.rules)
            }
        } else if wireGuard.locked {
            Button(wireGuard.title) { wireGuard.stop() }.disabled(wireGuard.phase == .stopping)
        } else if split.phase == .authorizing {
            Button("取消等待授权") { split.stop() }
        } else if parts.recovery || helper.needsRecovery || tunnel.recovery {
            Button("检查网络…") { show(.recovery) }
        } else {
            Button(connections.managed ? (tunnel.trial || wireGuard.enabled ? "连接 VPN…" : "检查分流范围…") : (ApplicationSplit.available ? "开启分流…" : ExternalDetection.hasEmbeddedHelper ? "开启分流…" : "预览规则…")) { show(.start) }
                .disabled(parts.locked || tunnel.locked || wireGuard.locked || helper.locksRules || connections.busy)
        }
        Button("设置…") { NSApp.activate(); openSettings() }
        Divider()
        Button("退出 VPN Splitter") { NSApp.terminate(nil) }
    }
    private func show(_ next: ExternalSidebarSection) {
        section = next
        openWindow(id: "splitter")
        NSApp.activate()
    }
}
#endif
