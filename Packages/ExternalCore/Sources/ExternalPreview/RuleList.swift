// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppCore
import ExternalCore
import PolicyCore
import ProviderConfiguration

/// UI only. Off skips a row and retains its stored route for a later enable.
enum RulePolicy: CaseIterable {
    case direct, vpn, off

    init(path: RulePath, enabled: Bool) {
        self = enabled ? (path == .direct ? .direct : .vpn) : .off
    }

    var path: RulePath? {
        switch self { case .direct: .direct; case .vpn: .vpn; case .off: nil }
    }

    var name: String {
        switch self { case .direct: L("直连"); case .vpn: L("代理"); case .off: L("关闭") }
    }

    var hint: String {
        switch self {
        case .direct: L("匹配时直接连接")
        case .vpn: L("匹配时走 VPN。使用 VPN 应用时跟随原 VPN。")
        case .off: L("跳过这条规则，继续匹配后面的规则")
        }
    }
}

extension ExternalSavedRule {
    func policy(_ way: SplitWay) -> RulePolicy { RulePolicy(path: path(way), enabled: enabled) }
}

/// Independent conditions share one ordered table. Switching the input
/// tab cannot carry an app selection over to a destination.
enum RuleCategory: String, CaseIterable {
    case app = "应用", target = "域名或 IP", region = "国家和地区", geoSite = "网站分类"

    var editTitle: String {
        switch self {
        case .app: L("编辑应用规则")
        case .target: L("编辑域名或 IP 规则")
        case .region: L("编辑国家和地区规则")
        case .geoSite: L("编辑网站分类")
        }
    }

    init(_ kind: SplitKind) {
        self = switch kind { case .application: .app; case .site, .address: .target; case .region: .region; case .geoSite: .geoSite }
    }
}

struct RuleDraft {
    let original: ExternalSavedRule?
    var category: RuleCategory
    var apps: [RuleApplication] = []
    var targets = ""
    var countries: [String] = []
    var group = ""
    var path: RulePath
    private var enabled: Bool
    var policy: RulePolicy {
        get { RulePolicy(path: path, enabled: enabled) }
        set {
            enabled = newValue != .off
            if let route = newValue.path { path = route }
        }
    }

    init(original: ExternalSavedRule?, kind: SplitKind, way: SplitWay) {
        self.original = original
        category = RuleCategory(original.map { SplitKind($0.kind) } ?? kind)
        enabled = original?.enabled ?? true
        path = original?.path(way) ?? way.exception
        guard let original else { return }
        switch category {
        case .app: apps = original.sourceApp.map { [$0] } ?? []
        case .target: targets = original.text
        case .region: countries = [original.target]
        case .geoSite: group = original.target
        }
    }

    var empty: Bool {
        switch category {
        case .app: apps.isEmpty
        case .target: targets.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .region: countries.isEmpty
        case .geoSite: group.isEmpty
        }
    }

    func rows(for way: SplitWay) throws -> [ExternalSavedRule] {
        if let original, category != RuleCategory(SplitKind(original.kind)) { throw ExternalProfileError.invalidRules }
        let items: [ExternalSavedRule]
        switch category {
        case .app: items = apps.map { $0.rule(UUID()) }
        case .geoSite:
            guard GeoSite.find(group) != nil else { throw ExternalProfileError.invalidRules }
            items = [.init(kind: .geoSite, target: group)]
        case .region: items = countries.map { .init(kind: .region, target: $0) }
        case .target: items = try ExternalRuleTransfer.targets(targets)
        }
        guard !items.isEmpty else { throw RuleInputError.empty }
        guard original == nil || items.count == 1 else { throw RuleInputError.editSingle }
        // A previously scoped rule may be edited without granting it to every app.
        let scope = original?.routing?.application
        let routing = scope == nil && path == way.exception ? nil : RuleRouting(path, application: scope)
        return items.map {
            ExternalSavedRule(id: original?.id ?? $0.id, kind: $0.kind, target: $0.target,
                              applicationIdentifier: $0.applicationIdentifier, enabled: enabled, routing: routing)
        }
    }
}

/// Every action is checked and saved whole. Only an explicit move may reorder existing rules.
@MainActor
struct RuleListEditor {
    let lists: SplitListModel
    let way: SplitWay
    let source: SplitSource
    /// The connection whose addresses the list has to fit. Nil for the VPN of another application.
    var metadata: ManagedConnectionMetadata?
    var regions: RegionCatalog?

