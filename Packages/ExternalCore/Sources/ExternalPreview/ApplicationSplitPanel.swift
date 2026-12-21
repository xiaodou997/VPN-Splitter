// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore

struct ApplicationSplitPanel: View {
    @ObservedObject var split: ApplicationSplit
    @ObservedObject var profiles: ExternalProfilesModel
    @State private var consent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: split.phase == .running ? "应用直连验证中" : "核对直连应用")
            Text("只处理下面应用新建的 IPv4 连接。其他应用和未识别的独立子进程沿用系统路径。保留原 DNS。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                SplitPanel {
                    ForEach(split.selection?.rules ?? []) { rule in
                        HStack(spacing: 12) {
                            ExternalAppIcon(identifier: rule.applicationIdentifier)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.target).font(.headline)
                                Text(rule.applicationIdentifier ?? "").font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).truncationMode(.middle)
                            Spacer()
                        }.padding(.horizontal, 14).frame(minHeight: 57)
                    }
                }
            }.frame(minHeight: 60)
            if let feedback = split.feedback { SplitNotice(text: feedback, warning: true) }
            if split.phase == .reviewing || split.phase == .authorizing {
                Toggle("已获授权，并已准备隔离环境和独立恢复方式", isOn: $consent)
                    .disabled(split.phase == .authorizing)
                if !split.authorized {
                    Text(split.phase == .authorizing ? "请在 macOS 系统设置中允许网络扩展。批准后仍需单独确认开启。" :
                        "请先允许应用直连扩展。系统批准后仍需你单独确认开启。")
                    HStack {
                        Button("返回") { split.dismiss() }
                        Spacer()
                        if split.phase == .authorizing { ProgressView().controlSize(.small) }
                        Button(split.phase == .authorizing ? "等待系统批准…" : "允许网络扩展…") {
                            split.activate(consent: consent)
                        }.buttonStyle(SplitPrimaryStyle()).disabled(!consent)
                    }.disabled(split.phase == .authorizing)
                } else {
                    Text("如果原 VPN 不允许直连，所选应用可能连接失败。停止后请重新建立连接。")
                    HStack {
                        Button("返回") { split.dismiss() }
                        Spacer()
                        Button("确认开启应用直连") {
                            split.start(consent: consent) { try await ApplicationSelection(profiles.confirmedWorkspace()) }
                        }.buttonStyle(SplitPrimaryStyle()).disabled(!consent)
                    }
                }
            } else if split.phase == .running, let report = split.report {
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
                SplitNotice(text: failures + refused > 0 ? "部分连接未能转发。请检查原 VPN 的网络限制，或关闭应用直连。" :
                    "命中次数仅供核对，不能证明实际公网出口。", warning: failures + refused > 0)
            } else {
                HStack { ProgressView().controlSize(.small); Text(split.status) }
            }
        }
    }
}
#endif
