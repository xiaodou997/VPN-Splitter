// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import SwiftUI
import ExternalCore
import ProviderConfiguration

/// The one window of the product: a switch, what it does now, and one list.
struct SplitHome: View {
    private enum Sheet: Identifiable {
        case applications(UUID?), targets, edit(ExternalSavedRule), create, rename, importing(ExternalSavedProfile)
        case connect(URL?, SplitRuleMode?), account(ProfileDraft, connects: Bool), connections, question, help, scope, removal
        var id: String {
            switch self {
            case .applications(let id): "applications" + (id?.uuidString ?? "")
            case .targets: "targets"
            case .edit(let rule): rule.id.uuidString
            case .create: "create"
            case .rename: "rename"
            case .importing(let list): list.id.uuidString
            case .connect: "connect"
            case .account(let draft, _): "account" + draft.id.uuidString
            case .connections: "connections"
            case .question: "question"
            case .help: "help"
            case .scope: "scope"
            case .removal: "removal"
            }
        }
    }

    @ObservedObject var product: SplitProduct
    @ObservedObject var preferences: ConsumerPreferences
    @Environment(\.openSettings) private var openSettings
    @AppStorage("splitSettingsTab") private var settingsTab = SplitSettingsTab.general.rawValue
    @State private var sheet: Sheet?
    @State private var drafts: [ProfileDraft] = []
    @State private var query = ""
    @State private var error: String?
    @State private var removing: ExternalSavedRule?
    @State private var transferring = false

