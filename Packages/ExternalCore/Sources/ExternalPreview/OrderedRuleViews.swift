// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

struct OrderedRuleRow: View {
    let rule: ExternalSavedRule
    let index: Int
    let way: SplitWay
    let status: RuleRowStatus
    let canMove: Bool
    let count: Int
    let toggle: (Bool) -> Void
    let edit: () -> Void
    let remove: () -> Void
    let change: (RulePath) -> Void
    let move: (Int) -> Void

    private var title: String {
        let target: String
        switch rule.kind {
        case .ipCIDR where rule.target.hasSuffix("/32"): target = String(rule.target.dropLast(3))
        case .ipCIDR6 where rule.target.hasSuffix("/128"): target = String(rule.target.dropLast(4))
        default: target = rule.text
        }
        return (rule.routing?.application.map { $0.name + "  →  " } ?? "") + target
    }
    var body: some View {
        let path = rule.path(way), color = path == .direct ? SplitStyle.mint : SplitStyle.tint
        let subtitle = rule.kind == .application ? "所有目标" : rule.routing?.application == nil ? "所有应用" : "仅此应用"
        HStack(spacing: 12) {
            Text("\(index + 1)").monospacedDigit().foregroundStyle(SplitStyle.muted).frame(width: 24)
                .accessibilityLabel("优先级 \(index + 1)")
            if let app = rule.sourceApp { ExternalAppIcon(identifier: app.identifier) }
            else if rule.kind == .region { SplitCode(code: rule.target) }
            else { SplitIcon(symbol: SplitKind(rule.kind).symbol, size: 38) }
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(status.text.isEmpty ? (rule.enabled ? subtitle : "已停用") : status.text)
                        .font(.system(size: 12.5)).lineLimit(1)
                        .foregroundStyle(status.tone == .attention ? SplitStyle.amber : status.tone == .good ? SplitStyle.mint : SplitStyle.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.65).help(title + " · 编辑规则")
            Menu {
                ForEach(RulePath.allCases, id: \.self) { item in
                    Button { change(item) } label: {
                        if item == path { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: path == .direct ? "arrow.up.right" : "shield")
                    Text(path.name)
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    .frame(width: 104, height: 30).background(color.opacity(0.1), in: .rect(cornerRadius: 9))
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("更改走法")
            Toggle(isOn: Binding(get: { rule.enabled }, set: { toggle($0) })) { EmptyView() }
                .toggleStyle(SplitSwitchStyle()).fixedSize().accessibilityLabel(title)
            Menu {
                Button("编辑规则…", action: edit)
                Button("上移") { move(-1) }.disabled(!canMove || index == 0)
                Button("下移") { move(1) }.disabled(!canMove || index + 1 == count)
                Divider()
                Button("移除", role: .destructive, action: remove)
            } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + title)
        }.padding(.horizontal, 14).frame(height: 58).contentShape(.rect)
            .draggable(rule.id.uuidString) { Text(title).padding(10).background(SplitStyle.paper) }
    }
}

struct OrderedRuleEditor: View {
    @ObservedObject var product: SplitProduct
    let original: ExternalSavedRule?
    let saved: () -> Void
    @State private var app: RuleApplication?
    @State private var kind: SplitKind
    @State private var path: RulePath
    @State private var value: String
    @State private var countries: [String]
    @State private var apps = false
    @State private var regions = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(product: SplitProduct, original: ExternalSavedRule?, kind: SplitKind, saved: @escaping () -> Void) {
        self.product = product; self.original = original; self.saved = saved
        _app = State(initialValue: original?.sourceApp)
        _kind = State(initialValue: kind)
        _path = State(initialValue: original?.path(product.way) ?? product.way.exception)
        _value = State(initialValue: kind == .site || kind == .address ? original?.text ?? "" : "")
        _countries = State(initialValue: kind == .region ? original.map { [$0.target] } ?? [] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SplitHeading(symbol: "arrow.triangle.branch", title: original == nil ? "添加规则" : "编辑规则")
            Text("哪些应用").font(.headline)
            HStack {
                if let app {
                    ExternalAppIcon(identifier: app.identifier)
                    Text(app.name).lineLimit(1)
                    Button("改为所有应用") { self.app = nil }
                } else { Text("所有应用").foregroundStyle(SplitStyle.muted) }
                Spacer()
                Button(app == nil ? "指定应用…" : "更换…") { apps = true }
            }
            Text("访问什么目标").font(.headline)
            Picker("访问目标", selection: $kind) {
                ForEach(SplitKind.allCases, id: \.self) { item in Text(item == .application ? "全部目标" : item.name).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
            switch kind {
            case .application:
                Text(app == nil ? "先指定一个应用，或选择网站、IP、地区。" : "包括这个应用访问的所有目标。").foregroundStyle(SplitStyle.muted)
            case .region:
                HStack {
                    Text(countries.isEmpty ? "未选择地区" : countries.map(RegionName.of).joined(separator: "、")).lineLimit(2)
                    Spacer()
                    Button("选择地区…") { regions = true }
                }
            case .site, .address:
                TextField(kind == .site ? "例如 example.com 或 *.example.com" : product.addressPrompt, text: $value)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                Text(kind == .site ? "以 *. 开头时包含主域名和子域名。只有域名参与匹配。" : "支持单个地址和 CIDR 网段。")
                    .font(.callout).foregroundStyle(SplitStyle.muted)
            }
            Text("怎么连接").font(.headline)
            Picker("走法", selection: $path) {
                ForEach(RulePath.allCases, id: \.self) { item in Text(item.name).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(product.source == .app && path == .vpn ? "交给原 VPN 处理。VPN Splitter 不负责连接原 VPN。" :
                "使用同一方案的连接会共享这次修改。").font(.callout).foregroundStyle(SplitStyle.muted)
            if kind == .site && (app != nil || path == product.way.fallback || product.effect.ordered) {
                Text(product.way == .only ? "试用有序匹配时，系统未提供域名且无法判断走法的连接可能被拒绝。" :
                    "试用有序匹配时，系统未提供域名且无法判断走法的连接会保留原路径。")
                    .font(.callout).foregroundStyle(SplitStyle.amber)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: commit).buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                    .disabled(!product.editable || kind == .application && app == nil || kind == .region && countries.isEmpty)
            }
        }.frame(width: 440).padding(24).background(SplitStyle.paper)
        .sheet(isPresented: $apps) {
            ExternalApplicationPicker(choices: .init(saved: [], single: true)) { choice in
                guard let first = choice.first else { throw RuleInputError.empty }
                app = .init(name: first.displayName, identifier: first.signingIdentifier)
            }
        }
        .sheet(isPresented: $regions) {
            RegionPicker(catalog: product.regions, saved: [], chosen: countries) { codes in
                guard original == nil || codes.count == 1 else { throw ExternalProfileError.invalidRules }
                countries = codes
            }
        }
    }
    private func commit() {
        do {
            let rows: [ExternalSavedRule]
            switch kind {
            case .application:
                guard let app else { throw RuleInputError.empty }
                rows = [app.rule(UUID())]
            case .region: rows = countries.map { .init(kind: .region, target: $0) }
            case .site, .address:
                rows = try ExternalRuleTransfer.targets(value)
                guard rows.allSatisfy({ SplitKind($0.kind) == kind }) else { throw RuleInputError.invalid(value) }
            }
            let items = rows.map { row in
                let scope = kind == .application ? nil : app
                let options = scope == nil && path == product.way.exception ? nil : RuleRouting(path, application: scope)
                return ExternalSavedRule(id: original?.id ?? row.id, kind: row.kind, target: row.target,
                    applicationIdentifier: row.applicationIdentifier, enabled: original?.enabled ?? true, routing: options)
            }
            if items.count == 1 { try product.editor.save(items[0], replacing: original) }
            else if original == nil { try product.editor.add(items) }
            else { throw ExternalProfileError.invalidRules }
            saved(); dismiss()
        } catch { self.error = RuleListEditor.message(error) }
    }
}

struct PlanEditor: View {
    @ObservedObject var product: SplitProduct
    @State private var name = ""
    @State private var copy = true
    @State private var way: SplitWay
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(product: SplitProduct) { self.product = product; _way = State(initialValue: product.way) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.stack.3d.up", title: "新建规则方案")
            TextField("方案名称，例如「开发工作」", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
            Toggle("复制「\(product.planName)」的规则", isOn: $copy)
            if product.source != .app && product.obstacle(.except) == nil {
                Picker("未匹配的连接", selection: $way) {
                    Text("走 VPN").tag(SplitWay.except)
                    Text("直连").tag(SplitWay.only)
                }.pickerStyle(.segmented)
            }
            Text("创建后仅当前 VPN 来源切换到新方案，原方案保持不变。").foregroundStyle(SplitStyle.muted)
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建") {
                    do { try product.duplicatePlan(name, way: way, empty: !copy); dismiss() }
                    catch { self.error = "请使用不重复的 1～32 字名称，最多保存 16 个自建方案。" }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }.frame(width: 410).padding(24)
    }
}

struct RuleSimulation: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss
    @State private var application = ""
    @State private var host = ""
    @State private var address = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "arrow.triangle.branch", title: "规则试算")
            Picker("来源应用", selection: $application) {
                Text("其他应用").tag("")
                ForEach(Array(Set(product.rules.compactMap(\.sourceApp))).sorted { $0.name < $1.name }, id: \.self) { item in
                    Text(item.name).tag(item.identifier)
                }
            }
            TextField("网站，例如 github.com", text: $host).textFieldStyle(.roundedBorder)
            TextField("目标 IP，用于判断网段和地区", text: $address).textFieldStyle(.roundedBorder)
            let result = try? product.simulate(application: application, host: host, address: address)
            Text(result ?? "请检查网站和 IP 的格式。").font(.headline).foregroundStyle(SplitStyle.tint)
                .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(SplitStyle.wash, in: .rect(cornerRadius: 12))
            Text("只根据输入和规则推算，不联网，不保存。实际出口请另行核实。").foregroundStyle(SplitStyle.muted)
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(SplitPrimaryStyle()) }
        }.frame(width: 430).padding(24)
    }
}
#endif
