// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

struct ApplicationSplitPanel: View {
    @ObservedObject var split: ApplicationSplit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: split.phase == .running ? "应用直连验证中" : split.status)
            Text("仅处理已确认组件的新 IPv4 连接。其他连接沿用系统网络，保留原 DNS。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(split.selection?.rules ?? []) { rule in
                        let rows = split.components[rule.id] ?? []
                        DisclosureGroup {
                            ForEach(rows) { row in
                                HStack {
                                    Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                                    Spacer()
                                    Text(split.sourceHits.indices.contains(row.id) ? "\(split.sourceHits[row.id]) 次" : "待核对")
                                        .monospacedDigit()
                                }.foregroundStyle(.secondary).padding(.vertical, 3)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ExternalAppIcon(identifier: rule.applicationIdentifier)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.target).font(.headline)
                                    Text("已选 \(rows.count) 个组件").font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if split.phase == .running {
                                    let total = rows.reduce(0) { $0 + (split.sourceHits.indices.contains($1.id) ? split.sourceHits[$1.id] : 0) }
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
                    SplitFact(title: "应用规则命中", value: "\(report.applicationMatches ?? 0) 次")
                    SplitFact(title: "开始转发", value: "TCP \(report.relayStarted) · UDP \(report.relayUDPStarted)")
                    SplitFact(title: "失败或拒绝", value: "\(failures + refused) 次")
                    if split.unverifiedSources > 0 {
                        SplitFact(title: "应用身份未匹配，沿用原网络", value: "\(split.unverifiedSources) 次")
                    }
                }
                if (report.applicationMatches ?? 0) == 0 {
                    SplitNotice(text: "规则已载入，尚无连接命中直连规则。请完全退出所选应用，再重新打开并访问测试地址。")
                } else if failures + refused > 0 {
                    SplitNotice(text: "部分连接未能转发。请检查原 VPN 的限制，或关闭应用直连。", warning: true)
                } else {
                    SplitNotice(text: "命中或开始转发不代表公网出口已改变，请对照验证。")
                }
                Text("请用选中应用和对照应用新建连接，访问同一 IPv4 目标核对出口。")
                    .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(split.status)
            }
        }
    }
}
#endif
