// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import SwiftUI
import ExternalCore

/// The one window of the product: which VPN, which way, and what is selected (ADR-EX-UI-05).
struct SplitHome: View {
    private enum Sheet: Identifiable {
        case applications(ExternalSavedRule?), regions, edit(ExternalSavedRule), importing(ExternalRuleTransfer.Incoming)
        case connect(URL?), account(ProfileDraft, connects: Bool), connections, question, help, removal
        var id: String {
            switch self {
            case .applications(let rule): "applications" + (rule?.id.uuidString ?? "")
            case .regions: "regions"
            case .edit(let rule): rule.id.uuidString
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
    @State private var kind: SplitKind
    @State private var sheet: Sheet?
    @State private var text = ""
    @State private var query = ""
    @State private var error: String?
    @State private var removing: ExternalSavedRule?
    @State private var transferring = false
    @State private var targeted = false
    @FocusState private var typing: Bool

    init(product: SplitProduct, kind: SplitKind = .application) {
        self.product = product
        _kind = State(initialValue: kind)
    }

    private var editor: RuleListEditor { product.editor }
    private var editable: Bool { product.editable && !transferring }
    private var entries: [ExternalSavedRule] { product.rules.filter { SplitKind($0.kind) == kind } }
    private var shown: [ExternalSavedRule] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? entries : entries.filter { $0.text.localizedCaseInsensitiveContains(key) || kind == .region && $0.target.caseInsensitiveCompare(key) == .orderedSame }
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
                    hint
                    list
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

    /// Chosen from what is there, and not typed.
    private var picks: Bool { kind == .application || kind == .region }
    private var header: some View {
        let title = product.way.entry + " 的" + (kind == .address ? " " : "") + kind.name
        return HStack(spacing: 12) {
            if product.source == .app { Text(title).font(.system(size: 19, weight: .bold)) } else {
                // The switch and this list belong together, but both lists can be prepared before it is on.
                Menu {
                    ForEach(SplitWay.allCases, id: \.self) { way in
                        Button { product.show(way) } label: {
                            let text = "\(way.entry) 的（\(way.name)）"
                            if way == product.way { Label(text, systemImage: "checkmark") } else { Text(text) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 19, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(SplitStyle.muted)
                    }.contentShape(.rect)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("看哪份清单").accessibilityValue(title)
            }
            Spacer()
            HStack(spacing: 0) {
                ForEach(SplitKind.allCases, id: \.self) { item in
                    let selected = item == kind, count = product.rules.count { $0.enabled && SplitKind($0.kind) == item }
                    Button { kind = item; error = nil; query = "" } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.symbol).font(.system(size: 12.5, weight: .medium))
                            Text(item.name).fontWeight(selected ? .semibold : .medium)
                            Text("\(count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(SplitStyle.tint)
                        }.font(.system(size: 13.5)).foregroundStyle(selected ? SplitStyle.ink : SplitStyle.muted)
                            .padding(.horizontal, 13).frame(height: 30)
                            .background { if selected { RoundedRectangle(cornerRadius: 8).fill(SplitStyle.paper).shadow(color: .black.opacity(0.1), radius: 1.5, y: 1) } }
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel(item.name).accessibilityValue("打开 \(count) 项").accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.fixedSize().padding(3).background(SplitStyle.groove, in: .rect(cornerRadius: 11)).accessibilityElement(children: .contain).accessibilityLabel("选中什么")
            if kind == .application {
                Button("添加应用", systemImage: "plus") { sheet = .applications(nil) }.buttonStyle(SplitPrimaryStyle()).disabled(!editable)
            } else if kind == .region {
                Button("添加地区", systemImage: "plus") { sheet = .regions }.buttonStyle(SplitPrimaryStyle()).disabled(!editable)
            }
        }.frame(height: 38)
    }
    private var hint: some View {
        HStack {
            Text(error ?? explanation).foregroundStyle(error == nil ? SplitStyle.muted : SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if entries.count > 8 {
                TextField("搜索", text: $query).textFieldStyle(.roundedBorder).frame(width: 150)
            }
        }.font(.system(size: 13)).padding(.vertical, 9)
    }
    private var explanation: String {
        let direct = product.way == .except
        guard product.shownIsOn else { return "切换到「\(product.way.name)」后才会使用这份清单。" }
        if kind != .application, let hint = product.ipv6Hint { return hint }
        let place = kind == .address ? "地址" : "网站"
        return switch (kind, direct) {
        case (.application, true): "这些应用的流量直接连接。"
        case (.application, false): "这些应用的流量走 VPN。"
        case (.region, true): "对所有应用生效。服务器在这些地区的，直接连接。"
        case (.region, false): "对所有应用生效。服务器在这些地区的，走 VPN。"
        case (_, true): "对所有应用生效。例如 Chrome 走 VPN，打开这里的\(place)时仍直接连接。"
        case (_, false): "对所有应用生效。任何应用打开这里的\(place)，都走 VPN。"
        }
    }

    private var list: some View {
        ScrollView {
            SplitPanel {
                if !picks { input }
                if shown.isEmpty { empty }
                ForEach(shown) { rule in
                    if !picks || rule.id != shown.first?.id { SplitLine().padding(.leading, 68) }
                    row(rule)
                }
            }.padding(1)
        }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.never) // The list is as wide as what is above it.
    }
    private var input: some View {
        HStack(spacing: 14) {
            SplitIcon(symbol: "plus", size: 38)
            TextField("添加" + kind.name, text: $text,
                      prompt: Text(kind == .site ? "输入网址，例如 example.com 或 *.example.com" : product.addressPrompt).foregroundStyle(SplitStyle.muted))
                .textFieldStyle(.plain).font(.system(size: 15)).focused($typing).onSubmit(add).accessibilityLabel("添加" + kind.name)
            Button("添加", action: add).buttonStyle(SplitQuietStyle()).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(.leading, 16).padding(.trailing, 10).frame(height: 56).disabled(!editable)
    }
    @ViewBuilder private var empty: some View {
        if product.lists.lists == nil {
            if product.lists.busy { ProgressView().padding(30) } else { Text("清单没有载入。").foregroundStyle(SplitStyle.muted).padding(30) }
        } else if !query.isEmpty { Text("没有找到「\(query)」").foregroundStyle(SplitStyle.muted).padding(30) }
        else if kind == .application {
            VStack(spacing: 10) {
                SplitIcon(symbol: "square.grid.2x2", size: 46)
                Text(product.way == .except ? "哪些应用不需要 VPN？" : "哪些应用需要通过 VPN 上网？").font(.system(size: 15, weight: .semibold))
                Text("点「添加应用」，或把应用拖到这里。").foregroundStyle(SplitStyle.muted)
            }.padding(.vertical, 38).frame(maxWidth: .infinity)
        } else if kind == .region {
            VStack(spacing: 10) {
                SplitIcon(symbol: kind.symbol, size: 46)
                Text(product.way == .except ? "连接哪些国家或地区不需要 VPN？" : "连接哪些国家或地区需要 VPN？").font(.system(size: 15, weight: .semibold))
                Text(product.way == .except ? "例如选中国大陆，服务器在国内的网站和应用直接连接，其他的走 VPN。" : "例如选日本，服务器在日本的网站和应用走 VPN，其他的直接连接。")
                    .foregroundStyle(SplitStyle.muted)
            }.padding(.vertical, 38).padding(.horizontal, 20).frame(maxWidth: .infinity)
        } else {
            SplitLine().padding(.leading, 68)
            Text(kind == .site ? "example.com 只代表它自己。要包括所有子域名，请填 *.example.com。" : "可以填 IPv4 地址或网段。VPN 应用也可试用 IPv6 地址或 /64～/128 网段。")
                .foregroundStyle(SplitStyle.muted).padding(.leading, 68).padding(.trailing, 16).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ rule: ExternalSavedRule) -> some View {
        let status = product.status(rule), application = rule.kind == .application
        let title = switch rule.kind {
        case .ipCIDR where rule.target.hasSuffix("/32"): String(rule.target.dropLast(3))
        case .ipCIDR6 where rule.target.hasSuffix("/128"): String(rule.target.dropLast(4))
        default: rule.text
        }
        return HStack(spacing: 14) {
            if application { ExternalAppIcon(identifier: rule.applicationIdentifier) }
            else if rule.kind == .region { SplitCode(code: rule.target) } else { SplitIcon(symbol: SplitKind(rule.kind).symbol, size: 38) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(rule.text)
                if !status.text.isEmpty {
                    HStack(spacing: 6) {
                        if status.tone == .good { Circle().frame(width: 6, height: 6) }
                        Text(status.text).lineLimit(1).truncationMode(.tail)
                    }.font(.system(size: 12.5))
                        .foregroundStyle(status.tone == .attention ? SplitStyle.amber : status.tone == .good ? SplitStyle.mint : SplitStyle.muted)
                }
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 5)
            Toggle(isOn: Binding(get: { rule.enabled }, set: { on in enable(rule, on) })) { EmptyView() }
                .toggleStyle(SplitSwitchStyle()).fixedSize().accessibilityLabel(title)
            Menu {
                if rule.kind != .region {
                    Button(application ? "重新选择应用…" : "编辑…") { sheet = application ? .applications(rule) : .edit(rule) }
                    Divider()
                }
                Button("移除", role: .destructive) { removing = rule }
            } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理 " + title)
        }.padding(.horizontal, 16).frame(height: 59).disabled(!editable)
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
                Menu("导入或导出清单") {
                    Button("导入到「\(product.way.entry)」的清单…") { transfer(importing: true) }
                    Button("导出「\(product.way.entry)」的清单…") { transfer(importing: false) }.disabled(product.rules.isEmpty)
                }.menuStyle(.button).menuIndicator(.hidden).fixedSize().disabled(!editable)
            }
        }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(SplitStyle.muted).frame(height: 52)
    }

    // MARK: Actions

    private func clear() { error = nil; query = ""; text = "" }
    private func attempt(_ work: () throws -> Void) {
        error = nil
        do { try work() } catch { self.error = RuleListEditor.message(error) }
    }
    private func enable(_ rule: ExternalSavedRule, _ on: Bool) { attempt { try editor.enable(rule, on) } }
    private func add() {
        let typed = text
        guard editable, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        attempt {
            kind = try editor.add(typed)
            text = ""
        }
        typing = true
    }
    private func handle(_ request: SplitProduct.Request) {
        switch request {
        case .add(let wanted):
            guard editable, !product.needsFile else { return }
            kind = wanted
            switch wanted {
            case .application: sheet = .applications(nil)
            case .region: sheet = .regions
            case .site, .address: typing = true
            }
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
            attempt { try editor.add(apps); kind = .application }
            return true
        }
        let sites = urls.filter { !$0.isFileURL }.compactMap { $0.host() }
        guard !sites.isEmpty else { return false }
        attempt { kind = try editor.add(sites.joined(separator: "\n")) }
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
        case .applications(let rule):
            let saved = Set(product.rules.filter { $0.id != rule?.id }.compactMap(\.applicationIdentifier))
            ExternalApplicationPicker(choices: ApplicationChoices(saved: saved, single: rule != nil)) { apps in
                guard editable else { throw ExternalProfileError.busy }
                if let rule, let app = apps.first { try editor.replace(rule, with: app) }
                else { try editor.add(apps) }
            }
        case .regions:
            RegionPicker(catalog: product.regions, saved: Set(product.rules.filter { $0.kind == .region }.map(\.target))) { codes in
                guard editable else { throw ExternalProfileError.busy }
                try editor.add(regions: codes)
            }
        case .edit(let rule):
            RuleEditorSheet(title: "编辑", hint: SplitKind(rule.kind) == .address ? "IP 或网段" : "网址", initial: rule.text) { try editor.edit(rule, $0) }
        case .importing(let incoming):
            // A file made from the other list says so, and goes there.
            let way = product.source == .app ? incoming.way ?? product.way : product.way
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
