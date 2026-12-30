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

extension ExternalSavedRule {
    var isCommandLine: Bool {
        kind == .application && (target.hasSuffix("（命令行）") || ["ssh", "git", "rsync", "curl", "scp"].contains(target))
    }

    var displayTarget: String {
        let value: String
        switch kind {
        case .ipCIDR where target.hasSuffix("/32"): value = String(target.dropLast(3))
        case .ipCIDR6 where target.hasSuffix("/128"): value = String(target.dropLast(4))
        case .application: value = sourceApp?.label ?? text
        default: value = text
        }
        return (routing?.application.map { $0.name + " → " } ?? "") + value
    }
}

struct RuleBadge: View {
    let rule: ExternalSavedRule
    var size: CGFloat = 33
    var body: some View {
        switch SplitKind(rule.kind) {
        case .application:
            if rule.isCommandLine {
                SplitIcon(symbol: "terminal", color: SplitStyle.ink, size: size)
            } else { ExternalAppIcon(identifier: rule.applicationIdentifier, size: size) }
        case .region: SplitIcon(symbol: "mappin.and.ellipse", color: SplitStyle.mint, size: size)
        case .site: SplitIcon(symbol: "globe", size: size)
        case .address: SplitIcon(symbol: "point.3.connected.trianglepath.dotted", color: SplitStyle.network, size: size)
        }
    }
}

struct OrderedRuleRow: View {
    let rule: ExternalSavedRule
    let index: Int
    let way: SplitWay
    let status: RuleRowStatus
    let canMove: Bool
    let count: Int
    var hits: Int?
    var selected: Bool?
    let layout: ForkLayout
    let height: CGFloat
    var running: Bool
    @Binding var highlight: RulePath?
    let toggle: (Bool) -> Void
    let edit: () -> Void
    let remove: () -> Void
    let change: (RulePath) -> Void
    let move: (Int) -> Void
    let test: () -> Void
    @State private var hovering = false
    @State private var hoveringMenu = false
    @GestureState private var offset: CGFloat = 0

    private var title: String { rule.displayTarget }
    private var path: RulePath { rule.path(way) }
    private var detail: String {
        if !rule.enabled { return L("已停用") }
        if rule.routing?.application != nil { return L("仅此应用") }
        if rule.isCommandLine { return L("命令行工具") }
        if rule.kind == .region { return L("国家和地区") }
        if rule.kind == .domain || rule.kind == .domainSuffix { return L("域名") }
        return SplitKind(rule.kind) == .address ? L("IP 或网段") : SplitKind(rule.kind).name
    }
    var body: some View {
        HStack(spacing: ForkLayout.gap) {
            leading
            nodes
            actions.frame(width: layout.trailing, alignment: .trailing)
        }.frame(height: height).contentShape(.rect)
            .background((hovering || selected == true) ? path.color.opacity(0.09) : .clear, in: .rect(cornerRadius: 10))
            .overlay(alignment: .bottom) { if index + 1 < count { SplitLine().opacity(0.8) } }
            .contextMenu { if selected == nil { commands } }
            .onHover { over in
                hovering = over
                if over { highlight = path } else if highlight == path { highlight = nil }
            }
    }

    @ViewBuilder private var leading: some View {
        if canMove { info.draggable(rule.id.uuidString) { Text(title).padding(10).background(SplitStyle.paper) } }
        else { info }
    }