    private var list: ExternalProfilesModel { product.list }
    private var editor: RuleListEditor { product.editor }
    private var editable: Bool { product.editable && !transferring }
    private var shown: [ExternalSavedRule] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? product.rules : product.rules.filter { $0.target.localizedCaseInsensitiveContains(key) }
    }

    var body: some View {
        Group {
            if product.isNew && product.offersConnections && !preferences.welcomed {
                ConsumerWelcome {
                    preferences.welcomed = true
                    sheet = .applications(nil)
                } importFile: { sheet = .connect(nil, nil) }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    SplitSwitchCard(product: product) { if product.offersConnections { connection } }
                    if product.power.state == .asking || product.managed && product.tunnel.phase == .authorizing {
                        SplitPermissionCard(split: product.split, applications: product.managed || SplitCounts(list.editor.draft).applications > 0,
                                            service: !product.managed)
                    }
                    messages
                    header
                    entries
                    footer
                }.padding(.horizontal, 28).padding(.top, 38).padding(.bottom, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: 620, minHeight: 600).background(SplitStyle.background).tint(SplitStyle.tint)
        .dropDestination(for: URL.self) { urls, _ in _ = dropped(urls) }
        .task(id: product.connections.selected?.draft.id) { await loadDrafts() }
        .task { await product.split.refreshExtensionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await product.split.refreshExtensionStatus() }
        }
        .onChange(of: product.request, initial: true) { _, request in
            guard let request else { return }
            product.request = nil
            if case .connect = request {} else { preferences.welcomed = true } // A connection counts once it is saved.
            switch request {
            case .applications: if editable, editor.takesApplications { sheet = .applications(nil) }
            case .targets: if editable, editor.takesTargets { sheet = .targets }
            case .question: sheet = .question
            case .help: sheet = .help
            case .removal: sheet = .removal
            case .connect(let file, let mode): sheet = .connect(file, mode)
            case .account(let draft): sheet = .account(draft, connects: false)
            case .connections: sheet = .connections
            }
        }
        .onAppear { if product.removal.locked { sheet = .removal } } // The window was closed meanwhile.
        .onChange(of: list.editor.draft?.id) { query = ""; error = nil }
        .sheet(item: $sheet, onDismiss: { Task { await loadDrafts() } }) { content($0) }
        .alert("移除这一项？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { rule in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { if editable { editor.remove(rule) } }
        } message: { rule in Text(rule.target) }
        .alert(product.question?.title(managed: product.managed) ?? "", isPresented: Binding(get: { product.question != nil }, set: { if !$0 { product.question = nil } }),
               presenting: product.question) { change in
            Button("取消", role: .cancel) {}
            Button(change.button(managed: product.managed)) { product.turnOffAndChange(change) }
        } message: { change in Text(change.detail(managed: product.managed)) }
    }

    // MARK: Which VPN

    /// Two questions with their answers. They stay in place, whichever VPN is used and
    /// whether it is on: what needs a file or the switch off says so when it is chosen.
    @ViewBuilder private var connection: some View {
        Divider()
        line("使用的 VPN", product.connection?.name ?? "已有的 VPN 应用") {
            Button { product.change(.use(nil)) } label: { choice("已有的 VPN 应用", product.connection == nil) }
            ForEach(drafts) { draft in
                Button { product.change(.use(draft)) } label: { choice(draft.name, product.connection?.id == draft.id) }
            }
            Divider()
            Button("添加 VPN 连接…") { product.change(.open(.connect(nil, nil))) }
            if let draft = product.connection, draft.openVPN.map({ $0.needsAccount || $0.lockedKey }) == true {
                Button("账号和密码…") { product.change(.open(.account(draft))) }
            }
            if !drafts.isEmpty { Button("管理连接…") { product.change(.open(.connections)) } }
        }
        Divider().padding(.leading, 20)
        line("哪些流量走 VPN", product.mode.choice) {
            if let draft = product.connection {
                ForEach(SplitRuleMode.connection.reversed(), id: \.self) { mode in
                    Button { product.change(.way(mode, draft)) } label: { choice(mode.choice, mode == product.mode) }
                }
            } else {
                Button {} label: { choice(product.mode.choice, true) }
                Section("需要 VPN 配置文件") { ForEach(SplitRuleMode.needsConnection, id: \.self) { reverse($0) } }
            }
        }
        if product.managed, product.tunnel.running, let details = product.tunnel.details {
            ConnectionDetailsLines(tunnel: product.tunnel, details: details)
        }
    }
    /// Only a connection of our own can do this: one that is saved, or a new one.
    @ViewBuilder private func reverse(_ mode: SplitRuleMode) -> some View {
        let able = drafts.filter { ManagedConnectionMetadata($0)?.modes.contains(mode) == true }
        if able.isEmpty { Button(mode.choice + "…") { product.change(.open(.connect(nil, mode))) } } else {
            Menu(mode.choice) {
                ForEach(able) { draft in Button(draft.name) { product.change(.way(mode, draft)) } }
                Divider()
                Button("添加 VPN 连接…") { product.change(.open(.connect(nil, mode))) }
            }
        }
    }
    private func line(_ title: String, _ now: String, @ViewBuilder _ items: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            Menu(content: items) { Text(now).lineLimit(1).truncationMode(.middle) }
                .fixedSize().accessibilityLabel(title).disabled(!product.changeable)
        }.padding(.horizontal, 20).frame(minHeight: 46)
    }
    @ViewBuilder private func choice(_ title: String, _ current: Bool) -> some View {
        if current { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    // MARK: What needs attention

    @ViewBuilder private var messages: some View {
        if let notice = product.notice {
            HStack(alignment: .center, spacing: 10) {
                SplitNotice(text: notice.text, warning: notice.warning)
                switch notice.action {
                case .permissions: Button("查看权限") { settings(.permissions) }
                case .advanced: Button("高级设置") { settings(.advanced) }
                case .file: Button("选择文件…") { chooseFile() }
                case .account:
                    if let draft = product.connection { Button("重新输入…") { sheet = .account(draft, connects: true) } }
                case nil: EmptyView()
                }
                if product.power.state != .recovery {
                    Button { product.dismissNotice() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
            }
        }
        if let error { SplitNotice(text: error, warning: true) }
        if !list.busy, list.editor.mustReload || !list.editor.loaded || list.hasUnsavedChanges {
            HStack {
                Text(list.canSave ? "刚才的修改还没有保存。" : "清单没有载入。")
                Spacer()
                if list.canSave {
                    Button("再保存一次") { list.save() }
                    Button("放弃修改") { list.discard() }
                } else { Button("重新载入") { list.reload() } }
            }
        }
    }

    // MARK: The list

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(product.mode.heading.entries).font(.title3.bold())
                Text(product.mode.heading.others + (product.tunnel.locked ? "断开后可以修改清单。" : "")).font(.callout).foregroundStyle(SplitStyle.muted)
            }
            Spacer()
            if list.editor.workspace.profiles.count > 1 {
                Menu {
                    ForEach(list.editor.workspace.profiles) { item in
                        Button { list.select(item.id) } label: { choice(item.name, item.id == list.editor.draft?.id) }
                    }
                } label: { Text(list.editor.draft?.name ?? "选择清单").lineLimit(1).truncationMode(.middle) }
                    .fixedSize().disabled(!editable).accessibilityLabel("使用哪份清单")
            }
            if product.rules.count > 8 {
                TextField("搜索", text: $query).textFieldStyle(.roundedBorder).frame(width: 140)
            }
            addMenu
            Menu {
                Button("新建清单…") { sheet = .create }.disabled(list.editor.workspace.profiles.count >= 16)
                if list.editor.draft != nil {
                    Button("重命名…") { sheet = .rename }
                    Button("复制为新清单") { list.duplicate(); if list.hasUnsavedChanges { list.save() } }
                        .disabled(list.editor.workspace.profiles.count >= 16)
                    Button("删除这份清单…", role: .destructive) { list.deleteSelected() }
                }
                Divider()
                Button("导入…") { transfer(importing: true) }
                Button("导出…") { transfer(importing: false) }.disabled(product.rules.isEmpty)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(!editable).accessibilityLabel("清单选项")
        }
    }
    @ViewBuilder private var addMenu: some View {
        if editor.takesApplications && editor.takesTargets {
            Menu {
                Button("应用…") { sheet = .applications(nil) }
                Button("网站或 IP…") { sheet = .targets }
            } label: { Label("添加", systemImage: "plus") }.fixedSize().disabled(!editable)
        } else {
            Button("添加", systemImage: "plus") { sheet = editor.takesApplications ? .applications(nil) : .targets }.disabled(!editable)
        }
    }

    @ViewBuilder private var entries: some View {
        if shown.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                if list.busy && !list.editor.loaded { ProgressView() }
                else if !query.isEmpty { Text("没有找到「\(query)」").foregroundStyle(SplitStyle.muted) }
                else {
                    SplitMascot(size: 76)
                    Text(empty).foregroundStyle(SplitStyle.muted).multilineTextAlignment(.center)
                    HStack {
                        if editor.takesApplications { Button("选择应用") { sheet = .applications(nil) }.buttonStyle(SplitPrimaryStyle()) }
                        if editor.takesTargets { Button("添加网站或 IP") { sheet = .targets }.controlSize(.large) }
                    }.disabled(!editable)
                }
                Spacer()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                SplitPanel {
                    ForEach(shown) { rule in
                        if rule.id != shown.first?.id { Divider().padding(.leading, 62) }
                        row(rule)
                    }
                }.padding(1)
            }
        }
    }
    private var empty: String {
        switch product.mode {
        case .external: "哪些应用或网站不需要 VPN？\n可以把应用或网址直接拖到这里。"
        case .wireGuard: "哪些网站需要通过 VPN 打开？\n可以把网址直接拖到这里。"
        case .wireGuardBypass: "清单是空的，所有流量都走 VPN。\n有不需要 VPN 的网站时，把网址拖到这里。"
        case .wireGuardApplications: "哪些应用需要通过 VPN 上网？\n可以把应用直接拖到这里。"
        }
    }

    private func row(_ rule: ExternalSavedRule) -> some View {
        let status = product.status(rule), application = rule.kind == .application
        let title = rule.kind == .ipCIDR && rule.target.hasSuffix("/32") ? String(rule.target.dropLast(3)) : rule.target
        return HStack(spacing: 12) {
            if application { ExternalAppIcon(identifier: rule.applicationIdentifier) }
            else { SplitIcon(symbol: rule.kind == .ipCIDR ? "server.rack" : "globe", color: rule.kind == .ipCIDR ? .teal : SplitStyle.tint, size: 34) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .medium)).lineLimit(1).truncationMode(.middle).help(rule.target)
                if !status.text.isEmpty {
                    Text(status.text).font(.system(size: 12.5))
                        .foregroundStyle(status.tone == .attention ? SplitStyle.amber : status.tone == .good ? SplitStyle.mint : SplitStyle.muted)
                }
            }
            Spacer(minLength: 5)
            Toggle(isOn: Binding(get: { rule.enabled }, set: { on in attempt { try editor.enable(rule, on) } })) { EmptyView() }
                .toggleStyle(SplitSwitchStyle()).fixedSize().accessibilityLabel(title)
            Menu {
                Button(application ? "重新选择应用…" : "编辑…") { sheet = application ? .applications(rule.id) : .edit(rule) }
                Button("上移") { move(rule, by: -1) }.disabled(shown.first?.id == rule.id)
                Button("下移") { move(rule, by: 1) }.disabled(shown.last?.id == rule.id)
                Divider()
                Button("移除", role: .destructive) { removing = rule }
            } label: { Image(systemName: "ellipsis").frame(width: 23, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + title)
        }.padding(.horizontal, 15).frame(minHeight: 58).disabled(!editable)
    }

    private var footer: some View {
        HStack {
            Button("打不开怎么办？", systemImage: "questionmark.circle") { sheet = .help }
            Button("查网站走哪条路", systemImage: "arrow.triangle.branch") { sheet = .question }
            Spacer()
            Button("会影响哪些连接？", systemImage: "info.circle") { sheet = .scope }
            Button("设置", systemImage: "gearshape") { openSettings() }
        }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(SplitStyle.muted)
    }

    // MARK: Actions

    private func attempt(_ work: () throws -> Void) {
        error = nil
        do { try work() } catch { self.error = RuleListEditor.message(error) }
    }
    private func move(_ rule: ExternalSavedRule, by offset: Int) {
        let all = product.rules
        guard let start = all.firstIndex(of: rule), let index = shown.firstIndex(of: rule), shown.indices.contains(index + offset),
              let end = all.firstIndex(of: shown[index + offset]) else { return }
        for _ in 0..<abs(end - start) { list.moveRule(rule.id, by: offset) }
        list.save()
    }
    private func settings(_ tab: SplitSettingsTab) {
        settingsTab = tab.rawValue
        openSettings()
    }
    private func chooseFile() {
        guard let url = ConnectionImportSheet.panel("选择添加这个连接时用的 .conf 文件").first else { return }
        product.tunnel.supply(url, product.connections)
    }
    /// Applications and web addresses go to the list, a VPN file starts an import.
    private func dropped(_ urls: [URL]) -> Bool {
        guard sheet == nil else { return false }
        if let file = urls.first(where: { ["ovpn", "conf"].contains($0.pathExtension.lowercased()) }) {
            return product.offersConnections && product.change(.open(.connect(file, nil)))
        }
        guard editable else { return false }
        let apps = editor.takesApplications ? urls.compactMap(ExternalApplicationCatalog.dropped) : []
        let sites = editor.takesTargets ? urls.filter { !$0.isFileURL }.compactMap { $0.host() } : []
        guard !apps.isEmpty || !sites.isEmpty else { return false }
        preferences.welcomed = true
        attempt { if apps.isEmpty { try editor.add(sites.joined(separator: "\n")) } else { try editor.add(apps) } }
        return true
    }
    private func loadDrafts() async {
        guard product.offersConnections, let saved = try? await product.connections.drafts.update() else { return }
        drafts = saved
    }
    private func transfer(importing: Bool) {
        guard editable else { return }
        transferring = true; error = nil
        Task { @MainActor in
            defer { transferring = false }
            do {
                if importing {
                    guard let incoming = try await ExternalRuleFiles.choose(mode: product.mode) else { return }
                    try editor.check(incoming.enabledRules.filter { $0.kind != .application }.map(\.target), besides: [])
                    sheet = .importing(incoming)
                } else if let draft = list.editor.draft { try await ExternalRuleFiles.export(draft, mode: product.mode) }
            } catch { self.error = RuleListEditor.message(error) }
        }
    }

    // MARK: Sheets

    @ViewBuilder private func content(_ item: Sheet) -> some View {
        switch item {
        case .applications(let id):
            let saved = Set(product.rules.filter { $0.id != id }.compactMap(\.applicationIdentifier))
            ExternalApplicationPicker(choices: ApplicationChoices(saved: saved, single: id != nil)) { apps in
                guard editable else { throw ExternalProfileError.busy }
                if let id, let app = apps.first { list.bindApplication(id, app: app); list.save() } else { try editor.add(apps) }
            }
        case .targets:
            RuleEditorSheet(title: "添加网站或 IP", hint: "每行一个网站、IPv4 地址或网段，例如 example.com。", multiline: true,
                            note: "只处理你填写的域名，子域名（如 www）要单独添加。同一 IP 上的其他网站也会一起受影响。") {
                try editor.add($0)
            }
        case .edit(let rule):
            RuleEditorSheet(title: "编辑", hint: rule.kind.displayName, initial: rule.target) { try editor.edit(rule, $0) }
        case .create:
            RuleEditorSheet(title: "新建清单", hint: "清单名称") {
                try list.insert([], asNew: ExternalSavedProfile(name: $0).validated().name)
            }
        case .rename:
            RuleEditorSheet(title: "清单名称", hint: "使用便于识别的名字", initial: list.editor.draft?.name ?? "") {
                _ = try ExternalSavedProfile(name: $0).validated()
                list.editName($0); list.save()
            }
        case .importing(let incoming):
            RuleImportSheet(incoming: incoming, mode: product.mode, applicationsRun: true) {
                try list.insert(incoming.rules, asNew: incoming.name)
            }
        case .connect(let file, let mode):
            ConnectionImportSheet(connections: product.connections, locked: !product.switchable, dropped: file, wanted: mode) { preferences.welcomed = true }
        case .account(let draft, let connects):
            ConnectionAccountSheet(connections: product.connections, draft: draft,
                                   connect: connects ? { product.dismissNotice(); product.press() } : nil)
        case .connections: ConnectionManager(connections: product.connections, locked: !product.switchable)
        case .question: SiteQuerySheet(product: product)
        case .help: SplitHelp(product: product)
        case .scope: SplitScope(mode: product.mode)
        case .removal: SplitRemovalSheet(removal: product.removal, offersConnections: product.offersConnections)
        }
    }
}

