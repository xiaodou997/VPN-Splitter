// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

struct ApplicationSplitPanel: View {
    @ObservedObject var split: ApplicationSplit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: split.phase == .running ? "应用直连验证中" : split.status)
            Text(split.selection?.onlyChrome == true
                 ? "Chrome 及已验证的内置助手会尝试直连。仅限新建的 IPv4 连接，Firefox 等其他应用沿用原网络。"
                 : "只处理所选应用新建的 IPv4 连接。未识别的独立进程沿用系统路径。保留原 DNS。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(split.selection?.rules ?? []) { rule in
                        HStack(spacing: 12) {
                            ExternalAppIcon(identifier: rule.applicationIdentifier)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.target).font(.headline)
                                Text(rule.applicationIdentifier == "com.google.Chrome" ? "含已验证的内置助手" : rule.applicationIdentifier ?? "")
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
                if split.selection?.onlyChrome == true {
                    Text("可用 Chrome 和 Firefox 分别访问 https://api.ipify.org 对照 IPv4 出口。网站会看到出口 IP，无需分享地址。")
                        .font(.callout).foregroundStyle(SplitStyle.muted).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(split.status)
            }
        }
    }
}
#endif