    private var info: some View {
        HStack(spacing: 12) {
            if let selected {
                Toggle(L("选择 ") + title, isOn: Binding(get: { selected }, set: { _ in edit() }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            Group {
                if hovering && canMove { Image(systemName: "line.3.horizontal") }
                else { Text(String(format: "%02d", index + 1)).monospacedDigit() }
            }.font(.system(size: 12.5)).frame(width: 26).foregroundStyle(SplitStyle.muted)
                .help(canMove ? L("拖到其他规则上可调整优先级") : L("原始序号"))
                .accessibilityLabel(L("优先级 \(index + 1)"))
            Button(action: edit) {
                HStack(spacing: 12) {
                    RuleBadge(rule: rule)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 11) { name; subtitle }.fixedSize()
                        VStack(alignment: .leading, spacing: 2) { name; subtitle }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(.rect)
            }.buttonStyle(.plain).opacity(rule.enabled ? 1 : 0.65).help(title + " · " + detail + (status.text.isEmpty ? "" : " · " + status.text))
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if selected == nil {
                if hovering || !rule.enabled {
                    Toggle(isOn: Binding(get: { rule.enabled }, set: { toggle($0) })) { EmptyView() }
                        .toggleStyle(SplitSwitchStyle()).accessibilityLabel(title)
                }
                if !status.text.isEmpty && status.text != detail {
                    Text(status.text).font(.callout).lineLimit(2).multilineTextAlignment(.trailing)
                        .foregroundStyle(statusColor).help(status.text)
                }
                if let hits, rule.enabled {
                    Text(L("\(hits) 次")).font(.callout.monospacedDigit()).foregroundStyle(SplitStyle.muted).fixedSize()
                        .help("本次有序代理中首个目标命中此行的新连接数，包含交回系统的连接。")
                }
                Menu { commands } label: {
                    Image(systemName: "ellipsis").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(hoveringMenu ? SplitStyle.tint : SplitStyle.muted)
                        .frame(width: 44, height: 44)
                        .background(hoveringMenu ? SplitStyle.tint.opacity(0.12) : .clear, in: .rect(cornerRadius: 10))
                        .contentShape(.rect)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .onHover { hoveringMenu = $0 }
                    .accessibilityLabel(L("管理 ") + title)
            }
        }.padding(.trailing, 6)
    }

    private var name: some View {
        Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(status.tone == .invalid ? Color.red : SplitStyle.ink)
    }
    private var subtitle: some View {
        Text(detail).font(.system(size: 12.5)).lineLimit(1)
            .foregroundStyle(SplitStyle.muted)
    }
    private var statusColor: Color {
        switch status.tone {
        case .invalid: .red
        case .attention: SplitStyle.amber
        case .good: SplitStyle.mint
        case .quiet: SplitStyle.muted
        }
    }

    @ViewBuilder private var commands: some View {
        Button("编辑规则…", action: edit)
        Button("用这条规则测试…", action: test).disabled(!rule.enabled)
        Button(rule.enabled ? L("停用") : L("启用")) { toggle(!rule.enabled) }
        Divider()
        ForEach([RulePath.vpn, .direct], id: \.self) { candidate in
            Button { change(candidate) } label: {
                if candidate == path { Label(candidate.name, systemImage: "checkmark") } else { Text(candidate.name) }
            }.disabled(candidate == path)
        }
        Divider()
        Button("移到最前") { move(-index) }.disabled(!canMove || index == 0)
        Button("上移") { move(-1) }.disabled(!canMove || index == 0)
        Button("下移") { move(1) }.disabled(!canMove || index + 1 == count)
        Button("移到最后") { move(count - 1 - index) }.disabled(!canMove || index + 1 == count)
        Divider()
        Button("移除", role: .destructive, action: remove)
    }

    private var nodes: some View {
        let other: RulePath = path == .vpn ? .direct : .vpn
        let distance = layout.x(other) - layout.x(path)
        return ZStack {
            if hovering && selected == nil {
                Button { change(other) } label: {
                    Image(systemName: "plus").font(.caption.bold()).frame(width: 21, height: 21)
                        .foregroundStyle(other.color).background(SplitStyle.paper, in: .circle)
                        .overlay(Circle().strokeBorder(other.color))
                }.buttonStyle(.plain).offset(x: distance / 2).accessibilityLabel(other.name)
            }
            let travel = distance * min(1, max(0, offset / distance))
            ForkMark(path: path, enabled: rule.enabled, running: running)
                .contentShape(.circle)
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($offset) { value, state, _ in state = value.translation.width }
                    .onEnded { value in
                        if value.translation.width / distance > 0.5 { change(other) }
                    })
                .simultaneousGesture(TapGesture().onEnded { edit() })
                .accessibilityAddTraits(.isButton).accessibilityAction { edit() }
                .accessibilityAction(named: Text(other.name)) { change(other) }
                .help(L("横向拖动可改走法，点按可编辑"))
                .offset(x: -distance / 2 + travel)
        }.frame(width: layout.width, height: height).allowsHitTesting(selected == nil)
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
    @State private var confirmApplications = false
    private let applicationQuery: String
    private var confirmation: [String] {
        guard draft.category == .app else { return [] }
        let families = draft.apps.compactMap { search.checked[$0.identifier] }
        var messages = [String]()
        let versions = families.filter(\.multiple).flatMap(\.versions)
        if !versions.isEmpty {
            messages.append(versions.joined(separator: L("、")) + L("\n以后只纳入同一开发者、同一标识且通过验签的版本。"))
        }
        let local = families.filter { $0.first.identity == .localBuild }
        if !local.isEmpty {
            let names = local.map { $0.versions[0] + " · " + $0.first.id }
            messages.append(names.joined(separator: "\n") + L("\n无法确认开发者。包内资源可能未经验证。代理仅匹配当前主程序及其相同副本。更新后需重新确认。"))
        }
        let changed = families.filter { $0.first.identity == .changedResources }
        if !changed.isEmpty {
            let names = changed.map { $0.versions[0] + " · " + $0.first.id }
            messages.append(names.joined(separator: "\n") + L("\n应用包的资源未通过验证，文件可能被改动。仅在信任来源时继续。代理仅匹配当前主程序及其相同副本。"))
        }
        if !local.isEmpty || !changed.isEmpty {
            messages.append(L("使用配置文件且默认直连时，如果只选了应用，macOS 也可能把该应用启动的工具送入 VPN。"))
        }
        let unsigned = families.filter { $0.first.identity == .unsigned }.map { $0.first.displayName }
        if !unsigned.isEmpty {
            messages.append(unsigned.joined(separator: L("、")) + L("\n主程序没有签名，无法识别连接来源。这些规则将停用保存，不参与分流。"))
        }
        return messages
    }
    private var hasLocal: Bool {
        draft.category == .app && draft.apps.contains { owner in
            guard let family = search.checked[owner.identifier] else { return false }
            return family.first.identity != .developer
        }
    }
    private var checked: Bool {
        draft.category != .app || draft.apps.allSatisfy { owner in
            guard let family = search.checked[owner.identifier] else { return false }
            return family.problem == nil && family.builds.contains { $0.displayName == owner.name }
        }
    }
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(product: SplitProduct, original: ExternalSavedRule?, kind: SplitKind, suggestion: RuleDraft? = nil, applicationQuery: String = "", saved: @escaping () -> Void) {
        self.product = product; self.saved = saved
        self.applicationQuery = applicationQuery
        _draft = State(initialValue: suggestion ?? RuleDraft(original: original, kind: kind, way: product.way))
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
            VStack(spacing: 0) {
                Text("连接方式").font(.headline)
                ForkLines(layout: .init(width: 475, diameter: 30), branch: true, running: true, highlight: draft.path)
                    .frame(height: 20)
                HStack(spacing: 10) {
                    ForEach([RulePath.vpn, .direct], id: \.self) { path in
                        let selected = draft.path == path
                        Button { draft.path = path } label: {
                            Label(path.name, systemImage: path.symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .foregroundStyle(selected ? path.color : SplitStyle.muted)
                                .background(selected ? path.color.opacity(0.1) : SplitStyle.paper, in: .rect(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? path.color : SplitStyle.separator))
                                .contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Text(editing ? L("保存后保留原位置") : L("新规则加到末尾，可拖动调整"))
                    .foregroundStyle(SplitStyle.muted).font(.callout)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? L("正在核验…") : L("保存")) {
                    if confirmation.isEmpty { commit() } else { confirmApplications = true }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                    .disabled(!product.editable || draft.empty || !checked)
            }
        }.frame(width: 475).padding(24).background(SplitStyle.paper)
            .disabled(saving)
            .onDisappear { commitJob?.cancel() }
            .alert(hasLocal ? L("确认这些应用的使用范围？") : L("一起处理这些应用的所有版本？"), isPresented: $confirmApplications) {
                Button("取消", role: .cancel) {}
                Button(hasLocal ? L("确认并保存") : L("使用所有版本并保存")) { commit(confirmedLocal: hasLocal) }
            } message: {
                Text(confirmation.joined(separator: "\n\n"))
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
            if search.query.isEmpty { search.query = applicationQuery }
            await search.load()
            if !editing, !applicationQuery.isEmpty, draft.apps.isEmpty {
                let matches = search.results.filter { $0.displayName.caseInsensitiveCompare(applicationQuery) == .orderedSame }
                if matches.count == 1, let match = matches.first {
                    await search.check(match)
                    if !Task.isCancelled, search.query == applicationQuery, draft.apps.isEmpty,
                       let family = search.checked[match.id], family.problem == nil,
                       !product.rules.contains(where: { $0.kind == .application && $0.applicationIdentifier == match.id }) {
                        draft.apps = [.init(name: match.displayName, identifier: match.id)]
                    }
                }
            }
            for owner in draft.apps {
                if let app = search.applications.first(where: { $0.id == owner.identifier }) { await search.check(app) }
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

    private func commit(confirmedLocal: Bool = false) {
        do {
            let items = try draft.rows(for: product.way)
            if draft.category == .app {
                guard !saving, let snapshot = product.appCheckKey.list else { return }
                saving = true
                commitJob = Task {
                    defer { saving = false }
                    do {
                        try await product.saveApplications(items, replacing: draft.original, expected: search.checked, snapshot: snapshot,
                                                           confirmedLocal: confirmedLocal)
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