    private var rules: [ExternalSavedRule] { lists.rules(way, source: source) }

    /// What the VPN in use could never carry out is refused right away.
    func check(_ rules: [ExternalSavedRule]) throws {
        if metadata?.takesEverything == false && SplitList(rules: rules).needsOrdering(way) { throw RuleInputError.orderedRange }
        if rules.contains(where: { $0.kind == .ipCIDR6 }), source != .app || way != .except { throw RuleInputError.ipv6Mode }
        for rule in rules where rule.kind == .region {
            guard regions?.has(rule.target) == true else { throw RuleInputError.region(rule.text) }
            guard way == .except || metadata?.takesEverything ?? true else { throw RuleInputError.regionRange }
        }
        for rule in rules where rule.kind == .ipCIDR {
            guard let metadata else {
                if let block = ExternalSites.block(rule), block.prefixLength < ExternalSites.widestPrefix { throw ExternalSites.Problem.tooWide(rule.target) }
                continue
            }
            _ = try metadata.review(targets: rule.target, scope: way == .except ? .unlisted : .listed)
        }
    }

    /// Append new rows in input order. Re-enabling an existing condition keeps its rank.
    @discardableResult func add(_ text: String) throws -> SplitKind { try add(ExternalRuleTransfer.targets(text)) }
    @discardableResult func add(_ new: [ExternalSavedRule], selectedApplications: Bool = false) throws -> SplitKind {
        guard let first = new.first else { throw RuleInputError.empty }
        try check(new.filter(\.enabled))
        var changed = false
        try lists.edit(way, source: source) { rules in
            for rule in new {
                if let i = rules.firstIndex(where: { Self.same($0, rule) }) {
                    guard rules[i].path(way) == rule.path(way) else { throw RuleInputError.duplicate }
                    if rule.enabled, !rules[i].enabled {
                        if selectedApplications, rule.kind == .application { rules[i].target = rule.target }
                        rules[i].enabled = true; changed = true
                    }
                } else {
                    // Another copy of the same file must not bring the same number twice.
                    let id = rules.contains { $0.id == rule.id } ? UUID() : rule.id
                    rules.append(.init(id: id, kind: rule.kind, target: rule.target, applicationIdentifier: rule.applicationIdentifier,
                                       enabled: rule.enabled, routing: rule.routing))
                    changed = true
                }
            }
            guard rules.count(where: { $0.enabled && $0.kind == .ipCIDR6 }) <= ExternalIPv6Target.maximumManual else { throw RuleInputError.ipv6Limit }
            guard rules.count <= SplitList.maximumRules else { throw RuleInputError.tooMany }
        }
        guard changed else { throw RuleInputError.duplicate }
        return .init(first.kind)
    }
    func add(_ applications: [ExternalInstalledApplication]) throws {
        try add(applications.map {
            try ExternalSavedRule(kind: .application, target: $0.displayName, applicationIdentifier: $0.signingIdentifier).validated()
        })
    }
    func add(regions codes: [String]) throws { try add(codes.map { try ExternalSavedRule(kind: .region, target: $0).validated() }) }
    func edit(_ rule: ExternalSavedRule, _ text: String) throws {
        let new = try ExternalRuleTransfer.target(text)
        guard !rules.contains(where: { $0.id != rule.id && Self.same($0, new) }) else { throw RuleInputError.duplicate }
        if rule.enabled {
            try check([new])
            if new.kind == .ipCIDR6, rule.kind != .ipCIDR6,
               rules.count(where: { $0.enabled && $0.kind == .ipCIDR6 }) >= ExternalIPv6Target.maximumManual { throw RuleInputError.ipv6Limit }
        }
        try change(rule) { $0 = .init(id: rule.id, kind: new.kind, target: new.target, enabled: rule.enabled, routing: rule.routing) }
    }
    func replace(_ rule: ExternalSavedRule, with app: ExternalInstalledApplication) throws {
        guard !rules.contains(where: { $0.id != rule.id && $0.applicationIdentifier == app.signingIdentifier }) else { throw RuleInputError.duplicate }
        try change(rule) { $0.target = app.displayName; $0.applicationIdentifier = app.signingIdentifier }
    }
    func enable(_ rule: ExternalSavedRule, _ on: Bool) throws {
        if on {
            try check([rule])
            if rule.kind == .ipCIDR6, !rule.enabled,
               rules.count(where: { $0.enabled && $0.kind == .ipCIDR6 }) >= ExternalIPv6Target.maximumManual { throw RuleInputError.ipv6Limit }
        }
        try lists.edit(way, source: source) { rules in
            if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i].enabled = on }
        }
    }
    func remove(_ rule: ExternalSavedRule) throws { try lists.edit(way, source: source) { $0.removeAll { $0.id == rule.id } } }

    func save(_ proposed: ExternalSavedRule, replacing old: ExternalSavedRule?) throws {
        var row = try proposed.validated()
        if row.routing?.application == nil && row.routing?.path == way.exception { row.routing = nil }
        if row.enabled { try check([row]) }
        try lists.edit(way, source: source) { items in
            guard !items.contains(where: { $0.id != old?.id && $0.condition == row.condition }) else { throw RuleInputError.duplicate }
            if let old {
                guard row.id == old.id, let i = items.firstIndex(of: old) else { throw ExternalProfileError.staleRevision }
                items[i] = row
            } else {
                items.append(row)
            }
            guard items.count(where: { $0.enabled && $0.kind == .ipCIDR6 }) <= ExternalIPv6Target.maximumManual else {
                throw RuleInputError.ipv6Limit
            }
            if metadata?.takesEverything == false, SplitList(rules: items).needsOrdering(way) { throw RuleInputError.orderedRange }
        }
    }
    func move(_ id: UUID, to target: UUID) throws {
        try lists.edit(way, source: source) { items in
            guard let i = items.firstIndex(where: { $0.id == id }), let j = items.firstIndex(where: { $0.id == target }) else {
                throw ExternalProfileError.staleRevision
            }
            let item = items.remove(at: i)
            items.insert(item, at: j)
        }
    }
    enum Batch {
        case enable(Bool), set(RulePath), remove
    }
    /// Selected IDs may occur in another scheme copied from this one. Both
    /// the plan identity and all rows must still match the selection snapshot.
    func batch(_ operation: Batch, selected: Set<UUID>, in snapshot: SplitList) throws {
        guard !selected.isEmpty, lists.currentList(way, source: source) == snapshot,
              selected.isSubset(of: Set(snapshot.rules.map(\.id))) else { throw ExternalProfileError.staleRevision }
        try lists.edit(way, source: source) { items in
            var result: [ExternalSavedRule] = []
            for var row in items {
                guard selected.contains(row.id) else { result.append(row); continue }
                switch operation {
                case .remove: continue
                case .enable(let enabled): row.enabled = enabled
                case .set(let path):
                    let owner = row.routing?.application
                    row.routing = owner == nil && path == way.exception ? nil : RuleRouting(path, application: owner)
                }
                result.append(try row.validated())
            }
            // Always allow users to remove or disable incompatible rows.
            switch operation {
            case .remove, .enable(false): break
            case .enable(true), .set:
                let active = result.filter(\.enabled)
                try check(active)
                guard active.count(where: { $0.kind == .ipCIDR6 }) <= ExternalIPv6Target.maximumManual else {
                    throw RuleInputError.ipv6Limit
                }
            }
            items = result
        }
    }

    /// One click is one revision and one undo, including off -> a different route.
    func set(_ policy: RulePolicy, for row: ExternalSavedRule) throws {
        guard row.policy(way) != policy else { return }
        guard let path = policy.path else {
            // Turning off must remain possible even if the active plan is incompatible.
            try lists.edit(way, source: source) { items in
                guard let index = items.firstIndex(of: row) else { throw ExternalProfileError.staleRevision }
                items[index].enabled = false
            }
            return
        }
        var next = row
        next.enabled = true
        next.routing = .init(path, application: row.routing?.application)
        try save(next, replacing: row)
    }

    private func change(_ rule: ExternalSavedRule, _ body: (inout ExternalSavedRule) -> Void) throws {
        try lists.edit(way, source: source) { rules in
            guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { throw ExternalProfileError.staleRevision }
            body(&rules[i])
        }
    }
    private static func same(_ a: ExternalSavedRule, _ b: ExternalSavedRule) -> Bool {
        a.condition == b.condition
    }

    static func message(_ error: any Error) -> String {
        if let issues = error as? ApplicationIssues { return issues.message }
        return (error as? ExternalSites.Problem)?.message ?? (error as? ManagedWireGuardInputError)?.consumerMessage ??
            (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? L("没有完成，清单没有改动。请重试。")
    }
}

