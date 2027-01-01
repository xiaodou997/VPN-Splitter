// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

struct RulePlanManager: View {
    @ObservedObject var product: SplitProduct
    var changingFallback = false
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: SplitLists.Plan?
    @State private var switching: SplitLists.Plan?
    @State private var pending: SplitLists.Plan?
    @State private var confirmStop = false
    @State private var error: String?
    @State private var edit: Edit?

    private struct Edit: Identifiable {
        let id = UUID()
        var plan: SplitLists.Plan?
        var rename = false
        var copy = true
    }
    private var options: [SplitLists.Plan] {
        guard let doc = product.lists.lists else { return [] }
        return [SplitLists.Plan(L("日常分流"), way: .except, list: doc.except),
                SplitLists.Plan(L("仅指定项目走 VPN"), way: .only, list: doc.only)] + product.planChoices
    }
    private var active: UUID? { product.lists.currentList(product.way, source: product.source)?.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.stack.3d.up", title: changingFallback ? L("未匹配的连接") : L("管理规则方案"))
            if changingFallback {
                Text(L("「\(product.planName)」当前未匹配时") + product.fallbackLabel + L("。保留已有方案，复制规则并调整副本的默认走法。"))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("同名方案在不同 VPN 来源间共享修改。想单独调整时，先复制一份。").foregroundStyle(SplitStyle.muted)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(options) { item in
                            if item.id != options.first?.id { Divider() }
                            row(item)
                        }
                    }.padding(.horizontal, 13)
                }.frame(height: min(345, CGFloat(options.count) * 75))
                    .background(SplitStyle.background, in: .rect(cornerRadius: 12))
            }
            if product.current != nil {
                HStack {
                    Text("编辑或切换方案前需先停止当前会话。").foregroundStyle(SplitStyle.muted)
                    Spacer()
                    Button("停止当前会话") { switching = nil; confirmStop = true }
                }
            } else if !product.canSelectPlan {
                Text(product.summary.recovers ? L("请先返回首页检查并清理。") : L("正在等待保存或连接结束…")).foregroundStyle(SplitStyle.muted)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                if !changingFallback {
                    Button("新建方案", systemImage: "plus") { edit = Edit(copy: false) }.disabled(!product.canSelectPlan)
                }
                Spacer()
                Button(changingFallback ? L("取消") : L("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                if changingFallback {
                    Button("复制并调整…") { edit = Edit() }.buttonStyle(SplitPrimaryStyle()).disabled(!product.canSelectPlan)
                }
            }
        }.frame(width: 486).padding(24).background(SplitStyle.paper)
        .sheet(item: $edit) { action in
            PlanEditor(product: product, original: action.plan, rename: action.rename, copy: action.copy,
                       target: changingFallback ? (product.way == .except ? .only : .except) : nil)
        }
        .onChange(of: active) { if changingFallback { dismiss() } }
        .onChange(of: product.source) { dismiss() }
        .onChange(of: product.connection?.id) { dismiss() }
        .onChange(of: product.canSelectPlan) { _, ready in
            if ready, let item = pending { pending = nil; choose(item) }
        }
        .alert("停止当前会话？", isPresented: $confirmStop) {
            Button("取消", role: .cancel) { switching = nil }
            Button(switching == nil ? L("停止") : L("停止并切换")) {
                pending = switching; switching = nil
                product.turnOff()
                if product.canSelectPlan, let item = pending { pending = nil; choose(item) }
            }
        } message: {
            Text((product.current?.source == .app ? L("只关闭分流，原 VPN 由其客户端管理。") : L("将断开当前配置文件连接。")) +
                 (switching.map { L("选用「") + $0.name + L("」后需手动开启。") } ?? ""))
        }
        .alert("删除这份方案？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                do { try product.deletePlan(item.id); error = nil } catch { self.error = RuleListEditor.message(error) }
            }
        } message: { item in Text(L("同时移除「\(item.name)」中的 \(item.list.rules.count) 条规则。")) }
    }

    private func row(_ item: SplitLists.Plan) -> some View {
        let custom = product.planChoices.contains { $0.id == item.id }
        let users = custom ? product.users(of: item) : product.sources.filter {
            ($0 != .app || item.way == .except) && product.lists.lists?.selected($0.rawValue, item.way) == nil
        }
        let current = active == item.id
        let reason = product.obstacle(.init(item.way))
        return HStack(spacing: 10) {
            SplitIcon(symbol: current ? "checkmark.circle" : "square.stack.3d.up", size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(L("\(item.list.rules.count) 条 · \(item.way.name)") + (custom ? "" : L(" · 内置")))
                    .foregroundStyle(SplitStyle.muted)
                if !users.isEmpty {
                    Text(L("关联 ") + users.map(\.name).joined(separator: L("、"))).font(.caption).foregroundStyle(SplitStyle.muted)
                }
            }
            Spacer()
            if current { Text("当前方案").foregroundStyle(SplitStyle.mint) }
            else if let reason { Text("不适用").foregroundStyle(SplitStyle.muted).help(reason) }
            else {
                Button(product.current == nil ? L("选用") : L("停止并切换…")) { choose(item) }.buttonStyle(SplitQuietStyle())
                    .disabled((!product.canSelectPlan && product.current == nil) || product.lists.busy || pending != nil)
            }
            Menu {
                Button("复制方案…") { edit = Edit(plan: item) }.disabled(reason != nil)
                if custom {
                    Button("重命名…") { edit = Edit(plan: item, rename: true) }
                    Divider()
                    Button(users.isEmpty ? L("删除方案…") : L("仍有关联，无法删除"), role: .destructive) { deleting = item }
                        .disabled(!users.isEmpty)
                }
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(!product.canSelectPlan)
                .accessibilityLabel(L("管理 ") + item.name)
        }.frame(height: 73)
    }

    private func choose(_ item: SplitLists.Plan) {
        do {
            guard options.contains(item) else { throw ExternalProfileError.staleRevision }
            try product.checkForPlan(item.list.rules, way: item.way)
            if product.current != nil { switching = item; confirmStop = true; return }
            let custom = product.planChoices.contains { $0.id == item.id }
            try product.choosePlan(custom ? item.id : nil, way: item.way)
            dismiss()
        } catch { self.error = RuleListEditor.message(error) }
    }
}