/// The state in one line, what follows from it, and the switch.
struct SplitSwitchCard<Details: View>: View {
    @ObservedObject var product: SplitProduct
    @ViewBuilder let details: () -> Details

    var body: some View {
        let summary = product.summary
        SplitPanel {
            HStack(spacing: 18) {
                SplitMascot(size: 58)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Circle().fill(color(summary.tone)).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(summary.title).font(.system(size: 22, weight: .bold))
                        if summary.tone == .busy { ProgressView().controlSize(.small) }
                    }
                    Text(summary.detail).font(.system(size: 14)).foregroundStyle(SplitStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if summary.recovers {
                    Button("检查并清理") { product.power.recover() }.buttonStyle(SplitPrimaryStyle())
                } else {
                    Toggle(isOn: Binding(get: { summary.isOn }, set: { _ in product.press() })) { EmptyView() }
                        .toggleStyle(SplitMainSwitchStyle()).disabled(summary.press == .none)
                        .accessibilityLabel(product.managed ? "连接 VPN" : "开启分流").accessibilityValue(summary.title)
                }
            }.padding(20)
            details()
        }
    }
    private func color(_ tone: SplitSummary.Tone) -> Color {
        switch tone {
        case .off: SplitStyle.muted.opacity(0.5)
        case .busy: SplitStyle.tint
        case .on: SplitStyle.mint
        case .attention: SplitStyle.amber
        }
    }
}

