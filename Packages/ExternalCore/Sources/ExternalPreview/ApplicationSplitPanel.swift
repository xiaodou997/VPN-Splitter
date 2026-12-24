// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

struct ApplicationSplitPanel: View {
    @ObservedObject var split: ApplicationSplit
    /// The main button closes a session with one part.
    let alone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SplitHeading(symbol: "square.grid.2x2", title: split.phase == .running ? "应用分流已开启" : split.status)
                Spacer()
                if !alone { Button("关闭应用分流") { split.stop() }.disabled(!split.canStop) }
            }
            Text("仅处理新建 IPv4 连接。原网络组由系统选路，回包次数按连接去重。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(split.selection?.rules ?? []) { rule in
                        let rows = split.components[rule.id] ?? []
                        let direct = split.assignments[rule.id] == .direct
                        DisclosureGroup {
                            ForEach(rows) { row in
                                HStack {
                                    Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                                    Spacer()
                                    if split.phase == .running {
                                        Text("命中 \(split.hits(row))").monospacedDigit()
                                        if direct { Text("有回包 \(split.responses(row))").monospacedDigit() }
                                    }
                                }.foregroundStyle(.secondary).padding(.vertical, 3)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ExternalAppIcon(identifier: rule.applicationIdentifier)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.target).font(.headline)
                                    Text((direct ? "尝试直连" : "原网络") + " · \(rows.count) 个组件")
                                        .font(.caption).foregroundStyle(direct ? SplitStyle.tint : SplitStyle.muted)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if split.phase == .running {
                                    let total = rows.reduce(0) { $0 + split.hits($1) }
                                    Text("命中 \(total) 次").monospacedDigit()
                                }
                            }.frame(minHeight: 48)
                        }.padding(.horizontal, 14).padding(.vertical, 5)
                    }
                }
            }.frame(minHeight: 60)
            if let feedback = split.feedback { SplitNotice(text: feedback, warning: true) }
            if split.phase == .running, let report = split.report {
                let failures = report.relayFailed + report.relayUDPFailed
                let refused = report.relayRefusedLimit + report.relayUDPRefusedLimit +
                    report.relayRefusedPaused + report.relayRefusedInterface
                SplitPanel {
                    if split.scopeCount > 0 {
                        SplitFact(title: "临时直连地址", value: "\(split.scopeCount) 个")
                    }
                    SplitFact(title: "组件命中", value: "直连 \(report.applicationMatches ?? 0) · 原网络 \(split.observedSystemFlows)")
                    SplitFact(title: "开始转发", value: "TCP \(report.relayStarted) · UDP \(report.relayUDPStarted)")
                    SplitFact(title: "直连结果", value: "有回包 \(split.respondingFlows.reduce(0, +)) · 失败或拒绝 \(failures + refused)")
                    if split.unverifiedSources > 0 {
                        SplitFact(title: "应用身份未匹配，沿用原网络", value: "\(split.unverifiedSources) 次")
                    }
                }
                if (report.applicationMatches ?? 0) == 0 {
                    SplitNotice(text: "规则已载入，尚无连接命中直连规则。请重新打开所选应用并访问网页。")
                } else if failures + refused > 0 {
                    SplitNotice(text: "部分连接失败。连续 5 条失败且最近 30 秒没有新回包时，会先检查直连，不通才自动停止。", warning: true)
                } else if !split.respondingFlows.contains(where: { $0 > 0 }) {
                    SplitNotice(text: "已命中直连组，尚未向应用写回响应。单向请求可能没有回包。")
                } else {
                    SplitNotice(text: "已向应用写回响应，实际公网出口仍需对照验证。")
                }
                Text("关闭后，新连接恢复原网络。需要 VPN 才能访问的网站可能无法直连。")
                    .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(split.status)
            }
        }
    }
}
#endif
