// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ExternalCore

enum SplitSettingsTab: String, CaseIterable {
    case general = "通用", permissions = "权限", advanced = "高级"
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .permissions: "checkmark.shield"
        case .advanced: "slider.horizontal.3"
        }
    }
}

struct SplitSettings: View {
    @ObservedObject var product: SplitProduct
    @ObservedObject var preferences: SplitPreferences
    var components = OpenSourceComponent.bundled
    @AppStorage("splitShowOrderedHits") private var showCounts = true
    @AppStorage("splitSettingsTab") private var tab = SplitSettingsTab.general.rawValue
    @State private var licenses = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Picker("设置", selection: $tab) {
                ForEach(SplitSettingsTab.allCases, id: \.self) { Label($0.rawValue, systemImage: $0.symbol).tag($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch SplitSettingsTab(rawValue: tab) ?? .general {
                    case .general: general
                    case .permissions: SplitPermissions(product: product, split: product.split)
                    case .advanced: SplitAdvanced(product: product)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(24).frame(width: 580, height: 520).background(SplitStyle.background).tint(SplitStyle.tint)
    }

    @ViewBuilder private var general: some View {
        SplitSettingsGroup(name: "窗口") {
            SplitSettingsRow(title: "外观", detail: "") {
                Picker("外观", selection: $preferences.appearance) {
                    ForEach(SplitAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
            Divider()
            SplitSettingsRow(title: "在菜单栏显示", detail: "关闭窗口后，仍可在菜单栏切换。") {
                Toggle(isOn: $preferences.menuBar) { EmptyView() }.toggleStyle(SplitSwitchStyle()).accessibilityLabel("在菜单栏显示")
            }
            Divider()
            SplitSettingsRow(title: "显示本次匹配次数", detail: "有序代理可提供每条规则命中的新连接数，不保存访问记录。") {
                Toggle(isOn: $showCounts) { EmptyView() }.toggleStyle(SplitSwitchStyle()).accessibilityLabel("显示本次匹配次数")
            }
        }
        SplitSettingsGroup(name: "提醒") {
            SplitSettingsRow(title: "开着时退出前提醒我", detail: "退出会同时关闭分流或断开 VPN。") {
                Toggle(isOn: $preferences.remind) { EmptyView() }.toggleStyle(SplitSwitchStyle()).accessibilityLabel("开着时退出前提醒我")
            }
            Divider()
            SplitSettingsRow(title: "意外停止时通知我", detail: product.alerts.detail) {
                if product.alerts.wanted, product.alerts.denied { Button("打开系统设置") { product.alerts.openSettings() } }
                Toggle(isOn: Binding(get: { product.alerts.wanted }, set: { product.alerts.set($0) })) { EmptyView() }
                    .toggleStyle(SplitSwitchStyle()).accessibilityLabel("意外停止时通知我")
            }
        }.task { await product.alerts.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await product.alerts.refresh() }
            }
        SplitSettingsGroup(name: "启动") {
            SplitSettingsRow(title: "登录时自动打开并恢复", detail: product.login.detail) {
                if product.login.status == .requiresApproval { Button("打开系统设置") { product.login.set(true) } } else {
                    Toggle(isOn: Binding(get: { product.login.isOn }, set: { product.login.set($0) })) { EmptyView() }
                        .toggleStyle(SplitSwitchStyle()).accessibilityLabel("登录时自动打开并恢复")
                        .disabled(!product.login.changeable || product.removal.locked)
                }
            }
        }.onAppear { product.login.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in product.login.refresh() }
        SplitSettingsGroup(name: "关于") {
            SplitSettingsRow(title: "VPN Splitter", detail: "清单和连接信息只保存在这台 Mac，不会自动上传。") {
                if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("构建号 \(build)").foregroundStyle(SplitStyle.muted)
                }
            }
            if !components.isEmpty {
                Divider()
                SplitSettingsRow(title: "开源许可", detail: "应用里使用的开源代码和它们的许可。") {
                    Button("查看…") { licenses = true }.sheet(isPresented: $licenses) { OpenSourceSheet(components: components) }
                }
            }
        }
    }
}

struct SplitSettingsGroup<Rows: View>: View {
    let name: String
    @ViewBuilder var rows: () -> Rows
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).foregroundStyle(SplitStyle.muted)
            SplitPanel(content: rows)
        }
    }
}

struct SplitSettingsRow<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                if !detail.isEmpty { Text(detail).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            trailing()
        }.padding(14)
    }
}

