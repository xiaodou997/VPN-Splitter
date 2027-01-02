// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import SwiftUI
import ExternalCore

/// One window with the VPN source, power switch and the chosen plan (ADR-RULE-ORDER-01).
struct SplitHome: View {
    private enum Sheet: Identifiable {
        case applications(ApplicationAudit)
        case compose(ExternalSavedRule?, SplitKind), suggested(RuleDraft, String), simulate(SimulationInput), plan, fallback, overview, diagnosis, importing(ExternalRuleTransfer.Incoming)
        case connect(URL?), account(ProfileDraft, connects: Bool), connections, question, help, removal
        var id: String {
            switch self {
            case .applications: "applicationIssues"
            case .compose(let rule, _): "compose" + (rule?.id.uuidString ?? "")
            case .suggested: "suggested"
            case .simulate: "simulate"
            case .plan: "plan"
            case .fallback: "fallback"
            case .overview: "overview"
            case .diagnosis: "diagnosis"
            case .importing: "importing"
            case .connect: "connect"
            case .account(let draft, _): "account" + draft.id.uuidString
            case .connections: "connections"
            case .question: "question"
            case .help: "help"
            case .removal: "removal"
            }
        }
    }

    @ObservedObject var product: SplitProduct
    var version = ProductVersion.current
    @Environment(\.openSettings) private var openSettings
    @AppStorage("splitSettingsTab") private var settingsTab = SplitSettingsTab.general.rawValue
    @State private var sheet: Sheet?
    @AppStorage("splitShowOrderedHits") private var showCounts = true
    @State private var scrollTo: UUID?
    @State private var batchList: SplitList?
    @State private var selection = Set<UUID>()
    @State private var confirmBatch = false
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var error: String?
    @State private var removing: ExternalSavedRule?
    @State private var transferring = false
    @State private var targeted = false
    private var suggestion: RuleSuggestion? { RuleSuggestion.parse(query, for: product) }

