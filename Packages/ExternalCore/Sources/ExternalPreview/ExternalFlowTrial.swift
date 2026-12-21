// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import ExternalFlowWire

struct ExternalFlowTrial: View {
    @ObservedObject var bridge: ExternalFlowBridgeModel
    let locked: Bool
    @State private var picking = false
    @State private var candidate: ExternalInstalledApplication?
    @State private var confirming = false

    var body: some View {
        SplitPanel {
            VStack(alignment: .leading, spacing: 12) {
                Label("单应用对照", systemImage: "app.badge.checkmark").font(.headline)
                Text("选择一个应用，单独导出到本机实验文件。主方案保持不变。还需在已签名的独立探针中重载并启动。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("选择本机应用…") { picking = true }
                        .disabled(locked || bridge.busy)
                    Button("读取本机报告") { bridge.reload() }.disabled(bridge.busy)
                }
                Text(bridge.message).font(.callout).textSelection(.enabled)
                if let snapshot = bridge.snapshot, let report = snapshot.providerReport {
                    Divider()
                    Text("上次报告 · " + snapshot.capturedAt.formatted(date: .abbreviated, time: .standard))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let matches = report.applicationMatches,
                       let skipped = report.domainRuleSkippedHostnameNil, let buckets = report.buckets {
                        LabeledContent("已载入的规则", value: String(report.rulesLoaded))
                        LabeledContent("先命中应用规则的连接", value: String(matches))
                        LabeledContent("缺少主机名而跳过域名规则", value: String(skipped))
                        if report.rulesRejected > 0 || report.relayPaused {
                            SplitNotice(text: report.relayPaused ? "报告采集时转发已暂停。" : "探针拒绝了规则，请检查后再测试。", warning: true)
                        }
                        if !buckets.isEmpty {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                                GridRow {
                                    Text("来源类别"); Text("TCP"); Text("UDP"); Text("可见域名 / 总数"); Text("应用命中")
                                }.foregroundStyle(.secondary)
                                ForEach(FlowSourceCategory.allCases, id: \.rawValue) { category in
                                    if let counts = buckets[category.rawValue] {
                                        GridRow {
                                            Text(category.displayName)
                                            Text("\(counts.tcp)"); Text("\(counts.udp)")
                                            Text("\(counts.withRemoteHostname) / \(counts.total)")
                                            Text("\(counts.applicationMatches)")
                                        }
                                    }
                                }
                            }.font(.callout.monospacedDigit())
                        }
                        Text("报告为探针累计计数。来源仅作粗略分类，命中不代表转发成功。请用新连接对照实际出口。")
                            .foregroundStyle(.secondary).font(.caption)
                    } else {
                        Text("旧报告没有应用命中数据。请使用新版探针生成报告。").foregroundStyle(.secondary)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .sheet(isPresented: $picking, onDismiss: { confirming = candidate != nil }) {
            ExternalApplicationPicker(choices: .init(saved: [], single: true)) { candidate = $0.first }
        }
        .alert("替换本机实验规则？", isPresented: $confirming, presenting: candidate) { app in
            Button("取消", role: .cancel) { candidate = nil }
            Button("仅导出此应用") {
                guard !locked, !bridge.busy else { return }
                let rule = ExternalSavedRule(kind: .application, target: app.displayName,
                                             applicationIdentifier: app.signingIdentifier)
                bridge.exportRules(profile: .init(name: "单应用对照", rules: [rule]))
                candidate = nil
            }
        } message: { app in
            Text("\(app.displayName)（\(app.signingIdentifier)）将成为唯一实验规则。导出不会启动探针或修改当前连接。")
        }
    }
}

private extension FlowSourceCategory {
    var displayName: String {
        switch self {
        case .browser: "浏览器"
        case .electron: "桌面框架"
        case .runtime: "开发工具"
        case .system: "系统"
        case .other: "其他"
        }
    }
}
#endif