private struct SplitPermissions: View {
    @ObservedObject var product: SplitProduct
    @ObservedObject var split: ApplicationSplit
    private var idle: Bool {
        product.current == nil && split.phase == .idle && !split.checkingExtension && !split.changingService
    }

    var body: some View {
        SplitSettingsGroup(name: "系统权限") {
            SplitSettingsRow(title: "网络扩展", detail: (product.sources.count > 1) ? "识别你选择的应用，也用来连接你添加的 VPN。" : "识别你选择的应用。") {
                Text(split.checkingExtension ? "正在读取…" : split.extensionStatus == .enabled ? "已允许" : split.extensionStatus.label)
                    .foregroundStyle(split.extensionStatus == .enabled ? SplitStyle.mint : SplitStyle.muted)
            }
            Divider()
            SplitSettingsRow(title: "后台服务", detail: "只在开启期间添加临时设置，关闭后撤销。\(split.serviceStatus == .enabled ? "" : split.serviceLabel + "。")") {
                if split.serviceStatus == .enabled {
                    Text("已允许").foregroundStyle(SplitStyle.mint)
                    Button("检查") { split.checkService() }.disabled(!idle)
                } else { Button("启用") { split.manageService(remove: false) }.disabled(!idle) }
            }
            Divider()
            SplitSettingsRow(title: "在系统设置里更改", detail: "「\(ApplicationSplit.extensionSettingsPath)」。第一次开启时会自动申请，不用在这里提前操作。") {
                Button("打开系统设置") { split.openExtensionSettings() }
            }
        }
        if let feedback = split.feedback, product.current == nil { SplitNotice(text: feedback, warning: split.failed) }
        Color.clear.frame(height: 0).task { await split.refreshExtensionStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await split.refreshExtensionStatus() }
            }
    }
}

/// Everything a user only needs when something is wrong, or wants to decide in detail.
private struct SplitAdvanced: View {
    @ObservedObject var product: SplitProduct
    @StateObject private var network = NetworkCheck()
    @State private var components = false
    @State private var feedback: String?
    @Environment(\.openWindow) private var openWindow
    private var split: ApplicationSplit { product.split }
    /// The list whose applications connect directly next to another VPN.
    private var list: SavedSplitList? {
        guard let saved = product.lists.lists?.projected(SplitSource.app.rawValue).saved(.except) else { return nil }
        var list = saved.list
        list.rules.removeAll { $0.kind == .ipCIDR6 }
        return .init(way: saved.way, revision: saved.revision, list: list)
    }
    private var hasApplications: Bool { list.flatMap { try? ApplicationSelection($0) }?.rules.isEmpty == false }

