// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import SwiftUI
import ExternalCore

/// One window with the VPN source, power switch and the chosen plan (ADR-RULE-ORDER-01).
struct SplitHome: View {
    private enum Sheet: Identifiable {
        case compose(ExternalSavedRule?, SplitKind), simulate, plan, importing(ExternalRuleTransfer.Incoming)
        case connect(URL?), account(ProfileDraft, connects: Bool), connections, question, help, removal
        var id: String {
            switch self {
            case .compose(let rule, _): "compose" + (rule?.id.uuidString ?? "")
            case .simulate: "simulate"
            case .plan: "plan"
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
    @Environment(\.openSettings) private var openSettings
    @AppStorage("splitSettingsTab") private var settingsTab = SplitSettingsTab.general.rawValue
    @State private var sheet: Sheet?
    @State private var deleting: SplitLists.Plan?
    @State private var query = ""
    @State private var error: String?
    @State private var removing: ExternalSavedRule?
    @State private var transferring = false
    @State private var targeted = false


    private var editor: RuleListEditor { product.editor }
    private var editable: Bool { product.editable && !transferring }
    private var shown: [ExternalSavedRule] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return product.rules.filter {
            key.isEmpty || $0.text.localizedCaseInsensitiveContains(key) || $0.target.localizedCaseInsensitiveContains(key)
                || $0.sourceApp?.name.localizedCaseInsensitiveContains(key) == true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SplitHero(product: product, help: { sheet = .help }, settings: { settings(.general) }, open: handle)
            SplitModeSwitch(product: product).padding(.top, -35).zIndex(1)
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    if product.power.state == .asking || product.tunnel.phase == .authorizing {
                        SplitPermissionCard(split: product.split, applications: product.power.state != .asking || product.needsProxy,
                                            service: product.power.state == .asking).padding(.bottom, 12)
                    }
                    messages
                }.padding(.top, 20)
                if product.needsFile { chooser } else {
                    header.padding(.top, 2)
                    list
                    fallback
                }
                footer
            }.padding(.horizontal, 36).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 780, minHeight: 680).background(SplitStyle.background).tint(SplitStyle.tint)
        .dropDestination(for: URL.self) { urls, _ in _ = dropped(urls) }
        .task { await product.split.refreshExtensionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await product.split.refreshExtensionStatus() }
        }
        .onChange(of: product.request, initial: true) { _, request in
            guard let request else { return }
            product.request = nil
            handle(request)
        }
        .onAppear { if product.removal.locked { sheet = .removal } } // The window was closed meanwhile.
        .onChange(of: product.source) { clear() }
        .onChange(of: product.way) { clear() }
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
                SplitNotice(text: product.notice?.text ?? "上次留下的临时设置还没有清理。", warning: true)
                Button("检查并清理") { product.power.recover() }.buttonStyle(SplitPrimaryStyle())
            }.padding(.bottom, 14)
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("分流规则").font(.system(size: 19, weight: .bold))
                Menu {
                    ForEach(SplitWay.allCases, id: \.self) { way in
                        if product.obstacle(.init(way)) == nil {
                            Section(way.name) {
                                Button(way == .except ? "日常分流" : "仅指定项目走 VPN") { attempt { try product.choosePlan(nil, way: way) } }
                                ForEach(product.planChoices.filter { $0.way == way }) { item in
                                    Button(item.name) { attempt { try product.choosePlan(item.id, way: way) } }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("新建或复制方案…") { sheet = .plan }
                    if let plan = product.plan {
                        Button("删除当前方案…", role: .destructive) { deleting = plan }
                    }
                } label: { Label(product.planName, systemImage: "square.stack.3d.up") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(!product.canSelectPlan)
                    .help("关闭后可以切换方案。同一个方案的改动会共享。")
                Spacer()
                if product.rules.count > 6 || !query.isEmpty {
                    TextField("搜索规则", text: $query).textFieldStyle(.roundedBorder).frame(width: 130)
                }
                Button("试算", systemImage: "arrow.triangle.branch") { sheet = .simulate }
                    .buttonStyle(SplitQuietStyle()).disabled(product.rules.isEmpty)
                Button("添加规则", systemImage: "plus") { sheet = .compose(nil, .application) }
                    .buttonStyle(SplitPrimaryStyle()).disabled(!editable)
            }.frame(height: 38)
            Text(error ?? (query.isEmpty ? product.ruleGuide : "搜索不改变匹配顺序。清空搜索后可移动规则。"))
                .font(.system(size: 13)).foregroundStyle(error == nil ? SplitStyle.muted : SplitStyle.amber)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.bottom, 10)
        .alert("删除规则方案？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { plan in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { attempt { try product.deletePlan(plan.id) } }
        } message: { plan in Text("使用「" + plan.name + "」的连接会切回原来的基础方案。") }
    }

    private var list: some View {
        let rules = product.rules
        return ScrollView {
            SplitPanel {
                if shown.isEmpty {
                    if product.lists.lists == nil { ProgressView().padding(30) }
                    else if !query.isEmpty { Text("没有找到匹配的规则").foregroundStyle(SplitStyle.muted).padding(24) }
                    else {
                        VStack(spacing: 8) {
                            SplitIcon(symbol: "arrow.triangle.branch", size: 40)
                            Text("先添加一条规则").font(.system(size: 15, weight: .semibold))
                            Text(product.way == .except ? "例如，让微信直连，其他应用继续走 VPN。" : "例如，只让浏览器通过 VPN 连接。")
                                .foregroundStyle(SplitStyle.muted)
                        }.frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }
                ForEach(shown) { rule in
                    if let i = rules.firstIndex(where: { $0.id == rule.id }) {
                        if rule.id != shown.first?.id { SplitLine().padding(.leading, 72) }
                        OrderedRuleRow(rule: rule, index: i, way: product.way, status: product.status(rule),
                            canMove: query.isEmpty, count: rules.count,
                            toggle: { enable(rule, $0) }, edit: { sheet = .compose(rule, SplitKind(rule.kind)) },
                            remove: { removing = rule }, change: { path in attempt { try editor.set(path, for: rule) } },
                            move: { offset in
                                if rules.indices.contains(i + offset) { attempt { try editor.move(rule.id, to: rules[i + offset].id) } }
                            })
                            .dropDestination(for: String.self) { items, _ in
                                guard editable, query.isEmpty, items.count == 1, let id = UUID(uuidString: items[0]),
                                      rules.contains(where: { $0.id == id }) else { return false }
                                attempt { try editor.move(id, to: rule.id) }
                                return true
                            }.disabled(!editable)
                    }
                }
            }.padding(1)
        }.scrollBounceBehavior(.basedOnSize)
    }

    private var fallback: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.turn.down.right")
            Text("未匹配的连接").fontWeight(.medium)
            Spacer()
            if product.source == .app || product.obstacle(.except) != nil {
                Label(product.fallbackLabel, systemImage: "lock").help(product.obstacle(product.source == .app ? .only : .except) ?? "")
            } else {
                Menu(product.fallbackLabel) {
                    ForEach(SplitWay.allCases, id: \.self) { way in
                        Button("切换到「" + way.name + "」方案") { product.show(way); clear() }
                    }
                    Button("复制规则并选择默认走法…") { sheet = .plan }
                }.menuStyle(.borderlessButton).fixedSize().disabled(!product.canSelectPlan)
            }
        }.font(.system(size: 13)).foregroundStyle(SplitStyle.muted).padding(.horizontal, 16).frame(height: 40)
            .background(SplitStyle.groove, in: .rect(cornerRadius: 12)).padding(.top, 8)
    }

    private var chooser: some View {
        VStack(spacing: 7) {
            SplitIcon(symbol: "doc", size: 52).padding(.bottom, 6)
            Text("把 \(product.source.fileExtension) 文件拖到这里").font(.system(size: 17, weight: .semibold))
            Text("文件由 VPN 提供方给你，只保存在这台 Mac。").foregroundStyle(SplitStyle.muted).padding(.bottom, 10)
            Button("选择文件…") { sheet = .connect(nil) }.buttonStyle(SplitPrimaryStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SplitStyle.tint.opacity(targeted ? 0.2 : 0.1), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(SplitStyle.tint.opacity(targeted ? 1 : 0.5), style: .init(lineWidth: 1.5, dash: [6, 5])))
            .dropDestination(for: URL.self) { urls, _ in dropped(urls) } isTargeted: { targeted = $0 }
            .padding(.top, 14)
    }

    private var footer: some View {
        HStack {
            Button("查网站走哪条路", systemImage: "magnifyingglass") { sheet = .question }
            Spacer()
            if !product.needsFile {
                Menu("导入或导出规则") {
                    Button("导入规则…") { transfer(importing: true) }
                    Button("导出当前规则…") { transfer(importing: false) }.disabled(product.rules.isEmpty)
                }.menuStyle(.button).menuIndicator(.hidden).fixedSize().disabled(!editable)
            }
        }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(SplitStyle.muted).frame(height: 52)
    }

    // MARK: Actions

    private func clear() { error = nil; query = "" }
    private func attempt(_ work: () throws -> Void) {
        error = nil
        do { try work() } catch { self.error = RuleListEditor.message(error) }
    }
    private func enable(_ rule: ExternalSavedRule, _ on: Bool) { attempt { try editor.enable(rule, on) } }
    private func handle(_ request: SplitProduct.Request) {
        switch request {
        case .add(let wanted):
            guard editable, !product.needsFile else { return }
            sheet = .compose(nil, wanted)
        case .question: sheet = .question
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
        guard let url = ConnectionImportSheet.panel("选择添加这个连接时用的 .conf 文件").first else { return }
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
        let apps = urls.compactMap(ExternalApplicationCatalog.dropped)
        if !apps.isEmpty {
            attempt { try editor.add(apps) }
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
        case .compose(let rule, let choice):
            OrderedRuleEditor(product: product, original: rule, kind: choice) { query = ""; error = nil }
        case .simulate: RuleSimulation(product: product)
        case .plan: PlanEditor(product: product)
        case .importing(let incoming):
            // A file made from the other list says so, and goes there.
            let way = incoming.rules.contains { $0.routing != nil } || product.source == .app ? incoming.way ?? product.way : product.way
            RuleImportSheet(incoming: incoming, way: way, known: product.known(incoming.rules, way)) { try product.bring(incoming.rules, to: way) }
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
                if applications { line("网络扩展", service ? "用来处理你选中的应用和地区。" : "用来连接你添加的 VPN。", split.extensionStatus == .enabled) }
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
#endif