/// What macOS still has to allow. The start goes on by itself afterwards.
struct SplitPermissionCard: View {
    @ObservedObject var split: ApplicationSplit
    let applications: Bool
    let service: Bool

    var body: some View {
        SplitPanel {
            VStack(alignment: .leading, spacing: 12) {
                if applications { line("网络扩展", service ? "用来识别你选择的应用。" : "用来连接你添加的 VPN。", split.extensionStatus == .enabled) }
                if applications && service {
                    Text("开启前会试着连接 223.5.5.5，确认能直接上网。对方能看到你的公网 IP。").font(.callout).foregroundStyle(SplitStyle.muted)
                }
                if service { line("后台服务", "只在开启期间添加临时设置，关闭后撤销。", split.serviceStatus == .enabled) }
                HStack {
                    Text("在「\(ApplicationSplit.extensionSettingsPath)」里打开 VPN Splitter。").foregroundStyle(SplitStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("打开系统设置") { split.openExtensionSettings() }.buttonStyle(SplitPrimaryStyle())
                }
            }.padding(16)
        }
    }
    private func line(_ title: String, _ detail: String, _ done: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dotted").foregroundStyle(done ? SplitStyle.mint : SplitStyle.muted)
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(SplitStyle.muted)
            Spacer()
            Text(done ? "已允许" : "等你允许").foregroundStyle(done ? SplitStyle.mint : SplitStyle.amber)
        }
    }
}