/// What a row says about its entry right now. Empty when there is nothing worth saying.
struct RuleRowStatus: Equatable {
    enum Tone { case quiet, good, attention, invalid }
    var text = ""
    var tone = Tone.quiet

    /// What the running split next to another VPN knows about one entry.
    struct Live {
        var state = SplitSwitch.State.off
        /// The half that runs this entry is on.
        var running = false
        var followsVPN = false
        var connections = 0
        var ipv6Matches: Int?
        var answers = 0
        /// Nil for an entry that is an address itself.
        var addresses: Int?
        /// For a wildcard: how many names below it are in use, and whether the last one could not be.
        var names: Int?
        var blocked = false
    }

    static func external(_ rule: ExternalSavedRule, _ live: Live) -> Self {
        guard rule.enabled else { return live.state == .on ? .init(text: L("没有选中，走 VPN")) : .init() }
        if let block = ExternalSites.block(rule), block.prefixLength < ExternalSites.widestPrefix {
            return .init(text: L("网段太大，用 VPN 应用时每条最多 /24"), tone: .attention)
        }
        guard live.state == .on else { return .init() }
        guard live.running else { return .init(text: L("没有生效"), tone: .attention) }
        if rule.kind.isProxied {
            if let six = live.ipv6Matches {
                if live.followsVPN { return .init(text: L("跟随其他应用，仍按网站、IP 和地区分流")) }
                if six > 0 { return .init(text: L("IPv6 匹配 \(six) 次，实际出口待验证")) }
                return .init(text: live.connections > 0 ? L("已匹配 IPv4，等待 IPv6 连接") : L("双栈规则已下发，等待新连接"))
            }
            if live.followsVPN { return .init(text: L("跟随原 VPN（在高级设置里选的）")) }
            if live.answers > 0 { return .init(text: L("正在直接连接"), tone: .good) }
            return live.connections > 0 ? .init(text: L("已直接连接，还没有收到回应")) : .init(text: waiting(rule))
        }
        if let names = live.names { return wildcard(names, blocked: live.blocked, way: .except) }
        if let addresses = live.addresses {
            return addresses > 0 ? .init(text: L("正在直接连接"), tone: .good) : .init(text: L("暂时查不到地址"), tone: .attention)
        }
        return .init(text: L("正在直接连接"), tone: .good)
    }

