// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

struct RuleToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .medium)).foregroundStyle(SplitStyle.ink)
            .padding(.horizontal, 11).frame(height: 34)
            .background(configuration.isPressed ? SplitStyle.wash : SplitStyle.paper, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SplitStyle.separator))
            .opacity(enabled ? 1 : 0.55)
    }
}

struct OrderedRuleRow: View {
    let rule: ExternalSavedRule
    let index: Int
    let way: SplitWay
    let status: RuleRowStatus
    let canMove: Bool
    let count: Int
    var hits: Int? = nil
    var selected: Bool? = nil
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
        case .application: target = rule.sourceApp?.label ?? rule.text
        default: target = rule.text
        }
        return (rule.routing?.application.map { $0.name + "  →  " } ?? "") + target
    }
    var body: some View {
        let path = rule.path(way), color = path == .direct ? SplitStyle.mint : SplitStyle.tint
        let type = RuleCategory(SplitKind(rule.kind))
        let categoryName = type == .target ? (SplitKind(rule.kind) == .site ? L("域名") : L("IP 或网段")) : NSLocalizedString(type.rawValue, comment: "")
        let subtitle = type == .app ? L("应用 · 所有目标") :
            categoryName + (rule.routing?.application == nil ? L(" · 所有应用") : L(" · 仅此应用"))
        HStack(spacing: 12) {
            if let selected {
                Toggle(L("选择 ") + title, isOn: Binding(get: { selected }, set: { _ in edit() }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            HStack(spacing: 6) {
                if selected == nil { Image(systemName: "line.3.horizontal").font(.caption2) }
                Text("\(index + 1)").monospacedDigit()
            }.frame(width: 44).foregroundStyle(SplitStyle.muted)
                .help(selected != nil ? L("原始序号") : canMove ? L("拖到其他规则上可调整优先级") : L("清空搜索后可调整优先级"))
                .accessibilityLabel(L("优先级 \(index + 1)"))
            if let app = rule.sourceApp { ExternalAppIcon(identifier: app.identifier) }
            else if rule.kind == .region { SplitCode(code: rule.target) }
            else { SplitIcon(symbol: SplitKind(rule.kind).symbol, size: 38) }
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(status.tone == .invalid ? Color.red : Color.primary).lineLimit(1).truncationMode(.middle)
                    Text(status.text.isEmpty ? (rule.enabled ? subtitle : L("已停用")) : status.text)
                        .font(.system(size: 12.5)).lineLimit(1)
                        .foregroundStyle(status.tone == .invalid ? Color.red : status.tone == .attention ? SplitStyle.amber : status.tone == .good ? SplitStyle.mint : SplitStyle.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.65).help(title + L(" · 编辑规则"))
            if let hits {
                Text(L("\(hits) 次")).font(.callout.monospacedDigit()).foregroundStyle(SplitStyle.muted)
                    .help("本次有序代理中首个目标命中此行的新连接数，包含交回系统的连接。")
            }
            if selected != nil {
                Label(path.name, systemImage: path == .direct ? "arrow.up.right" : "shield").foregroundStyle(color)
            } else {
                actions(path, color)
            }
        }.padding(.horizontal, 14).frame(height: 53).contentShape(.rect)
    }

    @ViewBuilder private func actions(_ path: RulePath, _ color: Color) -> some View {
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
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("管理 ") + title)
    }
}

struct OrderedRuleEditor: View {
    @ObservedObject var product: SplitProduct
    let saved: () -> Void
    @State private var draft: RuleDraft
    @StateObject private var search = ExternalApplicationSearchModel()
    @State private var regionQuery = ""
    @State private var saving = false
    @State private var commitJob: Task<Void, Never>?
    @State private var confirmVersions = false
    private var includesVersions: Bool {
        draft.category == .app && draft.apps.contains { search.checked[$0.identifier]?.multiple == true }
    }
    private var checked: Bool {
        draft.category != .app || draft.apps.allSatisfy { owner in
            guard let family = search.checked[owner.identifier] else { return false }
            return family.problem == nil && family.builds.contains { $0.displayName == owner.name }
        }
    }
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(product: SplitProduct, original: ExternalSavedRule?, kind: SplitKind, saved: @escaping () -> Void) {
        self.product = product; self.saved = saved
        _draft = State(initialValue: RuleDraft(original: original, kind: kind, way: product.way))
    }

    private var editing: Bool { draft.original != nil }
    private var appNames: String { draft.apps.map(\.label).joined(separator: L("、")) }
    private var areaNames: String { draft.countries.map(RegionName.of).joined(separator: L("、")) }
    private var guidance: String {
        if let scope = draft.original?.routing?.application {
            return L("保留旧规则的范围，仅用于「\(scope.name)」。新建同一目标的规则可以用于所有应用。")
        }
        switch draft.category {
        case .app: return L("匹配所选应用的连接。排在它前面的规则仍然优先。")
        case .target: return L("所有应用共用。*.example.com 包括主域名和子域名。")
        case .region: return L("所有应用共用，按目标服务器的 IP 归属地匹配。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "arrow.triangle.branch", title: editing ? draft.category.editTitle : L("添加规则"))
            if !editing {
                Picker("规则类型", selection: $draft.category) {
                    ForEach(RuleCategory.allCases, id: \.self) { category in Text(LocalizedStringKey(category.rawValue)).tag(category) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                    .onChange(of: draft.category) { error = nil }
            }
            VStack(alignment: .leading, spacing: 9) {
                switch draft.category {
                case .app:
                    appChooser
                case .region:
                    regionChooser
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
                Text(editing ? L("保存后保留原位置") : L("新规则加到末尾，可拖动调整"))
                    .foregroundStyle(SplitStyle.muted).font(.callout)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? L("正在核验…") : L("保存")) {
                    if includesVersions { confirmVersions = true } else { commit() }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                    .disabled(!product.editable || draft.empty || !checked)
            }
        }.frame(width: 475).padding(24).background(SplitStyle.paper)
            .disabled(saving)
            .onDisappear { commitJob?.cancel() }
            .alert("一起处理这些应用的所有版本？", isPresented: $confirmVersions) {
                Button("取消", role: .cancel) {}
                Button("使用所有版本并保存", action: commit)
            } message: {
                Text(draft.apps.compactMap { app in
                    guard let group = search.checked[app.identifier], group.multiple else { return nil }
                    return group.versions.joined(separator: L("、"))
                }.joined(separator: "\n") + L("\n以后只纳入同一开发者、同一标识且通过验签的版本。"))
            }
            .onChange(of: product.source) { dismiss() }
            .onChange(of: product.plan?.id) { dismiss() }
    }

    private var appChooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("程序类型", selection: $search.filter) {
                ForEach(ExternalApplicationSearchModel.Filter.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            TextField("搜索应用、命令或签名标识", text: $search.query).textFieldStyle(.roundedBorder)
            switch search.state {
            case .loading: ProgressView("正在读取本机应用…").frame(maxWidth: .infinity, minHeight: 186)
            case .timedOut: Button("读取超时，重新查找") { search.retry() }.frame(maxWidth: .infinity, minHeight: 186)
            case .loaded:
                let existing = Set(product.rules.filter { $0.kind == .application && $0.id != draft.original?.id && $0.enabled }.compactMap(\.applicationIdentifier))
                grid(empty: search.results.isEmpty) {
                    ForEach(search.results) { app in
                        let selected = draft.apps.contains { $0.identifier == app.id && $0.name == app.displayName }
                        let family = search.checked[app.id]
                        choice(RuleApplication(name: app.displayName, identifier: app.id).label, selected, existing.contains(app.id), detail: search.detail(app)) {
                            if app.command { SplitIcon(symbol: "terminal", size: 29) }
                            else { ExternalAppIcon(identifier: app.bundleIdentifier ?? app.id, size: 29) }
                        } action: {
                            if selected { draft.apps.removeAll { $0.identifier == app.id } }
                            else {
                                if editing { draft.apps.removeAll() }
                                draft.apps.append(.init(name: app.displayName, identifier: app.id))
                            }
                        }.disabled(family == nil || family?.problem != nil)
                            .task(id: app.id) { await search.check(app) }
                            .help(([app.id, search.detail(app)] + (family?.versions ?? [])).joined(separator: "\n"))
                    }
                }
            }
            selectedSummary(draft.apps.count, appNames)
        }.task(id: search.attempt) {
            await search.load()
            if let owner = draft.original?.sourceApp, let app = search.applications.first(where: { $0.id == owner.identifier }) {
                await search.check(app)
            }
        }
    }

    @ViewBuilder private var regionChooser: some View {
        if let catalog = product.regions {
            let key = regionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let filtered = (catalog.common + catalog.others).filter { key.isEmpty || $0.matches(key) }
            let scope = draft.original?.routing?.application?.identifier
            let existing = Set(product.rules.filter {
                $0.kind == .region && $0.id != draft.original?.id && $0.sourceApp?.identifier == scope && $0.enabled
            }.map(\.target))
            TextField("搜索名称或代码，例如 日本 或 JP", text: $regionQuery).textFieldStyle(.roundedBorder)
            grid(empty: filtered.isEmpty) {
                ForEach(filtered) { item in
                    let selected = draft.countries.contains(item.code)
                    choice(item.name, selected, existing.contains(item.code)) {
                        SplitCode(code: item.code, size: 29)
                    } action: {
                        if selected { draft.countries.removeAll { $0 == item.code } }
                        else if editing { draft.countries = [item.code] }
                        else { draft.countries.append(item.code) }
                    }
                }
            }
            selectedSummary(draft.countries.count, areaNames)
            HStack {
                Text(catalog.date)
                Link("IP Geolocation by DB-IP", destination: URL(string: "https://db-ip.com")!)
            }.font(.caption).foregroundStyle(SplitStyle.muted)
        } else { SplitNotice(text: L("未找到地区数据，请安装完整版本。"), warning: true) }
    }

    private func selectedSummary(_ count: Int, _ names: String) -> some View {
        Text(count == 0 ? (editing ? L("选择一项") : L("可一次选择多项")) : L("已选 \(count) 项 · ") + names)
            .font(.callout).lineLimit(1).foregroundStyle(SplitStyle.muted).help(names)
    }

    private func grid(empty: Bool, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 7, content: content)
                .padding(2)
        }.frame(height: 190).overlay { if empty { Text("没有找到匹配项").foregroundStyle(SplitStyle.muted) } }
    }

    private func choice(_ name: String, _ selected: Bool, _ taken: Bool, detail: String? = nil,
                        @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        Button { error = nil; action() } label: {
            HStack(spacing: 8) {
                icon()
                VStack(alignment: .leading) {
                    Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(.caption).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 0)
                if taken { Text("已有").font(.caption) }
                else if selected { Image(systemName: "checkmark").foregroundStyle(SplitStyle.tint) }
            }.padding(.horizontal, 8).frame(height: 40)
                .background(selected ? SplitStyle.wash : SplitStyle.background, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? SplitStyle.tint : SplitStyle.separator))
                .contentShape(.rect)
        }.buttonStyle(.plain).disabled(taken).accessibilityValue(taken ? L("已有") : selected ? L("已选") : L("未选"))
    }

    private func commit() {
        do {
            let items = try draft.rows(for: product.way)
            if draft.category == .app {
                guard !saving, let snapshot = product.appCheckKey.list else { return }
                saving = true
                commitJob = Task {
                    defer { saving = false }
                    do {
                        try await product.saveApplications(items, replacing: draft.original, expected: search.checked, snapshot: snapshot)
                        saved(); dismiss()
                    } catch { self.error = RuleListEditor.message(error) }
                }
                return
            }
            if let original = draft.original { try product.editor.save(items[0], replacing: original) }
            else { try product.editor.add(items) }
            saved(); dismiss()
        } catch { self.error = RuleListEditor.message(error) }
    }
}

struct PlanEditor: View {
    @ObservedObject var product: SplitProduct
    @State private var name = ""
    let original: SplitLists.Plan?
    let rename: Bool
    @State private var copy: Bool
    @State private var way: SplitWay
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(product: SplitProduct, original: SplitLists.Plan? = nil, rename: Bool = false, copy: Bool = true, target: SplitWay? = nil) {
        self.product = product; self.original = original; self.rename = rename
        _way = State(initialValue: target ?? original?.way ?? product.way)
        _copy = State(initialValue: copy)
        let title = original?.name ?? product.planName
        _name = State(initialValue: rename ? title : copy ? String(title.prefix(26)) + L(" 副本") : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.stack.3d.up", title: rename ? L("重命名方案") : copy ? L("复制规则方案") : L("新建规则方案"))
            TextField("方案名称，例如「开发工作」", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
            if !rename {
                if original == nil { Toggle(L("复制「\(product.planName)」的规则"), isOn: $copy) }
                if product.source != .app && product.obstacle(.except) == nil {
                    Picker("未匹配的连接", selection: $way) {
                        Text("走 VPN").tag(SplitWay.except)
                        Text("直连").tag(SplitWay.only)
                    }.pickerStyle(.segmented)
                } else {
                    Label(L("未匹配时") + product.fallbackLabel, systemImage: "lock")
                }
                Text("仅当前 VPN 来源切换到新方案。复制时保留每一行的顺序和走法。").foregroundStyle(SplitStyle.muted)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(rename ? L("保存") : L("创建并选用")) {
                    do {
                        if rename, let original { try product.renamePlan(original.id, name: name) }
                        else { try product.duplicatePlan(name, way: way, empty: !copy, from: original) }
                        dismiss()
                    } catch ExternalProfileError.invalidName { error = L("请使用不重复的 1～32 字名称。") }
                    catch ExternalProfileError.limitExceeded { error = L("最多保存 16 个自建方案。") }
                    catch { self.error = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(name.isEmpty || !product.canSelectPlan)
            }
        }.frame(width: 410).padding(24)
    }
}

#endif