    private var hasGuard: Bool { SplitGuard.visible && product.source == .app }
    private var editor: RuleListEditor { product.editor }
    private var editable: Bool { product.editable && !transferring }
    private func shown(_ rules: [ExternalSavedRule]) -> [ExternalSavedRule] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return rules }
        return rules.filter {
            $0.sourceApp?.label.localizedCaseInsensitiveContains(key) == true || $0.text.localizedCaseInsensitiveContains(key) || $0.target.localizedCaseInsensitiveContains(key)
                || $0.sourceApp?.name.localizedCaseInsensitiveContains(key) == true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            VStack(alignment: .leading, spacing: 0) {
                SplitHero(product: product, open: handle)
                if product.power.state == .asking || product.tunnel.phase == .authorizing {
                    SplitPermissionCard(split: product.split, applications: product.power.state != .asking || product.needsProxy,
                                        service: product.power.state == .asking).padding(.bottom, 12)
                        .background(SplitStyle.paper)
                }
                messages.background(SplitStyle.paper)
                if hasGuard {
                    GuardBanner(model: product.protection) { settings(.general) }
                }
                if product.needsFile { chooser } else {
                    header
                    ScrollViewReader { proxy in
                        list.onChange(of: scrollTo) {
                            guard let scrollTo else { return }
                            withAnimation { proxy.scrollTo(scrollTo, anchor: .center) }
                            self.scrollTo = nil
                        }
                    }
                }
                footer
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, RuleColumns.margin)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 780, minHeight: 600).background(SplitStyle.paper).tint(SplitStyle.tint)
        .dropDestination(for: URL.self) { urls, _ in _ = dropped(urls) }
        .task { await product.split.refreshExtensionStatus() }
        .task(id: product.appCheckKey) { await product.checkApplications() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await product.split.refreshExtensionStatus() }
            if !product.appIssues.isEmpty && !product.checkingApplications && sheet == nil { product.auditAttempt = UUID() }
        }
        .onChange(of: product.request, initial: true) { _, request in
            guard let request else { return }
            product.request = nil
            handle(request)
        }
        .onAppear { if product.removal.locked { sheet = .removal } } // The window was closed meanwhile.
        .onChange(of: product.source) { clear() }
        .onChange(of: product.way) { clear() }
        .onChange(of: product.plan?.id) { clear() }
        .onChange(of: product.rules) { endBatch() }
        .alert(L("移除所选的 \(selection.count) 条规则？"), isPresented: $confirmBatch) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { apply(.remove) }
        } message: { Text("其余规则保留原来的顺序。") }
        .sheet(item: $sheet) { content($0) }
        .alert("移除这一项？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { rule in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { attempt { try editor.remove(rule) } }
        } message: { rule in Text(rule.text) }
    }

    // MARK: What needs attention

    @ViewBuilder private var messages: some View {
        if product.summary.recovers {
            HStack(spacing: 12) {
                SplitNotice(text: product.notice?.text ?? L("上次留下的临时设置还没有清理。"), warning: true)
                Button("检查并清理") { product.power.recover() }.buttonStyle(SplitPrimaryStyle())
            }.padding(.bottom, 14)
        } else if !product.needsFile, product.lists.failure == nil, let first = product.appIssues.first,
                  let audit = product.applicationAudit, !product.runs, product.current == nil {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(first.label + (audit.issues.count > 1 ? L(" 等 \(audit.issues.count) 条规则需要处理") : ""))
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(first.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if product.checkingApplications { ProgressView().controlSize(.small) }
                Button("定位规则") { locate(first.id) }.buttonStyle(SplitQuietStyle())
                Button("处理规则…") { sheet = .applications(audit) }.buttonStyle(SplitPrimaryStyle())
            }.padding(12).background(Color.red.opacity(0.065), in: .rect(cornerRadius: 12)).padding(.bottom, 12)
        } else if let notice = product.notice {
            HStack(spacing: 10) {
                SplitNotice(text: notice.text, warning: notice.warning)
                switch notice.action {
                case .permissions: Button("查看权限") { settings(.permissions) }
                case .advanced: Button("高级设置") { settings(.advanced) }
                case .file: Button("选择文件…") { chooseFile() }
                case .account: if let draft = product.connection { Button("重新输入…") { sheet = .account(draft, connects: true) } }
                case .reconnect: Button("重新连接") { product.reconnect() }
                case .lists: Button("重新载入") { product.lists.reload() }
                case .connections: Button("重试") { product.connections.reload() }
                case nil: EmptyView()
                }
                if notice.closes {
                    Button { product.dismissNotice() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }
            }.buttonStyle(SplitQuietStyle()).padding(.bottom, 14)
        }
    }

    // MARK: What is selected

    private var titleBar: some View {
        HStack(spacing: 14) {
            SplitSources(product: product)
            Spacer(minLength: 4)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                TextField("搜索规则，或输入一句话", text: $query).textFieldStyle(.plain).focused($searchFocused)
                    .foregroundStyle(SplitStyle.ink)
                    .onExitCommand { clear() }
                    .onSubmit { if let suggestion { present(suggestion) } }
                if query.isEmpty { Text("⌘F").font(.caption) }
                else { Button { clear() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("清空搜索") }
            }.foregroundStyle(SplitStyle.muted).padding(.horizontal, 10)
                .frame(minWidth: 205, maxWidth: 297).frame(height: 34)
                .background(SplitStyle.paper, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(searchFocused ? SplitStyle.tint : SplitStyle.separator))
                .disabled(product.needsFile || batchList != nil)
                .help("例如「让 Safari 直连」或「Chrome 访问 api.github.com」")
            Button { settings(.general) } label: {
                Image(systemName: "gearshape").font(.system(size: 17)).frame(width: 30, height: 34).contentShape(.rect)
            }.buttonStyle(.plain).foregroundStyle(SplitStyle.muted).help("设置").accessibilityLabel("设置")
        }.padding(.leading, 97).padding(.trailing, 18).frame(height: 58).background(SplitStyle.background)
            .overlay(alignment: .bottom) { SplitLine() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: RuleColumns.gap) {
                HStack(spacing: 10) {
                    Button { handle(.plan) } label: {
                        HStack(spacing: 5) {
                            Text(product.planName).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }.buttonStyle(.plain).help(L("管理方案 · ") + product.planName)
                    if product.checkingApplications && product.appIssues.isEmpty {
                        ProgressView().controlSize(.small).help("正在核验启用的应用规则")
                    }
                    if batchList == nil {
                        Menu {
                            Button("查网站走哪条路…", systemImage: "magnifyingglass") { handle(.question) }
                            Button("网站诊断…", systemImage: "waveform.path.ecg") { sheet = .diagnosis }
                            Button("连接与规则…", systemImage: "list.bullet") { handle(.overview) }
                            Button("帮助", systemImage: "questionmark.circle") { sheet = .help }
                            Divider()
                            Button("批量管理", systemImage: "checklist") { handle(.batch) }
                                .disabled(!editable || product.rules.isEmpty)
                            Button("撤销规则修改", systemImage: "arrow.uturn.backward") { handle(.undoRule) }
                                .disabled(!editable || !product.lists.canUndo(product.way, source: product.source))
                            Divider()
                            Button("导入规则…", systemImage: "square.and.arrow.down") { handle(.importRules) }.disabled(!editable)
                            Button("导出当前规则…", systemImage: "square.and.arrow.up") { handle(.exportRules) }
                                .disabled(!editable || product.rules.isEmpty)
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 16).contentShape(.rect)
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                            .fixedSize().help("更多规则操作").accessibilityLabel("更多规则操作")
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity)
                HStack(spacing: 8) {
                    if batchList != nil {
                        Button("完成", action: endBatch).buttonStyle(SplitPrimaryStyle())
                    } else {
                        Button("规则测试", systemImage: "flask") { handle(.simulate) }
                            .buttonStyle(RuleToolStyle()).fixedSize().help("规则测试 ⌘T")
                        Button("添加规则", systemImage: "plus") { handle(.add(.application)) }
                            .buttonStyle(SplitPrimaryStyle()).fixedSize().disabled(!editable)
                    }
                }
            }.frame(height: 56)
            if batchList != nil { batchBar.background(SplitStyle.paper) }
            if let suggestion, batchList == nil {
                HStack {
                    Image(systemName: "wand.and.stars")
                    Text(query).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(suggestion.title) { present(suggestion) }.buttonStyle(SplitQuietStyle())
                }.padding(.vertical, 6).background(SplitStyle.paper)
            }
            if let problem = error ?? product.auditFailure {
                Text(problem).font(.callout).foregroundStyle(SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6).background(SplitStyle.paper)
            }
            if !product.rules.isEmpty { RuleHeadings(guards: hasGuard) }
        }
    }

    private func present(_ suggestion: RuleSuggestion) {
        guard editable, sheet == nil, batchList == nil else { return }
        switch suggestion {
        case .test(let input): sheet = .simulate(input)
        case .edit(let draft, let search): sheet = .suggested(draft, search)
        }
    }

    private var batchBar: some View {
        HStack(spacing: 12) {
            Text(L("已选 \(selection.count) 项")).fontWeight(.semibold)
            Button(selection.count == product.rules.count ? L("取消全选") : L("全选")) {
                selection = selection.count == product.rules.count ? [] : Set(product.rules.map(\.id))
            }
            Spacer()
            Group {
                Button("直连") { apply(.set(.direct)) }
                Button("代理") { apply(.set(.vpn)) }
                Button("启用") { apply(.enable(true)) }
                Button("停用") { apply(.enable(false)) }
                Button("移除", role: .destructive) { confirmBatch = true }
            }.disabled(selection.isEmpty || !editable)
        }.padding(10).background(SplitStyle.wash, in: .rect(cornerRadius: 10))
    }

    private func apply(_ action: RuleListEditor.Batch) {
        guard let batchList, editable else { return }
        attempt {
            try editor.batch(action, selected: selection, in: batchList)
            endBatch()
        }
    }
    private func endBatch() { batchList = nil; selection.removeAll(); confirmBatch = false }

    private var list: some View {
        let rules = product.rules
        let hits = showCounts && batchList == nil ? product.countsByRule : [:]
        let visible = shown(rules)
        let ranks = Dictionary(uniqueKeysWithValues: rules.enumerated().map { ($0.element.id, $0.offset) })
        return ScrollView {
            LazyVStack(spacing: 0) {
                if visible.isEmpty {
                    if product.lists.lists == nil { ProgressView().padding(30) }
                    else if !query.isEmpty {
                        HStack {
                            Text("没有找到匹配的规则").foregroundStyle(SplitStyle.muted)
                            Button("清空搜索") { clear() }
                        }.padding(24)
                    } else {
                        VStack(spacing: 10) {
                            Text("先添加一条规则").font(.system(size: 15, weight: .semibold))
                            Text(product.way == .except ? L("例如，让微信直连，其他应用继续走 VPN。") : L("例如，只让浏览器通过 VPN 连接。"))
                                .foregroundStyle(SplitStyle.muted)
                            HStack {
                                Button("应用", systemImage: "square.grid.2x2") { sheet = .compose(nil, .application) }
                                Button("域名或 IP", systemImage: "globe") { sheet = .compose(nil, .site) }
                                Button("国家和地区", systemImage: "map") { sheet = .compose(nil, .region) }
                            }.buttonStyle(SplitQuietStyle()).disabled(!editable)
                        }.frame(maxWidth: .infinity).padding(.vertical, 17)
                    }
                }
                ForEach(visible) { rule in
                    if let i = ranks[rule.id] {
                        OrderedRuleRow(rule: rule, index: i, way: product.way, status: product.status(rule, at: i),
                            canMove: query.isEmpty && batchList == nil, count: rules.count, hits: hits[rule.id],
                            selected: batchList == nil ? nil : selection.contains(rule.id),
                            edit: {
                                if batchList == nil { sheet = .compose(rule, SplitKind(rule.kind)) }
                                else if !selection.insert(rule.id).inserted { selection.remove(rule.id) }
                            },
                            remove: { removing = rule }, change: { policy in attempt { try editor.set(policy, for: rule) } },
                            move: { offset in
                                if rules.indices.contains(i + offset) { moveRule(rule.id, to: rules[i + offset].id) }
                            }, test: { sheet = .simulate(.init(rule: rule)) },
                            guardState: hasGuard ? product.protection.row(rule) : nil,
                            toggleLock: {
                                attempt {
                                    try product.lists.editPlan(.except, source: .app) { list in
                                        guard list.rules.contains(rule) else { throw ExternalProfileError.staleRevision }
                                        try list.setLocked(!list.isLocked(rule.id), ruleID: rule.id, way: .except)
                                    }
                                }
                            })
                            .disabled(!editable)
                            .dropDestination(for: String.self) { items, _ in
                                guard editable, batchList == nil, query.isEmpty, items.count == 1,
                                      let id = UUID(uuidString: items[0]), id != rule.id,
                                      rules.contains(where: { $0.id == id }) else { return false }
                                moveRule(id, to: rule.id)
                                return true
                            }
                    }
                }
            }
        }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
    }

    private func moveRule(_ id: UUID, to target: UUID) {
        guard editable, batchList == nil, query.isEmpty else { return }
        attempt { try editor.move(id, to: target) }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if !product.needsFile {
                HStack(spacing: RuleColumns.gap) {
                    Image(systemName: "arrow.turn.down.right").frame(width: RuleColumns.order)
                    Text("其他所有连接").frame(maxWidth: .infinity, alignment: .leading)
                    Group {
                        if product.source == .app || product.obstacle(.except) != nil {
                            Label(product.fallbackLabel, systemImage: "lock")
                                .help(product.obstacle(product.source == .app ? .only : .except) ?? "")
                        } else {
                            Button { sheet = .fallback } label: {
                                HStack { Text(product.fallbackLabel); Image(systemName: "chevron.down").font(.caption) }
                            }.buttonStyle(.plain).help("复制当前规则并调整未匹配走法")
                        }
                    }.foregroundStyle(SplitStyle.muted).frame(width: RuleColumns.policy)
                    if hasGuard { Color.clear.frame(width: RuleColumns.protection, height: 1) }
                    Color.clear.frame(width: RuleColumns.actions, height: 1)
                }.font(.system(size: 13, weight: .semibold)).frame(height: 43)
            }
            HStack(spacing: 10) {
                if !product.needsFile {
                    let note = query.isEmpty ? product.ruleGuide : L("搜索保留原始序号。清空搜索后可移动规则。")
                    Text(note).lineLimit(2).help(note)
                }
                Spacer(minLength: 0)
                if !product.needsFile, editable, batchList == nil, product.lists.canUndo(product.way, source: product.source) {
                    Button("撤销规则修改", systemImage: "arrow.uturn.backward") { handle(.undoRule) }
                        .buttonStyle(.plain).foregroundStyle(SplitStyle.tint).fixedSize()
                }
                VersionButton(version: version).fixedSize()
            }.font(.system(size: 11.5)).foregroundStyle(SplitStyle.muted)
                .padding(.horizontal, RuleColumns.margin).frame(minHeight: 38)
                .background(SplitStyle.background).overlay(alignment: .top) { SplitLine() }
                .padding(.horizontal, -RuleColumns.margin)
        }.overlay(alignment: .top) { SplitLine() }
    }

    private var chooser: some View {
        VStack(spacing: 7) {
            SplitIcon(symbol: "doc", size: 52).padding(.bottom, 6)
            Text(L("把 \(product.source.fileExtension) 文件拖到这里")).font(.system(size: 17, weight: .semibold))
            Text("文件由 VPN 提供方给你，只保存在这台 Mac。").foregroundStyle(SplitStyle.muted).padding(.bottom, 10)
            Button("选择文件…") { sheet = .connect(nil) }.buttonStyle(SplitPrimaryStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SplitStyle.tint.opacity(targeted ? 0.2 : 0.1), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(SplitStyle.tint.opacity(targeted ? 1 : 0.5), style: .init(lineWidth: 1.5, dash: [6, 5])))
            .dropDestination(for: URL.self) { urls, _ in dropped(urls) } isTargeted: { targeted = $0 }
            .padding(.top, 14)
    }

    // MARK: Actions

    private func locate(_ id: UUID) { clear(); scrollTo = id }
    private func clear() { error = nil; query = ""; searchFocused = false; endBatch() }
    private func attempt(_ work: () throws -> Void) {
        error = nil
        do { try work() } catch { self.error = RuleListEditor.message(error) }
    }
    private func handle(_ request: SplitProduct.Request) {
        guard sheet == nil, !transferring else { return }
        switch request {
        case .plan: if !product.needsFile { sheet = .plan }
        case .allRules: query = ""; searchFocused = false
        case .find: endBatch(); searchFocused = true
        case .batch:
            guard editable, !product.needsFile, !product.rules.isEmpty else { return }
            clear()
            batchList = product.lists.currentList(product.way, source: product.source)
        case .undoRule:
            guard editable, product.lists.canUndo(product.way, source: product.source) else { return }
            attempt { try product.lists.undo(product.way, source: product.source) }
        case .importRules, .exportRules:
            if !product.needsFile { transfer(importing: request == .importRules) }
        case .add(let wanted):
            guard editable, !product.needsFile else { return }
            sheet = .compose(nil, wanted)
        case .question: sheet = .question
        case .simulate: if !product.needsFile { sheet = .simulate(.init()) }
        case .overview: sheet = .overview
        case .help: sheet = .help
        case .removal: sheet = .removal
        case .connect(let file): sheet = .connect(file)
        case .account(let draft): sheet = .account(draft, connects: false)
        case .connections: sheet = .connections
        }
    }
    private func settings(_ tab: SplitSettingsTab) {
        settingsTab = tab.rawValue
        openSettings()
    }
    private func chooseFile() {
        guard let url = ConnectionImportSheet.panel(L("选择添加这个连接时用的 .conf 文件")).first else { return }
        product.supply(url)
    }
    /// Applications and web addresses go to the list, a VPN file starts an import.
    private func dropped(_ urls: [URL]) -> Bool {
        guard sheet == nil else { return false }
        if let file = urls.first(where: { ["ovpn", "conf"].contains($0.pathExtension.lowercased()) }) {
            guard product.sources.count > 1 else { return false }
            sheet = .connect(file)
            return true
        }
        guard editable, !product.needsFile else { return false }
        let files = urls.filter { $0.pathExtension.lowercased() == "app" }
        if !files.isEmpty, let snapshot = product.appCheckKey.list {
            transferring = true; error = nil
            Task {
                defer { transferring = false }
                do {
                    let apps = files.compactMap(ExternalApplicationCatalog.dropped)
                    guard apps.count == files.count else { throw ExternalProfileError.invalidRules }
                    let rows = apps.map { RuleApplication(name: $0.displayName, identifier: $0.id).rule(UUID()) }
                    let checked = try await ApplicationAudit.scan(SplitList(id: snapshot.id, rules: rows))
                    guard apps.allSatisfy({ app in
                        checked.families[app.id]?.builds.contains { $0.location.resolvingSymlinksInPath() == app.location.resolvingSymlinksInPath() } == true
                    }) else { throw ExternalProfileError.invalidRules }
                    if checked.families.values.contains(where: { $0.first.identity != .developer }) {
                        guard sheet == nil, product.appCheckKey.list == snapshot, product.editable else { throw ExternalProfileError.staleRevision }
                        var draft = RuleDraft(original: nil, kind: .application, way: product.way)
                        draft.apps = rows.compactMap(\.sourceApp)
                        sheet = .suggested(draft, "")
                        return
                    }
                    try checked.requireValid()
                    try await product.saveApplications(rows, replacing: nil, expected: checked.families, snapshot: snapshot)
                } catch { self.error = RuleListEditor.message(error) }
            }
            return true
        }
        let sites = urls.filter { !$0.isFileURL }.compactMap { $0.host() }
        guard !sites.isEmpty else { return false }
        attempt { try editor.add(sites.joined(separator: "\n")) }
        return true
    }
    private func transfer(importing: Bool) {
        guard editable else { return }
        transferring = true; error = nil
        Task { @MainActor in
            defer { transferring = false }
            do {
                if importing {
                    guard let incoming = try await ExternalRuleFiles.choose() else { return }
                    sheet = .importing(incoming)
                } else { try await ExternalRuleFiles.export(SplitList(rules: product.rules), way: product.way) }
            } catch { self.error = RuleListEditor.message(error) }
        }
    }

    // MARK: Sheets

    @ViewBuilder private func content(_ item: Sheet) -> some View {
        switch item {
        case .applications(let audit):
            ApplicationIssuesPanel(product: product, audit: audit, locate: locate)
        case .compose(let rule, let choice):
            OrderedRuleEditor(product: product, original: rule, kind: choice) { query = ""; error = nil }
        case .suggested(let draft, let search):
            OrderedRuleEditor(product: product, original: draft.original, kind: .application,
                              suggestion: draft, applicationQuery: search) { clear() }
        case .simulate(let input): RuleSimulation(product: product, input: input)
        case .plan: RulePlanManager(product: product)
        case .fallback: RulePlanManager(product: product, changingFallback: true)
        case .overview: RuleOverview(product: product)
        case .diagnosis: WebsiteDiagnosisView(product: product, split: product.split)
        case .importing(let incoming):
            RuleImportSheet(product: product, incoming: incoming)
        case .connect(let file): ConnectionImportSheet(product: product, dropped: file)
        case .account(let draft, let connects):
            ConnectionAccountSheet(connections: product.connections, draft: draft, connect: connects ? { product.reconnect() } : nil)
        case .connections: ConnectionManager(product: product)
        case .question: SiteQuerySheet(product: product)
        case .help: SplitHelp(product: product)
        case .removal: SplitRemovalSheet(removal: product.removal, offersConnections: product.sources.count > 1)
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
                if applications { line(L("网络扩展"), service ? L("用来处理你选中的应用和地区。") : L("用来连接你添加的 VPN。"), split.extensionStatus == .enabled) }
                if applications && service {
                    Text("开启前会试着连接 223.5.5.5，确认能直接上网。对方能看到你的公网 IP。").font(.callout).foregroundStyle(SplitStyle.muted)
                }
                if service { line(L("后台服务"), L("只在开启期间添加临时设置，关闭后撤销。"), split.serviceStatus == .enabled) }
                HStack {
                    Text(L("在「\(ApplicationSplit.extensionSettingsPath)」里打开 VPN Splitter。")).foregroundStyle(SplitStyle.muted)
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
            Text(done ? L("已允许") : L("等你允许")).foregroundStyle(done ? SplitStyle.mint : SplitStyle.amber)
        }
    }
}
#endif