struct RuleOverview: View {
    @State private var observing = false
    @State private var diagnosing = false
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let counts = product.countsByRule
        VStack(alignment: .leading, spacing: 13) {
            SplitHeading(symbol: "network", title: L("连接与规则"))
            SplitPanel {
                SplitFact(title: product.source.name, value: product.headline.title)
                Divider()
                SplitFact(title: L("规则方案"), value: product.planName)
                Divider()
                SplitFact(title: L("未匹配的连接"), value: product.fallbackLabel)
                ForEach(RulePath.allCases, id: \.self) { path in
                    let rows = product.effect.rules.filter { $0.path(product.way) == path }
                    let total = rows.reduce(0) { $0 + (counts[$1.id] ?? 0) }
                    Divider()
                    SplitFact(title: path.name, value: L("\(rows.count) 条启用") + (counts.isEmpty ? "" : L(" · 匹配 \(total) 次")))
                }
            }
            if product.source == .app, let dns = product.split.dnsCounts {
                Text(L("直连 DNS · 本地回答 \(dns.local) 次，回退 \(dns.fallback) 次，沿用原解析 \(dns.original) 次。"))
                    .font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
            }
            if product.webApplies, let stats = product.split.webCounts {
                if let six = stats.confirmedIPv6 {
                    Text(L("网页直连规则确认次数　IPv4 \(stats.confirmed - six) · IPv6 \(six)"))
                        .font(.callout.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                Text(L("通配符查询 \(product.split.webQueries) 次，候选 \(stats.candidates) 次，确认直连规则 \(stats.confirmed) 次，选用原隧道 \(stats.original) 次，无法核对 \(stats.unavailable) 次。"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if product.source == .app && product.rules.contains(where: product.rules.canReviewDefaultApp) {
                Text("部分应用与默认走法相同。可复制方案后检查这些行。只保留直连规则会改为按地址分流，共用地址的网站可能一起直连。")
                    .font(.callout).foregroundStyle(SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
            }
            Text(product.needsReconnection ? L("当前方案已更改，重连后生效。") : product.ruleGuide)
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            Text("计数仅来自本次有序代理，按每条新连接的第一个目标计算。出口需要另行验证。")
                .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                if product.source == .app, product.split.liveSession != nil {
                    Button("实时连接…") { observing = true }.buttonStyle(DialogActionStyle())
                    Button("网站诊断…") { diagnosing = true }.buttonStyle(DialogActionStyle())
                }
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(DialogActionStyle(primary: true)).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 420).padding(24).background(SplitStyle.paper)
        .sheet(isPresented: $diagnosing) {
            WebsiteDiagnosisView(product: product, split: product.split)
        }
        .sheet(isPresented: $observing) {
            LiveConnectionsView(product: product, split: product.split)
        }
    }
}
#endif