/// Starts from what the user sees, not from what may have caused it.
struct SplitHelp: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "questionmark.circle", title: "打不开怎么办？")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Self.answers(product.mode, account: product.connection?.openVPN?.needsAccount == true), id: \.0) { question, answer in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(question).font(.headline)
                            Text(answer).foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if product.summary.press == .turnOff {
                    Button("先关掉试试") { product.press(); dismiss() }
                }
                Spacer()
                Button("知道了") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 500, height: 470)
    }

    static func answers(_ mode: SplitRuleMode, account: Bool = false) -> [(String, String)] {
        let off = ("什么都打不开", "先关掉开关。关掉后还是打不开，就和 VPN Splitter 无关，请检查网络和 VPN。")
        guard !mode.managed else {
            let password = ("提示账号或密码不对", "在「使用的 VPN」菜单里选「账号和密码…」，重新输入一次。仍然不对时，请向提供方确认。")
            return (account ? [password] : []) + [("连接后，走 VPN 的打不开", "看一下上方是不是「服务器没有回应」。如果是，请向提供方确认配置仍然有效，或换一个网络再试。"),
                    (mode == .wireGuardBypass ? "选中的还在走 VPN" : "选中的没有走 VPN", mode.listsApplications ? "完全退出这个应用再打开。已经建立的连接不会改变。" :
                        "重新加载网页。子域名（如 www）要单独添加。浏览器用自己的加密 DNS 时，可能连到清单以外的地址。")] +
                (mode.listsApplications ? [] : [("网站下面写着「查不到地址」", "先看网址有没有写错。VPN 提供 DNS 时由它来查，它可能不认识这个网站。去掉这个网站就能照常打开，或请提供方确认。"),
                    ("其他网站也受影响", "它们和清单里的网站用着同一个 IP。需要分开时，改用「\(SplitRuleMode.wireGuardApplications.choice)」。")]) + [off]
        }
        return [("清单里的应用打不开", "它可能需要 VPN 才能用。先在清单里关掉它，再重新打开应用。关掉后能用，就让它继续走 VPN。"),
                ("清单里的应用还在走 VPN", "完全退出应用再打开，因为已经建立的连接不会改变。只处理 IPv4 连接。"),
                ("清单里的网站还在走 VPN", "重新加载网页。子域名（如 www）要单独添加。浏览器用自己的加密 DNS 时，可能连到清单以外的地址，可以改为添加浏览器这个应用。"),
                ("其他网站也不走 VPN 了", "它们和清单里的网站用着同一个 IP。需要分开时，改为添加应用。"), off]
    }
}

struct SplitMainSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? SplitStyle.action : SplitStyle.muted.opacity(0.30))
                .frame(width: 76, height: 44)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 36, height: 36).shadow(color: .black.opacity(0.18), radius: 2, y: 1).padding(4)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isOn)
                .contentShape(.capsule)
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.5)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}
#endif
