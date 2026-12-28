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
        let type = RuleCategory(SplitKind(rule.kind))
        let subtitle = type == .app ? "应用 · 所有目标" :
            type.rawValue + (rule.routing?.application == nil ? " · 所有应用" : " · 仅此应用")
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal").font(.caption2)
                Text("\(index + 1)").monospacedDigit()
            }.frame(width: 44).foregroundStyle(SplitStyle.muted)
                .help(canMove ? "拖到其他规则上可调整优先级" : "清空搜索后可调整优先级")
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
                Button("移到最前") { move(-index) }.disabled(!canMove || index == 0)
                Button("上移") { move(-1) }.disabled(!canMove || index == 0)
                Button("下移") { move(1) }.disabled(!canMove || index + 1 == count)
                Button("移到最后") { move(count - 1 - index) }.disabled(!canMove || index + 1 == count)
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
    let saved: () -> Void
    @State private var draft: RuleDraft
    @State private var apps = false
    @State private var regions = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(product: SplitProduct, original: ExternalSavedRule?, kind: SplitKind, saved: @escaping () -> Void) {
        self.product = product; self.saved = saved
        _draft = State(initialValue: RuleDraft(original: original, kind: kind, way: product.way))
    }

    private var editing: Bool { draft.original != nil }
    private var appNames: String { draft.apps.map(\.name).joined(separator: "、") }
    private var areaNames: String { draft.countries.map(RegionName.of).joined(separator: "、") }
    private var guidance: String {
        if let scope = draft.original?.routing?.application {
            return "保留旧规则的范围，仅用于「\(scope.name)」。新建同一目标的规则可以用于所有应用。"
        }
        switch draft.category {
        case .app: return "匹配所选应用的连接。排在它前面的规则仍然优先。"
        case .target: return "所有应用共用。*.example.com 包括主域名和子域名。"
        case .region: return "所有应用共用，按目标服务器的 IP 归属地匹配。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "arrow.triangle.branch", title: editing ? "编辑" + draft.category.rawValue + "规则" : "添加规则")
            if !editing {
                Picker("规则类型", selection: $draft.category) {
                    ForEach(RuleCategory.allCases, id: \.self) { category in Text(category.rawValue).tag(category) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                    .onChange(of: draft.category) { error = nil }
            }
            VStack(alignment: .leading, spacing: 9) {
                switch draft.category {
                case .app:
                    choice(appNames, symbol: "square.grid.2x2", action: "选择应用") { apps = true }
                case .region:
                    choice(areaNames, symbol: "globe", action: "选择地区") { regions = true }
                case .target:
                    if editing {
                        TextField("域名、IP 或网段", text: $draft.targets).textFieldStyle(.roundedBorder).controlSize(.large)
                    } else {
                        TextEditor(text: $draft.targets)
                            .font(.system(size: 14)).scrollContentBackground(.hidden)
                            .padding(9).frame(height: 100).background(SplitStyle.background, in: .rect(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(SplitStyle.separator))
                            .overlay(alignment: .topLeading) {
                                if draft.targets.isEmpty {
                                    Text("可混合填写域名、IP 和网段，每行一项\n例如 *.example.com 或 192.0.2.0/24")
                                        .foregroundStyle(SplitStyle.muted).padding(.horizontal, 14).padding(.top, 10)
                                        .allowsHitTesting(false)
                                }
                            }.accessibilityLabel("域名、IP 或网段")
                    }
                }
                Text(guidance).foregroundStyle(SplitStyle.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("连接方式").font(.headline)
                Spacer()
                Picker("连接方式", selection: $draft.path) {
                    ForEach(RulePath.allCases, id: \.self) { item in Text(item.name).tag(item) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 230).controlSize(.large)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Text(editing ? "保存后保留原位置" : "新规则加到末尾，可拖动调整")
                    .foregroundStyle(SplitStyle.muted).font(.callout)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: commit).buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                    .disabled(!product.editable || draft.empty)
            }
        }.frame(width: 440).padding(24).background(SplitStyle.paper)
        .sheet(isPresented: $apps) {
            ExternalApplicationPicker(choices: .init(saved: [], single: editing)) { choice in
                draft.apps = choice.map { .init(name: $0.displayName, identifier: $0.signingIdentifier) }
            }
        }
        .sheet(isPresented: $regions) {
            RegionPicker(catalog: product.regions, saved: [], single: editing, chosen: draft.countries) { draft.countries = $0 }
        }
    }

    private func choice(_ names: String, symbol: String, action: String, open: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SplitIcon(symbol: symbol, size: 36)
            Text(names.isEmpty ? (editing ? "未选择" : "可一次选择多项") : names).lineLimit(2).help(names)
            Spacer()
            Button(names.isEmpty ? action + "…" : "重新选择…", action: open).buttonStyle(SplitQuietStyle())
        }.padding(12).background(SplitStyle.background, in: .rect(cornerRadius: 12))
    }

    private func commit() {
        do {
            let items = try draft.rows(for: product.way)
            if let original = draft.original { try product.editor.save(items[0], replacing: original) }
            else { try product.editor.add(items) }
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
