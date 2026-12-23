// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

struct ApplicationSplitPanel: View {
    @ObservedObject var split: ApplicationSplit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: split.phase == .running ? "应用直连验证中" : split.status)
            Text(split.selection?.onlyChrome == true
                 ? "Chrome 和同版本的内置网络助手尝试直连。Firefox 等其他应用保持原来的网络。只影响新建的 IPv4 连接。"
                 : "只处理所选应用新建的 IPv4 连接。未识别的独立进程沿用系统路径。保留原 DNS。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(split.selection?.rules ?? []) { rule in
                        HStack(spacing: 12) {
                            ExternalAppIcon(identifier: rule.applicationIdentifier)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.target).font(.headline)
                                Text(rule.applicationIdentifier == "com.google.Chrome" ? "包含 Google Chrome Helper" : rule.applicationIdentifier ?? "")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).truncationMode(.middle)
                            Spacer()
                        }.padding(.horizontal, 14).frame(minHeight: 57)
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
                        SplitFact(title: "版本未确认，沿用原网络", value: "\(split.unverifiedSources) 次")
                    }
                }
                if failures + refused > 0 {
                    SplitNotice(text: "部分连接未能转发。请检查原 VPN 的限制，或关闭应用直连。", warning: true)
                } else if split.selection?.onlyChrome == true {
                    Text("可选对照   重新打开 Chrome 和 Firefox，分别访问 https://api.ipify.org 。网站会看到出口 IP。请只核对结果，无需分享地址。")
                        .font(.callout).foregroundStyle(SplitStyle.muted).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    SplitNotice(text: "命中次数仅供核对，不能证明实际公网出口。")
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(split.status)
            }
        }
    }
}
#endif