    private static func waiting(_ rule: ExternalSavedRule) -> String { rule.kind == .region ? L("打开那里的网站时生效") : L("等它联网") }

    /// Nothing is known about `*.example.com` until a program asks for a name below it.
    private static func wildcard(_ names: Int, blocked: Bool, way: SplitWay) -> Self {
        let direct = way == .except
        if blocked, names == 0 {
            return .init(text: direct ? L("它的地址不能直接连接，仍走 VPN") : L("它的地址不能走 VPN，仍直接连接"), tone: .attention)
        }
        return names == 0 ? .init(text: L("打开它的网站时生效")) : .init(text: L("正在\(direct ? L("直接连接") : L("走 VPN"))，\(names) 个域名"), tone: .good)
    }

    /// An application or region whose connections the extension passes on, next to the tunnel of a file.
    static func relayed(_ rule: ExternalSavedRule, _ way: SplitWay, _ phase: TunnelApplications.Phase, _ traffic: TunnelApplications.Traffic?) -> Self {
        let direct = way == .except, other = direct ? L("走 VPN") : L("直接连接")
        guard rule.enabled else { return .init(text: L("没有选中，") + other) }
        switch phase {
        case .off, .opening: return .init(text: L("正在开启，现在仍") + other)
        case .closing: return .init()
        case .waiting: return .init(text: L("没有生效，仍\(other)，正在重试"), tone: .attention)
        case .failed: return .init(text: L("没有生效，仍") + other, tone: .attention)
        case .on:
            guard let traffic else { return .init(text: L("正在开启，现在仍") + other) } // Switched on a moment ago.
            if traffic.follows { return .init(text: L("跟随其他应用（在高级设置里选的）")) }
            if traffic.answers > 0 { return .init(text: direct ? L("正在直接连接") : L("正在走 VPN"), tone: .good) }
            return .init(text: traffic.connections > 0 ? L("已\(direct ? L("直接连接") : L("走 VPN"))，还没有收到回应") : waiting(rule))
        }
    }