    var body: some View {
        SplitSettingsGroup(name: "VPN 应用") {
            SplitSettingsRow(title: "试用 IPv6 分流", detail: "仅用于「VPN 应用」的默认 VPN。应用、网站、IP 和地区均可试用。先关闭分流再切换，退出后重置。未真机验证。") {
                Toggle(isOn: $product.tryIPv6) { EmptyView() }.toggleStyle(SplitSwitchStyle())
                    .disabled(!product.canChooseIPv6).accessibilityLabel("试用 IPv6 分流")
            }
        }
        SplitSettingsGroup(name: "应用") {
            SplitSettingsRow(title: "组件", detail: hasApplications ? "用 VPN 应用时，平时自动选择。可以逐个指定应用的哪些组件不走 VPN。" : "先在清单里打开至少一个不走 VPN 的应用。") {
                Button("选择组件…") { components = true }
                    .disabled(!hasApplications || product.lists.busy || product.power.state == .recovery)
            }
        }
        SplitSettingsGroup(name: "恢复") {
            SplitSettingsRow(title: "检查残留", detail: "核对并清理上次留下的临时设置。不会断开原来的 VPN。") {
                Button("检查") { product.power.audit() }.disabled(product.current != nil)
            }
            if let text = product.sites.phase == .recovery ? product.sites.feedback : split.feedback, !product.power.isOn {
                Divider()
                Text(text).foregroundStyle(SplitStyle.muted).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        }
        SplitSettingsGroup(name: "诊断") {
            ForEach(summary, id: \.0) { SplitFact(title: $0.0, value: $0.1) }
            Divider()
            SplitSettingsRow(title: "导出摘要", detail: feedback ?? "只有上面几行，不含访问地址和密钥。") { Button("导出…") { export() } }
            Divider()
            SplitSettingsRow(title: "检查网络", detail: network.message) {
                Button("检查") { network.start() }.disabled(network.busy)
            }
            if let snapshot = network.observation {
                SplitFact(title: "直接连接经过", value: snapshot.physicalPaths.map { "\($0.interface) → \($0.gateway.description)" }.joined(separator: "\n"))
                SplitFact(title: "VPN 接口", value: snapshot.interfaces.filter { $0.isUp && $0.isTunnelCandidate }.map(\.name).joined(separator: "、"))
            }
        }
        SplitSettingsGroup(name: "卸载") {
            SplitSettingsRow(title: "卸载 VPN Splitter", detail: "拖到废纸篓之前使用。移除它在系统里的网络扩展、后台服务和 VPN 配置，可以选择是否保留清单。") {
                Button("卸载…") {
                    product.request = .removal
                    openWindow(id: "splitter")
                    NSApp.activate()
                }
            }
        }
        .sheet(isPresented: $components) {
            if let list { ApplicationReviewPanel(list: list) { product.power.componentsSaved() } }
        }
    }

    /// Counts and states only. Never addresses, names or raw failure text.
    private var summary: [(String, String)] {
        var rows = [("使用的 VPN", product.source.name), ("状态", product.summary.title)]
        if split.phase == .running, let report = split.report {
            let failures = report.relayFailed + report.relayUDPFailed
            let refused = report.relayRefusedLimit + report.relayUDPRefusedLimit + report.relayRefusedPaused + report.relayRefusedInterface
            rows += [("应用规则", "匹配 \(report.applicationMatches ?? 0) 次 · 仅观察 \(split.observedSystemFlows) 次"),
                     ("开始转发", "TCP \(report.relayStarted) · UDP \(report.relayUDPStarted)"),
                     ("结果", "收到回应 \(split.respondingFlows.reduce(0, +)) · 失败 \(failures) · 拒绝 \(refused)"),
                     ("临时地址", "\(split.scopeCount) 个")]
            if let selection = split.selection, !selection.order.isEmpty {
                rows.removeAll { $0.0 == "应用规则" }
                rows.append(("按顺序转发", "\(split.sourceHits.last ?? 0) 次匹配"))
            } else if product.ipv6Active { rows.append(("IPv6 匹配应用规则", "\(split.ipv6ApplicationHits.reduce(0, +)) 次")) }
            if split.unverifiedSources > 0 { rows.append(("无法确认应用身份", "\(split.unverifiedSources) 次")) }
        }
        if product.sites.phase == .running { rows.append(("网站地址", "\(product.sites.choice.addresses.values.reduce(0) { $0 + $1.count }) 个")) }
        return rows
    }
    private func export() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.plainText]
        save.nameFieldStringValue = "VPN-Splitter-Diagnostics.txt"
        let text = summary.map { $0 + "　" + $1 }.joined(separator: "\n")
        guard save.runModal() == .OK, let url = save.url, url.isFileURL else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            feedback = "已导出。"
        } catch { feedback = "没有导出，请选择其他位置。" }
    }
}
#endif
