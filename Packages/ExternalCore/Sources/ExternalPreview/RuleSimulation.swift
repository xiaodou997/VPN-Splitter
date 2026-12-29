// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

struct RuleSimulation: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss
    @State var input = SimulationInput()
    @State private var error: String?

    private var apps: [RuleApplication] {
        var seen = Set<String>()
        return product.rules.compactMap(\.sourceApp).filter { seen.insert($0.identifier).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "arrow.triangle.branch", title: L("规则试算"))
            let result = try? product.trace(input)
            let sites = product.rules.filter { $0.enabled && ($0.kind == .domain || $0.kind == .domainSuffix) }
            if !sites.isEmpty {
                HStack {
                    Text("取自规则").foregroundStyle(SplitStyle.muted)
                    ForEach(sites.prefix(3)) { site in
                        Button(site.text) { input.host = site.target; input.address = ""; input.region = "" }
                            .buttonStyle(SplitQuietStyle()).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    VStack(alignment: .leading) {
                        Text("来源应用").fontWeight(.medium)
                        Picker("来源应用", selection: $input.application) {
                            Text("其他应用").tag("")
                            ForEach(apps, id: \.identifier) { item in Text(item.label).tag(item.identifier) }
                        }.labelsHidden().frame(maxWidth: .infinity)
                    }
                    VStack(alignment: .leading) {
                        Text("访问域名").fontWeight(.medium)
                        TextField("例如 api.github.com", text: $input.host)
                    }
                }
                GridRow {
                    VStack(alignment: .leading) {
                        Text("目标 IP").fontWeight(.medium)
                        TextField("IPv4 或 IPv6", text: $input.address)
                    }
                    VStack(alignment: .leading) {
                        Text("目标地区 · 仅试算").fontWeight(.medium)
                        Picker("目标地区", selection: $input.region) {
                            let automatic = input.region.isEmpty ? result?.region.map(RegionName.of) : nil
                            Text(automatic.map { L("按 IP · ") + $0 } ?? L("按 IP 自动判断")).tag("")
                            if let catalog = product.regions {
                                ForEach(catalog.common + catalog.others) { area in Text(area.name).tag(area.code) }
                            }
                        }.labelsHidden().frame(maxWidth: .infinity)
                    }
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            if let result { trace(result) }
            else { SplitNotice(text: L("请检查域名和单个 IP 的格式，不能使用通配符或网段试算。"), warning: true) }
            if product.needsReconnection { SplitNotice(text: L("试算使用修改后的规则，当前连接需重连后才会采用。")) }
            if let error { SplitNotice(text: error, warning: true) }
            Text("只按输入和当前方案试算，不查询 DNS，不保存输入。命中规则不能证明实际出口。")
                .foregroundStyle(SplitStyle.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if product.lists.canUndo(product.way, source: product.source) {
                    Button("撤销上次规则调整") {
                        do { try product.lists.undo(product.way, source: product.source); error = nil }
                        catch { self.error = RuleListEditor.message(error) }
                    }.disabled(!product.editable)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(SplitPrimaryStyle())
            }
        }.frame(width: 490).padding(24).background(SplitStyle.paper)
            .onChange(of: input) { error = nil }
            .onChange(of: product.source) { dismiss() }
    }

    @ViewBuilder private func trace(_ trace: RuleTrace) -> some View {
        let color = trace.path == nil ? SplitStyle.amber : trace.path == .direct ? SplitStyle.mint : SplitStyle.tint
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(trace.path.map { $0 == .direct ? L("预计直连") : product.source == .app ? L("预计跟随原 VPN") : L("预计走 VPN") } ?? L("暂时无法判断"))
                    .font(.system(size: 17, weight: .bold))
                Text(trace.message).lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            Image(systemName: trace.path == nil ? "questionmark.circle" : trace.path == .direct ? "arrow.up.right" : "shield")
                .font(.system(size: 22))
        }.foregroundStyle(color).padding(14).background(color.opacity(0.10), in: .rect(cornerRadius: 12))
        if !trace.hits.isEmpty {
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(trace.hits) { hit in
                        let winner = trace.winner == hit.id
                        let path = hit.rule.path(product.way)
                        HStack(spacing: 10) {
                            Text("\(hit.index + 1)").foregroundStyle(SplitStyle.muted).monospacedDigit().frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((hit.rule.routing?.application.map { $0.name + " · " } ?? "") + hit.rule.text)
                                    .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                Text(winner ? L("首条命中") : trace.winner == nil ? L("条件相符，优先级待确认") : L("同样匹配，排在后面"))
                                    .font(.caption).foregroundStyle(SplitStyle.muted)
                            }
                            Spacer()
                            Label(path.name, systemImage: path == .direct ? "arrow.up.right" : "shield")
                                .foregroundStyle(path == .direct ? SplitStyle.mint : SplitStyle.tint)
                            if let first = trace.winner, !winner {
                                Button("优先", systemImage: "arrow.up") {
                                    do {
                                        guard try product.trace(input).winner == first else { throw ExternalProfileError.staleRevision }
                                        try product.editor.move(hit.id, to: first); error = nil
                                    } catch { self.error = RuleListEditor.message(error) }
                                }.buttonStyle(SplitQuietStyle()).disabled(!product.editable)
                            }
                        }.padding(.horizontal, 12).frame(height: 55)
                            .background(winner ? color.opacity(0.08) : SplitStyle.background, in: .rect(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(winner ? color : SplitStyle.separator))
                    }
                }.padding(1)
            }.frame(height: CGFloat(min(3, trace.hits.count)) * 62).scrollBounceBehavior(.basedOnSize)
            if trace.hits.count > 1 && trace.winner != nil {
                Text("点「优先」会修改当前方案，把该规则移到首条命中项之前并重新试算。")
                    .foregroundStyle(SplitStyle.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
