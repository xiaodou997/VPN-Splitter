// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import AppCore
import ProviderConfiguration

private enum RuleSheet: Identifiable {
    case add, create, application(UUID?), batch, rename, edit(ExternalSavedRule), importing(ExternalSavedProfile)
    var id: String {
        switch self {
        case .add: "add"
        case .create: "create"
        case .application: "application"
        case .batch: "batch"
        case .rename: "rename"
        case .edit(let rule): rule.id.uuidString
        case .importing(let profile): profile.id.uuidString
        }
    }
}

struct ExternalProfilesPanel: View {
    @ObservedObject var profiles: ExternalProfilesModel
    var locked = false
    @State var applications = false
    @State private var sheet: RuleSheet?
    private var managed: Bool { profiles.mode == .wireGuard }
    var metadata: WGMetadata?
    @State private var query = ""
    @State private var searching = false
    @State private var scope = false
    @State private var error: String?
    @State private var transferring = false
    @State private var removing: ExternalSavedRule?
    @FocusState private var focused: Bool
    @Environment(\.splitCompact) private var compact

    private var appTrial: Bool { !managed && ApplicationSplit.available }
    private var chromeOnly: Bool {
        draft?.enabledRules.count == 1 && draft?.enabledRules.first?.applicationIdentifier == "com.google.Chrome"
    }
    private var input: String { profiles.batchText }
    private var draft: ExternalSavedProfile? { profiles.editor.draft }
    private var disabled: Bool {
        locked || profiles.busy || !profiles.editor.loaded || profiles.editor.mustReload || transferring
    }
    private var all: [ExternalSavedRule] {
        draft?.rules.filter { ($0.kind == .application) == applications } ?? []
    }
    private var filtered: [ExternalSavedRule] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? all : all.filter { $0.target.localizedCaseInsensitiveContains(key) }
    }
    private var profileName: String { draft?.name ?? "日常使用" }
    private var addTitle: String { applications ? "选择应用" : "添加规则" }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 17) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("分流规则").font(.system(size: 28, weight: .bold))
                    Spacer()
                    profileMenu
                    options
                }
                Group {
                    if appTrial {
                        Text("应用直连验证 · 仅选中应用的新 IPv4 连接尝试直连。其他连接跟随系统。")
                    } else if managed {
                        Text("开启后，选中的 IP \(Text("走 VPN").foregroundStyle(SplitStyle.tint).bold())，其他地址直接连接。")
                    } else {
                        Text("开启后，选中的网站和 IP \(Text("直接连接").foregroundStyle(SplitStyle.tint).bold())，其他流量继续走原 VPN。")
                    }
                }.font(.system(size: 14)).foregroundStyle(SplitStyle.muted)
            }.padding(.bottom, compact ? 6 : 13)
            HStack(spacing: 18) {
                HStack(spacing: 0) {
                    tabButton(false, managed ? "IP 地址" : "网站与 IP", "globe")
                    tabButton(true, "应用", "square.grid.2x2")
                }.padding(3).background(SplitStyle.separator, in: .rect(cornerRadius: 11))
                    .disabled(!input.isEmpty)
                Spacer()
                Button {
                    searching.toggle(); query = ""; focused = searching
                } label: { Image(systemName: "magnifyingglass").font(.system(size: 17)) }
                    .buttonStyle(.plain).foregroundStyle(SplitStyle.muted).accessibilityLabel("搜索列表")
                Button(addTitle, systemImage: "plus") { startAdding() }
                    .buttonStyle(SplitPrimaryStyle()).disabled(disabled || profiles.hasUnsavedChanges)
            }
            if searching {
                HStack {
                    TextField("搜索当前列表", text: $query).textFieldStyle(.roundedBorder).focused($focused)
                        .onExitCommand { clearSearch() }
                    Button("取消") { clearSearch() }.buttonStyle(.borderless)
                }
            }
            if appTrial {
                if applications && !locked && !chromeOnly {
                    HStack(spacing: 12) {
                        Image(systemName: "globe").font(.title2).foregroundStyle(SplitStyle.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("先用浏览器试一下").fontWeight(.semibold)
                            Text("仅 Chrome 直连，保留当前方案。").font(.caption).foregroundStyle(SplitStyle.muted)
                        }
                        Spacer()
                        if transferring { ProgressView().controlSize(.small) }
                        Button("新建 Chrome 试用方案") { createBrowserTrial() }
                            .disabled(disabled || profiles.hasUnsavedChanges)
                    }.padding(12).background(SplitStyle.wash, in: .rect(cornerRadius: 12))
                }
                if draft?.enabledRules.contains(where: { $0.kind != .application }) == true {
                    SplitNotice(text: "请先停用网站、IP 和关键字规则，或新建一套应用方案。", warning: true)
                } else if !locked && draft?.enabledRules.contains(where: { $0.applicationIdentifier == "com.google.Chrome" }) == true {
                    SplitNotice(text: "Chrome 规则包含已验证的内置助手。仅新建的 IPv4 连接会尝试直连，更新 Chrome 后请重新开启应用直连。")
                } else if !locked && (!applications || !all.isEmpty) {
                    SplitNotice(text: applications ? "开启后，已启用应用的新 IPv4 连接会尝试直连。第三方 VPN 的保护策略可能阻止直连。" : "此构建只验证按应用直连。这里可以编辑地址规则。")
                }
            } else if profiles.hasRouteUnsupportedRules {
                SplitNotice(text: "这套方案含有不能执行的应用或关键字规则。请先停用这些规则。", warning: true)
            } else if applications {
                SplitNotice(text: "可以先保存常用应用。按应用分流暂未开放。")
            }
            if let issue = error ?? profiles.failure {
                SplitNotice(text: issue, warning: true)
            }
            if profiles.editor.isDirty || profiles.editor.mustReload || (!profiles.editor.loaded && !profiles.busy) {
                pendingChanges
            }
            if filtered.isEmpty {
                emptyList
            } else {
                ScrollView {
                    SplitPanel {
                        ForEach(filtered) { rule in
                            if rule.id != filtered.first?.id { Divider().padding(.leading, 68) }
                            row(rule)
                        }
                    }.padding(1)
                }
            }
            HStack(spacing: 7) {
                Image(systemName: locked ? "lock" : applications ? "square.grid.2x2" : "list.bullet")
                if profiles.busy { ProgressView().controlSize(.small) }
                else if locked { Text("操作结束后才能修改规则") }
                else if profiles.hasUnsavedChanges { Text("尚未保存") }
                else {
                    Text(applications ? "已保存 \(all.count) 个应用" : "已选 \(all.filter(\.enabled).count) / \(all.count) 条规则")
                }
                Spacer()
                Button { scope = true } label: {
                    HStack { Text("仅 IPv4"); Image(systemName: "info.circle") }
                }.buttonStyle(.plain).accessibilityLabel("了解分流范围")
            }.font(.system(size: 13)).foregroundStyle(SplitStyle.muted)
        }
        .onReceive(NotificationCenter.default.publisher(for: .splitShowApplications)) { _ in
            guard sheet == nil else { return }
            applications = true
        }
        .onChange(of: applications) { clearSearch() }
        .onChange(of: locked) { _, value in
            if value { sheet = nil; removing = nil }
        }
        .onChange(of: profiles.editor.draft?.id) { clearSearch(); error = nil }
        .onReceive(NotificationCenter.default.publisher(for: .splitFocusTarget)) { _ in
            guard !disabled, sheet == nil else { return }
            applications = appTrial; clearSearch()
            if appTrial {
                if all.isEmpty && !profiles.hasUnsavedChanges { sheet = .application(nil) }
                else { error = "请打开要直连的应用开关，再点击「开启应用直连」。" }
                return
            }
            if !profiles.hasUnsavedChanges {
                if all.isEmpty { sheet = .add }
                else { error = "请打开至少一条规则的开关，再点击左侧主按钮。" }
            }
        }
        .sheet(item: $sheet) { item in sheetContent(item) }
        .sheet(isPresented: $scope) { SplitScope(managed: managed) }
        .alert("移除这条规则？", isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                guard !disabled, !profiles.hasUnsavedChanges else { return }
                profiles.removeRule(item.id); profiles.save()
            }
        } message: { item in Text(item.target) }
    }

    private func tabButton(_ apps: Bool, _ title: String, _ symbol: String) -> some View {
        let selected = apps == applications
        return Button {
            applications = apps; error = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(selected ? SplitStyle.tint : SplitStyle.muted)
                Text(title).fontWeight(.medium)
            }.padding(.horizontal, 13).frame(minWidth: compact ? 70 : 86, minHeight: 31)
                .foregroundStyle(selected ? SplitStyle.ink : SplitStyle.muted)
                .background(selected ? SplitStyle.paper : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func createBrowserTrial() {
        guard appTrial, !disabled, !profiles.hasUnsavedChanges else { return }
        let change = profiles.changeID
        transferring = true
        error = nil
        Task { @MainActor in
            defer { transferring = false }
            do {
                let apps = try await ExternalApplicationCatalog.shared.scan(verifying: ["com.google.Chrome"])
                let rule = try ApplicationSelection.chromeRule(in: apps)
                guard !locked, !profiles.busy, change == profiles.changeID, !profiles.hasUnsavedChanges else {
                    throw ApplicationSplitFailure.changed
                }
                if let saved = profiles.editor.workspace.profiles.first(where: {
                    $0.name.hasPrefix("Chrome 直连") && $0.rules.count == 1 &&
                        $0.rules.first?.applicationIdentifier == rule.applicationIdentifier &&
                        $0.rules.first?.target == rule.target && $0.rules.first?.enabled == true
                }) {
                    profiles.select(saved.id)
                } else {
                    try profiles.insert([rule], asNew: "Chrome 直连")
                }
                applications = true
                clearSearch()
            } catch {
                self.error = (error as? ApplicationSplitFailure)?.message ?? describe(error)
            }
        }
    }

    private func startAdding() {
        clearSearch(); error = nil
        sheet = applications ? .application(nil) : .add
    }
    private func clearSearch() { searching = false; query = "" }

    private var options: some View {
        Menu {
            Button("批量添加…", systemImage: "list.bullet.rectangle") { applications = false; sheet = .batch }
                .disabled(disabled || profiles.hasUnsavedChanges)
            Button("导入规则…", systemImage: "square.and.arrow.down") { transfer(importing: true) }
                .disabled(disabled || profiles.hasUnsavedChanges)
            Button("导出方案…", systemImage: "square.and.arrow.up") { transfer(importing: false) }
                .disabled(profiles.busy || transferring || profiles.hasUnsavedChanges || draft?.rules.isEmpty != false)
        } label: {
            Image(systemName: "ellipsis").frame(width: 32, height: 32).background(SplitStyle.paper, in: .rect(cornerRadius: 10))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 32, height: 32)
            .background(SplitStyle.paper, in: .rect(cornerRadius: 10)).accessibilityLabel("规则选项")
    }

    private var profileMenu: some View {
        Menu {
            ForEach(profiles.editor.workspace.profiles) { item in
                Button { profiles.select(item.id) } label: {
                    if item.id == draft?.id { Label(item.name, systemImage: "checkmark") }
                    else { Text(item.name) }
                }
            }
            Divider()
            Button("新建方案…") { sheet = .create }
                .disabled(profiles.editor.workspace.profiles.count >= 16 || profiles.hasUnsavedChanges)
            if draft != nil {
                Button("重命名…") { sheet = .rename }.disabled(!input.isEmpty || profiles.editor.mustReload)
                Button("复制为新方案") { profiles.duplicate(); if profiles.hasUnsavedChanges { profiles.save() } }
                    .disabled(profiles.hasUnsavedChanges || profiles.editor.workspace.profiles.count >= 16)
                Button("删除方案…", role: .destructive) { profiles.deleteSelected() }
                    .disabled(profiles.hasUnsavedChanges)
            }
            Divider()
            Button("重新载入") { profiles.reload() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.3.layers.3d")
                Text(draft?.name ?? (profiles.editor.workspace.profiles.isEmpty ? "日常使用" : "选择方案"))
                    .lineLimit(1).truncationMode(.middle)
            }.padding(.horizontal, 12).frame(height: 36)
                .background(SplitStyle.paper, in: .rect(cornerRadius: 10))
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
            .frame(idealWidth: 120, maxWidth: 155, alignment: .trailing).fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 12).frame(height: 36)
            .background(SplitStyle.paper, in: .rect(cornerRadius: 10))
            .disabled(locked || profiles.busy || transferring)
    }

    private var pendingChanges: some View {
        HStack {
            Text(profiles.editor.mustReload ? "磁盘版本已变化" : profiles.hasUnsavedChanges ? "修改尚未保存" : "方案未载入")
            Spacer()
            if profiles.canSave {
                Button("保存") { profiles.save() }
                Button("放弃修改") { profiles.discard() }
            } else { Button("重新载入") { profiles.reload() } }
        }.disabled(locked || profiles.busy)
    }

    private var emptyList: some View {
        VStack(spacing: 11) {
            Spacer()
            SplitMascot(size: 82)
            Text(!query.isEmpty ? "没有找到匹配项" : applications ? "还没有保存应用" : "还没有分流规则")
                .font(.system(size: 17, weight: .semibold))
            if searching { Button("清除搜索") { clearSearch() } }
            else if !locked {
                Text(applications ? "选择常用应用，稍后可在这里管理。" : managed ? "添加需要通过 VPN 访问的 IP 地址。" : "添加你想绕过 VPN 直接访问的网站或 IP。")
                    .foregroundStyle(SplitStyle.muted)
                Button(applications ? "选择应用" : "添加第一条规则", systemImage: "plus") { startAdding() }
                    .disabled(disabled || profiles.hasUnsavedChanges).controlSize(.large)
            }
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity).multilineTextAlignment(.center)
    }

    private func row(_ rule: ExternalSavedRule) -> some View {
        let isApp = rule.kind == .application
        let unsupported = !rule.kind.routeResolvable && !(appTrial && isApp && rule.applicationIdentifier != nil)
        let type = switch rule.kind {
        case .ipCIDR: rule.target.hasSuffix("/32") ? "IP 地址" : "IP 网段"
        case .domain: "网站"
        case .domainSuffix: "域名后缀 · 仅根域"
        case .domainKeyword: "域名关键字 · 仅实验"
        case .application: rule.applicationIdentifier == nil ? "尚未绑定应用" : ""
        }
        return HStack(spacing: 12) {
            if isApp {
                ExternalAppIcon(identifier: rule.applicationIdentifier)
            } else {
                if rule.kind == .ipCIDR {
                    if rule.target.hasSuffix("/32") { SplitIcon(symbol: "server.rack", color: .teal) }
                    else { SplitIcon(symbol: "point.3.connected.trianglepath.dotted", color: SplitStyle.mint) }
                } else {
                    switch rule.target.split(separator: ".").first {
                    case "music": SplitIcon(symbol: "music.note", color: .pink)
                    case "drive", "cloud": SplitIcon(symbol: "cloud", color: .blue)
                    case "docs": SplitIcon(symbol: "doc.text")
                    default: SplitIcon(symbol: "globe")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.kind == .ipCIDR && rule.target.hasSuffix("/32") ? String(rule.target.dropLast(3)) : rule.target)
                    .font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .help(rule.target)
                if !type.isEmpty { Text(type).font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted) }
            }
            Spacer(minLength: 5)
            if unsupported && !rule.enabled {
                Text("仅保存").foregroundStyle(.secondary)
            } else {
                Toggle(unsupported ? "需停用" : managed ? (rule.enabled ? "走 VPN" : "直接连接") : (rule.enabled ? "直接连接" : "跟随原 VPN"), isOn: Binding(get: { rule.enabled }, set: { enabled in
                    do {
                        if enabled { try checkRange([rule.target]) }
                        error = nil
                        profiles.editRule(rule.id, enabled: enabled); profiles.save()
                    } catch { self.error = describe(error) }
                })).toggleStyle(SplitSwitchStyle()).fixedSize()
                    .foregroundStyle(rule.enabled ? SplitStyle.tint : Color.secondary)
                    .accessibilityLabel(rule.target + (managed ? " 走 WireGuard" : " 直连"))
            }
            Menu {
                Button(isApp ? "重新选择应用…" : "编辑…") {
                    sheet = isApp ? .application(rule.id) : .edit(rule)
                }
                if let identifier = rule.applicationIdentifier { Text(identifier) }
                Button("上移一位") { move(rule, by: -1) }
                    .disabled(filtered.first?.id == rule.id)
                Button("下移一位") { move(rule, by: 1) }
                    .disabled(filtered.last?.id == rule.id)
                Button("移除规则", role: .destructive) { removing = rule }
            } label: { Image(systemName: "ellipsis").frame(width: 23, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + rule.target)
        }.padding(.horizontal, 17).frame(minHeight: compact ? 63 : 74)
            .disabled(disabled || profiles.hasUnsavedChanges)
    }

    private func move(_ rule: ExternalSavedRule, by delta: Int) {
        guard let list = draft?.rules, let start = list.firstIndex(of: rule),
              let index = filtered.firstIndex(of: rule), filtered.indices.contains(index + delta),
              let end = list.firstIndex(of: filtered[index + delta]) else { return }
        for _ in 0..<abs(end - start) { profiles.moveRule(rule.id, by: delta) }
        profiles.save()
    }

    private func checkRange(_ targets: [String]) throws {
        guard managed, !targets.isEmpty else { return }
        guard let metadata else { throw ExternalProfileError.wireGuardRules }
        _ = try ManagedWireGuardInput.reviewDraft(metadata, targets: targets.joined(separator: "\n"))
    }
    private func contains(_ rule: ExternalSavedRule, excluding: UUID? = nil) -> Bool {
        draft?.rules.contains { $0.id != excluding && $0.kind == rule.kind && $0.target == rule.target } ?? false
    }
    private func describe(_ error: any Error) -> String {
        (error as? ManagedWireGuardInputError)?.consumerMessage ?? (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "文件处理失败，原方案未更改。"
    }
    private func transfer(importing: Bool) {
        guard !transferring else { return }
        transferring = true; error = nil
        Task { @MainActor in
            defer { transferring = false }
            do {
                if importing, let selected = try await ExternalRuleFiles.choose(mode: profiles.mode) {
                    try checkRange(selected.enabledRules.map(\.target))
                    sheet = .importing(selected)
                }
                else if !importing, let draft { try await ExternalRuleFiles.export(draft, mode: profiles.mode) }
            } catch { self.error = describe(error) }
        }
    }

    @ViewBuilder private func sheetContent(_ item: RuleSheet) -> some View {
        switch item {
        case .add:
            RuleEditorSheet(title: "添加规则", hint: managed ? "IP 地址或网段" : "网站、IP 地址或网段",
                            detail: managed ? "走 VPN" : "直接连接", profile: profileName) { text in
                let rule = try ExternalRuleTransfer.target(text)
                try profiles.mode.validate([rule])
                guard !contains(rule) else { throw RuleInputError.duplicate }
                try checkRange([rule.target])
                try profiles.insert([rule])
            }
        case .application(let id):
            let identities = Set((draft?.rules ?? []).filter { $0.id != id }.compactMap(\.applicationIdentifier))
            ExternalApplicationPicker(choices: ApplicationChoices(saved: identities, single: id != nil)) { apps in
                guard !disabled, !profiles.hasUnsavedChanges else { throw ExternalProfileError.busy }
                if let id, let app = apps.first {
                    profiles.bindApplication(id, app: app); profiles.save()
                } else {
                    try profiles.insert(ApplicationChoices.additions(apps, existing: draft?.rules ?? []))
                }
            }
        case .batch:
            RuleEditorSheet(title: "批量添加", hint: managed ? "每行一个 IPv4 地址或对齐的网段，计划通过 WireGuard 访问。" : "每行填写一个域名、IP 或网段，也支持原有带类型的规则。", multiline: true) { text in
                let rules = try ExternalRuleTransfer.textRules(text, mode: profiles.mode)
                try checkRange(rules.filter(\.enabled).map(\.target))
                try profiles.insert(rules)
            }
        case .edit(let rule):
            RuleEditorSheet(title: "编辑规则", hint: rule.kind.displayName, initial: rule.target) { text in
                var edited: ExternalSavedRule
                if rule.kind == .ipCIDR || rule.kind == .domain {
                    edited = try ExternalRuleTransfer.target(text)
                } else { edited = try ExternalSavedRule(kind: rule.kind, target: text).validated() }
                guard !contains(edited, excluding: rule.id) else { throw RuleInputError.duplicate }
                edited.enabled = rule.enabled
                try profiles.mode.validate([edited])
                if edited.enabled { try checkRange([edited.target]) }
                try profiles.replace(rule.id, with: edited)
            }
        case .create:
            RuleEditorSheet(title: "新建方案", hint: "方案名称") { title in
                let validated = try ExternalSavedProfile(name: title).validated()
                try profiles.insert([], asNew: validated.name)
            }
        case .rename:
            RuleEditorSheet(title: "方案名称", hint: "使用便于识别的名字", initial: draft?.name ?? "") { title in
                _ = try ExternalSavedProfile(name: title).validated()
                profiles.editName(title); profiles.save()
            }
        case .importing(let incoming):
            VStack(alignment: .leading, spacing: 16) {
                Text(managed ? "导入为 WireGuard 方案" : "导入为直连方案").font(.title2.bold())
                Text("\(incoming.name) · 共 \(incoming.rules.count) 条，启用 \(incoming.enabledRules.count) 条")
                List(incoming.rules) { rule in
                    HStack {
                        Text(rule.kind.displayName).foregroundStyle(.secondary)
                        Text(rule.target).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(!rule.enabled ? "停用" : managed ? "走 VPN" : (appTrial ? rule.kind == .application : rule.kind.routeResolvable) ? "直连" : "不支持")
                    }
                }.frame(height: 210)
                if appTrial {
                    Text("仅支持已绑定的应用，其他启用项会阻止启动。")
                } else if incoming.hasEnabledRouteUnsupportedRules {
                    SplitNotice(text: "包含暂不支持的应用或域名关键字规则。导入后需停用这些规则才能开启。", warning: true)
                }
                Text("保留原方案，不会自动开启分流。").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { sheet = nil }.keyboardShortcut(.cancelAction)
                    Button("导入") {
                        do {
                            try profiles.insert(incoming.rules, asNew: incoming.name)
                            applications = incoming.rules.allSatisfy { $0.kind == .application }
                        } catch { self.error = describe(error) }
                        sheet = nil
                    }.buttonStyle(.borderedProminent)
                }
            }.frame(width: 430).padding(24)
        }
    }
}

private struct RuleEditorSheet: View {
    let title: String
    let hint: String
    var initial = ""
    var multiline = false
    var detail: String?
    var profile = ""
    let commit: (String) throws -> Void
    @State private var text = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: multiline ? "list.bullet" : "square.and.pencil", title: title)
            Text(hint).foregroundStyle(.secondary)
            if multiline {
                TextEditor(text: $text).font(.body.monospaced()).frame(height: 158).border(.separator)
            } else {
                TextField(hint, text: $text).textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if let detail {
                SplitPanel {
                    SplitFact(title: "连接方式", value: detail)
                    Divider()
                    SplitFact(title: "保存到", value: profile)
                }
                SplitNotice(text: detail == "走 VPN" ? "只可添加配置允许的 IPv4 地址或网段。" : "网站只匹配填写的域名。共用同一 IP 的网站也可能直连。")
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try commit(text); dismiss() }
                    catch { self.error = (error as? ManagedWireGuardInputError)?.consumerMessage ?? (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "无法保存" }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }.frame(width: 410).padding(24).onAppear { text = initial }
    }
}
#endif
