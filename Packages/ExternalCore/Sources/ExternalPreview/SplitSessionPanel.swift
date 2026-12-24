// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import PolicyCore

/// Both parts of a split session as the window, the menu and quitting see them:
/// selected applications, and websites with addresses.
@MainActor
struct SplitParts {
    let apps: ApplicationSplit
    let sites: SiteSplit

    var locked: Bool { apps.locked || sites.locked }
    var canStop: Bool { apps.canStop || sites.canStop }
    var running: Bool { apps.phase == .running || sites.phase == .running }
    var stopping: Bool { apps.phase == .stopping || sites.phase == .stopping }
    var recovery: Bool { apps.phase == .recovery || sites.phase == .recovery }
    var status: String {
        if recovery { return "上次关闭待核对" }
        if stopping && !running { return "正在关闭并核对" }
        if apps.phase == .starting || sites.phase == .starting { return "正在开启分流" }
        switch (apps.phase == .running, sites.phase == .running) {
        case (true, true): return "应用、网站与 IP 分流已开启"
        case (true, false): return "应用分流已开启"
        case (false, true): return "网站与 IP 分流已开启"
        case (false, false): return apps.phase == .authorizing ? apps.status : "分流未开启"
        }
    }
    func stop() {
        if apps.canStop { apps.stop() }
        if sites.canStop { sites.stop() }
    }
    func recover() {
        if sites.phase == .recovery { sites.recover() }
        if apps.phase == .recovery || !sites.locked { apps.recover() }
    }
}

/// Shown while either part is on. Each part can be closed, and opened again, alone.
struct SplitSessionPanel: View {
    @ObservedObject var split: ApplicationSplit
    @ObservedObject var sites: SiteSplit
    /// What the saved profile could still open. The rules are locked meanwhile.
    let hasApplications: Bool
    let hasSites: Bool
    let startApplications: () -> Void
    let startSites: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if sites.selection != nil {
                SiteSplitPanel(sites: sites, alone: split.selection == nil)
            } else if hasSites || sites.feedback != nil {
                closedPart("网站与 IP 分流未开启", "globe", sites.feedback, sites.failed, canStart: hasSites && sites.phase == .idle,
                           action: startSites)
            }
            if split.selection != nil {
                ApplicationSplitPanel(split: split, alone: sites.selection == nil)
            } else if hasApplications || split.feedback != nil {
                closedPart("应用分流未开启", "square.grid.2x2", split.feedback, split.failed,
                           canStart: hasApplications && split.phase == .idle, action: startApplications)
            }
        }
    }

    private func closedPart(_ title: String, _ symbol: String, _ feedback: String?, _ failed: Bool, canStart: Bool,
                            action: @escaping () -> Void) -> some View {
        SplitPanel {
            HStack(spacing: 12) {
                SplitIcon(symbol: symbol, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    if let feedback {
                        Text(feedback).font(.callout).foregroundStyle(failed ? SplitStyle.amber : SplitStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button("开启", action: action).disabled(!canStart)
            }.padding(14)
        }
    }
}

struct SiteSplitPanel: View {
    @ObservedObject var sites: SiteSplit
    /// The main button closes a session with one part.
    let alone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SplitHeading(symbol: "globe", title: sites.status)
                Spacer()
                if !alone { Button("关闭网站与 IP") { sites.stop() }.disabled(!sites.canStop) }
            }
            Text("下面的网站和 IP 对所有应用都不走 VPN。已打开的网页请重新加载。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(sites.selection?.rules ?? []) { rule in
                        if rule.id != sites.selection?.rules.first?.id { Divider().padding(.leading, 14) }
                        row(rule)
                    }
                }
            }.frame(minHeight: 60)
            if sites.phase == .running {
                if sites.choice.omitted > 0 {
                    SplitNotice(text: "地址太多，有 \(sites.choice.omitted) 个没有加入，访问到它们时仍走 VPN。", warning: true)
                }
                Text("同一 IP 上的其他网站也会直连。浏览器若使用自己的加密 DNS，可能连到清单以外的地址，仍走 VPN。")
                    .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(sites.status)
            }
        }
    }

    private func row(_ rule: ExternalSavedRule) -> some View {
        let name = ExternalSites.name(rule), block = ExternalSites.block(rule)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name ?? block?.shortText ?? rule.target).font(.headline).lineLimit(1).truncationMode(.middle)
                if let name, let addresses = sites.choice.addresses[name] {
                    Text(addresses.map(\.description).joined(separator: "、"))
                        .font(.caption).foregroundStyle(SplitStyle.muted).lineLimit(1).truncationMode(.tail)
                        .help(addresses.map(\.description).joined(separator: "\n"))
                }
            }
            Spacer()
            if sites.phase == .running { Text("不走 VPN").foregroundStyle(SplitStyle.tint) }
        }.padding(.horizontal, 14).frame(minHeight: 46)
    }
}
#endif