    /// `run`: what the connection was made with. `site`: what it found out about a website.
    static func managed(_ rule: ExternalSavedRule, _ way: SplitWay, _ source: SplitSource, run: SplitEffect?, connected: Bool,
                        site: ManagedSiteState? = nil) -> Self {
        guard let run else { return .init() }
        let runs = run.key.contains(SplitEffect.key(rule))
        guard runs == rule.enabled else { return .init(text: L("重新连接后生效")) }
        let direct = way == .except
        guard rule.enabled else { return .init(text: direct ? L("没有选中，走 VPN") : L("没有选中，直接连接")) }
        guard connected else { return .init() }
        if rule.kind == .domainSuffix {
            switch site ?? .looking {
            case .used(let names): return wildcard(names, blocked: false, way: way)
            case .looking: return wildcard(0, blocked: false, way: way)
            case .unanswered, .unusable: return wildcard(0, blocked: true, way: way)
            }
        }
        if rule.kind == .domain {
            switch site ?? .looking {
            case .looking: return .init(text: L("正在查地址"))
            case .unanswered: return .init(text: L("查不到地址，没有生效"), tone: .attention)
            case .unusable: return .init(text: direct ? L("它的地址不能直接连接，没有生效") : L("它的地址不能走 VPN，没有生效"), tone: .attention)
            case .used: break
            }
        }
        return .init(text: direct ? L("正在直接连接") : L("正在走 VPN"), tone: .good)
    }
}

/// One line to change.
struct RuleEditorSheet: View {
    let title: String
    let hint: String
    var initial = ""
    let commit: (String) throws -> Void
    @State private var text = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.and.pencil", title: title)
            TextField(hint, text: $text).textFieldStyle(.roundedBorder).controlSize(.large)
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try commit(text); dismiss() } catch { self.error = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }.frame(width: 410).padding(24).onAppear { text = initial }
    }
}

extension ExternalRuleTransfer.Incoming {
    /// Resolve the source list's implicit action before moving it to another default.
    func adapted(to target: SplitWay, plainTextPath: RulePath) -> [ExternalSavedRule] {
        rules.map { row in
            var result = row
            let path = row.routing?.path ?? way?.exception ?? plainTextPath
            let owner = row.routing?.application
            result.routing = owner == nil && path == target.exception ? nil : RuleRouting(path, application: owner)
            return result
        }
    }
}

/// Shows what a file brings before it is added.
struct RuleImportSheet: View {
    @ObservedObject var product: SplitProduct
    let incoming: ExternalRuleTransfer.Incoming
    @State private var path: RulePath
    @State private var error: String?

    init(product: SplitProduct, incoming: ExternalRuleTransfer.Incoming) {
        self.product = product; self.incoming = incoming
        _path = State(initialValue: product.way.exception)
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let way = product.way
            let items = incoming.adapted(to: way, plainTextPath: path)
            let known = product.known(items, way)
            SplitHeading(symbol: "square.and.arrow.down", title: L("导入到「\(product.planName)」"))
            if incoming.way == nil {
                Picker("文本条目的走法", selection: $path) {
                    ForEach(RulePath.allCases, id: \.self) { item in Text(item.name).tag(item) }
                }.pickerStyle(.segmented)
            } else if incoming.way != product.way {
                Text(L("保留文件内各条规则的走法，未匹配时仍") + product.fallbackLabel + L("。")).foregroundStyle(SplitStyle.muted)
            }
            Text(L("共 \(incoming.rules.count) 项，打开 \(incoming.rules.count(where: \.enabled)) 项") + (known > 0 ? L("，其中 \(known) 项已经在清单里。") : "。"))
            List(items) { rule in
                HStack {
                    Image(systemName: SplitKind(rule.kind).symbol).foregroundStyle(SplitStyle.tint).frame(width: 20)
                    Text((rule.routing?.application.map { $0.name + " · " } ?? "") + rule.text).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(rule.enabled ? rule.path(way).name : L("关闭")).foregroundStyle(SplitStyle.muted)
                }
            }.frame(height: 210).scrollContentBackground(.hidden).background(SplitStyle.background, in: .rect(cornerRadius: 12))
            Text("新规则加到末尾。已有规则保留原位置，导入的启用项会重新打开。").foregroundStyle(SplitStyle.muted)
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("加到清单") {
                    do { try product.editor.add(items); dismiss() } catch { self.error = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle())
            }
        }.frame(width: 430).padding(24)
            .onChange(of: product.source) { dismiss() }
            .onChange(of: product.plan?.id) { dismiss() }
    }
}
#endif
