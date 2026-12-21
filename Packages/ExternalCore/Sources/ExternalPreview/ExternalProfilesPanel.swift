// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore

private enum RuleSheet: Identifiable {
    case application(UUID?), batch, rename, edit(ExternalSavedRule), importing(ExternalSavedProfile)
    var id: String {
        switch self {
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
    private var input: String { profiles.batchText }
    @State private var error: String?
    @State private var transferring = false
    @FocusState private var focused: Bool

    private var draft: ExternalSavedProfile? { profiles.editor.draft }
    private var disabled: Bool {
        locked || profiles.busy || !profiles.editor.loaded || profiles.editor.mustReload || transferring
    }
    private var applicationCount: Int { draft?.rules.filter { $0.kind == .application }.count ?? 0 }
    private var filtered: [ExternalSavedRule] {
        draft?.rules.filter { ($0.kind == .application) == applications } ?? []
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("分流规则").font(.system(size: 25, weight: .bold))
                Spacer()
                profileMenu
            }
            HStack(spacing: 14) {
                Picker("规则类型", selection: $applications) {
                    Text(managed ? "IPv4 目标" : "网站与 IP").tag(false)
                    Text(applicationCount == 0 ? "应用" : "应用 \(applicationCount)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.large).fixedSize()
                    .disabled(!input.isEmpty)
                Spacer()
                Button("导入", systemImage: "square.and.arrow.down") { transfer(importing: true) }
                    .disabled(disabled || profiles.hasUnsavedChanges)
                Button("导出", systemImage: "square.and.arrow.up") { transfer(importing: false) }
                    .disabled(profiles.busy || transferring || profiles.hasUnsavedChanges || draft?.rules.isEmpty != false)
            }.buttonStyle(.borderless)
            if !locked {
                if applications {
                    HStack {
                        Text(managed ? "应用仅保存，暂不能按应用走 WireGuard。范围检查只包含 IPv4 目标。" : "按应用直连尚未开放。可以先保存应用，网站与 IP 规则仍可单独使用。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("选择应用", systemImage: "plus") { sheet = .application(nil) }
                            .disabled(disabled || profiles.hasUnsavedChanges)
                    }
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                        TextField(managed ? "输入走 WireGuard 的 IPv4 地址或网段" : "输入域名、IPv4 地址或网段", text: $profiles.batchText)
                            .textFieldStyle(.plain).focused($focused)
                            .onSubmit { addTarget() }
                            .onChange(of: input) { error = nil }
                        .onExitCommand { profiles.batchText = "" }
                        if !input.isEmpty {
                            Button { profiles.batchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除输入")
                        }
                        Button("添加", systemImage: "plus") { addTarget() }
                            .buttonStyle(.borderedProminent).disabled(input.isEmpty)
                        Button { sheet = .batch } label: { Image(systemName: "list.bullet.rectangle") }
                            .disabled(!input.isEmpty).buttonStyle(.borderless).help("批量添加").accessibilityLabel("批量添加")
                    }
                    .padding(11).background(SplitStyle.paper, in: .rect(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(focused ? SplitStyle.tint : SplitStyle.separator))
                    .disabled(disabled || profiles.editor.isDirty)
                }
            }
            if !input.isEmpty && !applications && !locked {
                Text("点击“添加”或按回车保存，按 Esc 清空。").font(.caption).foregroundStyle(.secondary)
            }
            if profiles.hasRouteUnsupportedRules {
                SplitNotice(text: "有启用的应用或域名关键字规则。请先停用这些规则，再开启分流。", warning: true)
            }
            if let error {
                SplitNotice(text: error, warning: true)
            }
            if let failure = profiles.failure { SplitNotice(text: failure, warning: true) }
            if profiles.editor.isDirty || profiles.editor.mustReload || (!profiles.editor.loaded && !profiles.busy) {
                pendingChanges
            }
            if filtered.isEmpty {
                emptyList
            } else {
                ScrollView {
                    SplitPanel {
                        ForEach(filtered) { rule in
                            if rule.id != filtered.first?.id { Divider().padding(.leading, 60) }
                            row(rule)
                        }
                    }.padding(1)
                }
            }
            HStack {
                Image(systemName: locked ? "lock" : "arrow.triangle.branch")
                Text(locked ? (managed ? "正在核对配置与规则" : "关闭分流后可以修改规则") : managed ? "计划默认直连，选中目标走 WireGuard" : "默认沿用原 VPN，选中目标直连")
                Spacer()
                if profiles.busy { ProgressView().controlSize(.small) }
                else if !profiles.hasUnsavedChanges && !filtered.isEmpty {
                    Text(applications ? "已保存 \(filtered.count) 个应用" : "\(filtered.filter(\.enabled).count) / \(filtered.count) 条已选")
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .onChange(of: applications) { error = nil }
        .onAppear { if !input.isEmpty { focused = true } }
        .onChange(of: profiles.editor.draft?.id) { error = nil }
        .onReceive(NotificationCenter.default.publisher(for: .splitFocusTarget)) { _ in
            applications = false; focused = true
        }
        .sheet(item: $sheet) { item in sheetContent(item) }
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
            Button("新建方案…") { profiles.newProfile(); if profiles.hasUnsavedChanges { sheet = .rename } }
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
            Label(draft?.name ?? (profiles.editor.workspace.profiles.isEmpty ? "日常使用" : "选择方案"),
                  systemImage: "square.stack.3d.up").lineLimit(1)
        }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 190, alignment: .trailing)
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
        VStack(spacing: 12) {
            Spacer()
            if !applications, let owl = NSImage(named: "mascot-owl") {
                Image(nsImage: owl).resizable().scaledToFit().frame(width: 90, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 22)).accessibilityHidden(true)
            } else {
                Image(systemName: applications ? "square.grid.2x2" : "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 34, weight: .medium)).foregroundStyle(SplitStyle.tint)
                    .frame(width: 78, height: 78).background(SplitStyle.tint.opacity(0.08), in: .circle)
            }
            Text(applications ? "还没有保存应用" : managed ? "添加走 WireGuard 的目标" : "让指定网站直接连接")
                .font(.system(size: 18, weight: .semibold))
            if !locked {
                Text(applications ? "选择本机安装的应用，稍后可在这里管理。" : managed ? "输入配置允许的 IPv4 地址或网段，再检查范围。" : "添加一个域名或 IP，也可以导入已有的规则文件。")
                    .foregroundStyle(.secondary)
                if !applications {
                    HStack(spacing: 8) {
                        ForEach(managed ? ["10.0.0.7", "10.0.0.0/24"] : ["example.com", "192.0.2.8", "192.0.2.0/24"], id: \.self) { value in
                            Text(value).font(.system(.caption, design: .monospaced)).padding(.horizontal, 8).padding(.vertical, 5)
                                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 6))
                        }
                    }.foregroundStyle(.secondary).accessibilityLabel("示例格式")
                }
            }
            Spacer()
        }.frame(maxWidth: .infinity).multilineTextAlignment(.center)
    }

    private func row(_ rule: ExternalSavedRule) -> some View {
        let isApp = rule.kind == .application
        let unsupported = !rule.kind.routeResolvable
        let type = switch rule.kind {
        case .ipCIDR: rule.target.hasSuffix("/32") ? "IPv4 地址" : "IPv4 网段"
        case .domain: "域名"
        case .domainSuffix: "域名后缀 · 仅根域"
        case .domainKeyword: "域名关键字 · 仅实验"
        case .application: rule.applicationIdentifier == nil ? "尚未绑定应用" : managed ? "已停用 · 暂不支持按应用走 VPN" : "已保存 · 暂不支持直连"
        }
        return HStack(spacing: 12) {
            if isApp {
                ExternalAppIcon(identifier: rule.applicationIdentifier)
            } else {
                SplitIcon(symbol: rule.kind == .ipCIDR ? "network" : "globe",
                          color: rule.kind == .ipCIDR ? .teal : SplitStyle.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.kind == .ipCIDR && rule.target.hasSuffix("/32") ? String(rule.target.dropLast(3)) : rule.target)
                    .font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .help(rule.target)
                Text(type).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 5)
            if unsupported && !rule.enabled {
                Text("仅保存").foregroundStyle(.secondary)
            } else {
                Toggle(unsupported ? "需停用" : managed ? (rule.enabled ? "走 VPN" : "直连") : (rule.enabled ? "直连" : "跟随 VPN"), isOn: Binding(get: { rule.enabled }, set: { enabled in
                    profiles.editRule(rule.id, enabled: enabled); profiles.save()
                })).toggleStyle(.switch).controlSize(.small).fixedSize()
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
                Button("移除规则", role: .destructive) { profiles.removeRule(rule.id); profiles.save() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + rule.target)
        }.padding(.horizontal, 15).padding(.vertical, 11)
            .disabled(disabled || profiles.hasUnsavedChanges)
    }

    private func move(_ rule: ExternalSavedRule, by delta: Int) {
        guard let list = draft?.rules, let start = list.firstIndex(of: rule),
              let index = filtered.firstIndex(of: rule), filtered.indices.contains(index + delta),
              let end = list.firstIndex(of: filtered[index + delta]) else { return }
        for _ in 0..<abs(end - start) { profiles.moveRule(rule.id, by: delta) }
        profiles.save()
    }

    private func addTarget() {
        guard !disabled, !input.isEmpty, !profiles.editor.isDirty else { return }
        do {
            let rule = try ExternalRuleTransfer.target(input)
            try profiles.mode.validate([rule])
            guard !contains(rule) else { throw RuleInputError.duplicate }
            let original = input
            profiles.batchText = ""
            do { try profiles.insert([rule]) }
            catch { profiles.batchText = original; throw error }
            error = nil; focused = true
        } catch { self.error = describe(error) }
    }
    private func contains(_ rule: ExternalSavedRule, excluding: UUID? = nil) -> Bool {
        draft?.rules.contains { $0.id != excluding && $0.kind == rule.kind && $0.target == rule.target } ?? false
    }
    private func describe(_ error: any Error) -> String {
        (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "文件处理失败，原方案未更改。"
    }
    private func transfer(importing: Bool) {
        guard !transferring else { return }
        transferring = true; error = nil
        Task { @MainActor in
            defer { transferring = false }
            do {
                if importing, let selected = try await ExternalRuleFiles.choose(mode: profiles.mode) { sheet = .importing(selected) }
                else if !importing, let draft { try await ExternalRuleFiles.export(draft, mode: profiles.mode) }
            } catch { self.error = describe(error) }
        }
    }

    @ViewBuilder private func sheetContent(_ item: RuleSheet) -> some View {
        switch item {
        case .application(let id):
            ExternalApplicationPicker { app in
                do {
                    guard draft?.rules.contains(where: { $0.id != id && $0.applicationIdentifier == app.signingIdentifier }) != true
                        else { throw RuleInputError.duplicate }
                    if let id {
                        profiles.bindApplication(id, app: app); profiles.save()
                    } else {
                        try profiles.insert([.init(kind: .application, target: app.displayName,
                            applicationIdentifier: app.signingIdentifier, enabled: false)])
                    }
                } catch { self.error = describe(error) }
                sheet = nil
            }
        case .batch:
            RuleEditorSheet(title: "批量添加", hint: managed ? "每行一个 IPv4 地址或对齐的网段，计划通过 WireGuard 访问。" : "每行填写一个域名、IP 或网段，也支持原有带类型的规则。", multiline: true) { text in
                let rules = try ExternalRuleTransfer.textRules(text, mode: profiles.mode)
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
                try profiles.replace(rule.id, with: edited)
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
                        Text(!rule.enabled ? "停用" : managed ? "走 VPN" : rule.kind.routeResolvable ? "直连" : "不支持")
                    }
                }.frame(height: 210)
                if incoming.hasEnabledRouteUnsupportedRules {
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
    let commit: (String) throws -> Void
    @State private var text = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            Text(hint).foregroundStyle(.secondary)
            if multiline {
                TextEditor(text: $text).font(.body.monospaced()).frame(height: 158).border(.separator)
            } else {
                TextField(hint, text: $text).textFieldStyle(.roundedBorder)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try commit(text); dismiss() }
                    catch { self.error = (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "无法保存" }
                }.keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }.frame(width: 410).padding(24).onAppear { text = initial }
    }
}
#endif
