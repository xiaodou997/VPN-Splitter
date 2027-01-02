// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import PolicyCore

extension Array where Element == ExternalSavedRule {
    /// Only suggest review when no later opposing rule could select this
    /// application. Removing a row can still change the execution mechanism.
    func canReviewDefaultApp(_ rule: Element) -> Bool {
        guard rule.enabled, rule.kind == .application, rule.path(.except) == .vpn,
              let owner = rule.applicationIdentifier, let index = firstIndex(of: rule) else { return false }
        return !self[(index + 1)...].contains {
            $0.enabled && $0.path(.except) == .direct &&
            ($0.sourceApp == nil || $0.sourceApp?.identifier == owner)
        }
    }
}

extension SplitProduct {
    var plan: SplitLists.Plan? { lists.lists?.selected(source.rawValue, way) }
    var planName: String { plan?.name ?? (way == .except ? L("日常分流") : L("仅指定项目走 VPN")) }
    var planChoices: [SplitLists.Plan] { lists.lists?.library?.plans ?? [] }
    var canSelectPlan: Bool { editable && current == nil && !lists.busy && !connections.busy && !tunnel.locked && power.state == .off }
    var fallbackLabel: String { source == .app ? L("跟随原 VPN") : way.fallback.name }
    var ruleGuide: String {
        if webApplies {
            return tryIPv6 ? L("自动识别 IPv4 和 IPv6 网页域名。可在「连接与规则」查看计数。") :
                L("自动识别 IPv4 网页域名。可在「连接与规则」查看计数。")
        }
        if effect.ordered {
            if effect.rules.contains(where: { $0.kind == .geoSite || $0.kind == .domain || $0.kind == .domainSuffix }) {
                return way == .except ? L("从上到下，首条匹配生效。若缺少域名且影响判断，保留原路径。") :
                    L("从上到下，首条匹配生效。若缺少域名且影响判断，可能拒绝连接。")
            }
            return L("从上到下，首条匹配生效。仅处理新的 TCP 和 UDP 连接。")
        }
        return L("从上往下，首条匹配的规则生效。拖动规则可调整优先级。")
    }
    var headline: SplitSummary {
        var value = summary
        if needsReconnection {
            value.title = L("等待重新连接")
            value.detail = L("新规则已保存，当前连接仍按原方案运行")
            value.tone = .attention
        } else if value.tone == .on && !effect.ordered {
            value.title = source == .app ? L("分流已开启") : L("VPN 已连接")
        }
        return value
    }
    func choosePlan(_ id: UUID?, way target: SplitWay) throws {
        guard canSelectPlan, obstacle(.init(target)) == nil else { throw ExternalProfileError.busy }
        if let doc = lists.lists {
            let list = id.flatMap { key in planChoices.first { $0.id == key && $0.way == target }?.list } ?? doc[target]
            try checkForPlan(list.rules, way: target)
        }
        try lists.update { doc in
            if var library = doc.library {
                if let id, !library.plans.contains(where: { $0.id == id && $0.way == target }) { throw ExternalProfileError.staleRevision }
                library.choices[source.rawValue + "." + target.rawValue] = id
                doc.library = library
            } else if id != nil { throw ExternalProfileError.staleRevision }
        }
        show(target)
    }
    func checkForPlan(_ rows: [ExternalSavedRule], way target: SplitWay) throws {
        guard obstacle(.init(target)) == nil else { throw ExternalProfileError.invalidRules }
        let enabled = rows.filter(\.enabled)
        try RuleListEditor(lists: lists, way: target, source: source, metadata: editor.metadata, regions: regions).check(enabled)
        guard enabled.count(where: { $0.kind == .ipCIDR6 }) <= ExternalIPv6Target.maximumManual else { throw RuleInputError.ipv6Limit }
    }

    private func planTitle(_ raw: String, except id: UUID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 32, !["日常分流", "仅指定项目走 VPN", "Everyday", "Selected Traffic Only"].contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }),
              !planChoices.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw ExternalProfileError.invalidName
        }
        return name
    }

    func renamePlan(_ id: UUID, name raw: String) throws {
        guard canSelectPlan else { throw ExternalProfileError.busy }
        let name = try planTitle(raw, except: id)
        try lists.update { doc in
            guard var library = doc.library, let i = library.plans.firstIndex(where: { $0.id == id }) else {
                throw ExternalProfileError.staleRevision
            }
            let old = library.plans[i]
            library.plans[i] = .init(name, way: old.way, list: old.list)
            doc.library = library
        }
    }

    func users(of item: SplitLists.Plan) -> [SplitSource] {
        SplitSource.allCases.filter { lists.lists?.selected($0.rawValue, item.way)?.id == item.id }
    }

    func duplicatePlan(_ raw: String, way target: SplitWay, empty: Bool, from original: SplitLists.Plan? = nil) throws {
        guard canSelectPlan, obstacle(.init(target)) == nil else { throw ExternalProfileError.busy }
        let name = try planTitle(raw)
        if let original, !planChoices.contains(original), lists.lists?[original.way] != original.list {
            throw ExternalProfileError.staleRevision
        }
        let way = original?.way ?? self.way
        var duplicate = empty ? SplitList() : (original?.list ?? lists.currentList(way, source: source) ?? SplitList()).duplicate()
        let copy: [ExternalSavedRule] = duplicate.rules.map { row in
            var item = row
            if way != target { item.routing = .init(row.path(way), application: row.routing?.application) }
            return item
        }
        duplicate.rules = copy
        try checkForPlan(copy, way: target)
        try lists.update { doc in
            var library = doc.library ?? .init()
            let new = SplitLists.Plan(name, way: target, list: duplicate)
            library.plans.append(new)
            library.choices[source.rawValue + "." + target.rawValue] = new.id
            doc.library = library
        }
        show(target)
    }
    func deletePlan(_ id: UUID) throws {
        guard canSelectPlan, let item = planChoices.first(where: { $0.id == id }), users(of: item).isEmpty else {
            throw ExternalProfileError.busy
        }
        try lists.update { doc in
            guard var library = doc.library else { throw ExternalProfileError.staleRevision }
            library.plans.removeAll { $0.id == id }
            library.choices = library.choices.filter { $0.value != id }
            doc.library = library.plans.isEmpty ? nil : library
        }
    }

    func simulate(application: String, host: String, address: String) throws -> String {
        try trace(.init(application: application, host: host, address: address)).message
    }

    /// Positions always refer to the full table, never the compressed provider indices.
    func trace(_ input: SimulationInput, reordering: RuleReorder? = nil) throws -> RuleTrace {
        if let reordering { try reordering.validate(self) }
        let active = (reordering?.rows ?? rules).enumerated().filter { $0.element.enabled }
        let ordered = effect.ordered
        var facts = OrderedPolicy.Input(application: input.application, names: ordered ? nil : [])
        let name = input.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            guard case .name(let domain) = try SiteTarget(name), let names = OrderedRules.names(domain) else {
                throw RuleInputError.invalid(name)
            }
            facts.names = names
        }
        let ip = input.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ip.isEmpty {
            if let v4 = try? IPv4Address(ip) { facts.ipv4 = v4; facts.region = regions?.code(v4) }
            else if let v6 = try? IPv6Address(ip) {
                if source == .app && !tryIPv6 { return RuleTrace(L("未开启 IPv6 分流，IPv6 仍按系统选路。")) }
                facts.ipv6 = v6; facts.region = regions?.code(v6)
            } else { throw RuleInputError.invalid(ip) }
        }
        if !input.region.isEmpty {
            guard regions?.has(input.region) == true else { throw RuleInputError.region(input.region) }
            facts.region = input.region
        }
        let rows = active.map(\.element)
        guard !rows.isEmpty else { return RuleTrace(L("没有启用的规则，未匹配时") + fallbackLabel, path: way.fallback) }
        let owners = Array(Set(rows.compactMap { $0.sourceApp?.identifier })).sorted()
        let data = try OrderedRules.encode(rows, way: way, owners: owners)
        let policy = try OrderedRules.decode(data, way: way, owners: owners, regions: Set(rows.filter { $0.kind == .region }.map(\.target)))
        let result = policy.decide(facts), flags = policy.matches(facts)
        let matches = flags.indices.compactMap { i -> RuleTrace.Hit? in
            guard flags[i] == true else { return nil }
            return .init(index: active[i].offset, rule: rows[i])
        }
        let missing = flags.prefix(result.index ?? flags.count).firstIndex { $0 == nil }
        let winner = result.certainIndex.map { rows[$0].id }
        let path: RulePath? = result.uncertain ? nil : result.action == .direct ? .direct : .vpn
        let how = path == .direct ? L("直连") : source == .app ? L("跟随原 VPN") : L("走 VPN")
        let message: String
        if result.uncertain {
            // Identify the earliest unknown condition that could actually change the route.
            let limit = flags.firstIndex(of: true) ?? flags.count
            let known = matches.first?.rule.path(way) ?? way.fallback
            if let i = flags.indices.prefix(limit).first(where: { flags[$0] == nil && rows[$0].path(way) != known }) {
                let needed: String
                switch rows[i].kind {
                case .ipCIDR, .ipCIDR6: needed = L("请补充目标 IP。")
                case .region: needed = L("请补充目标 IP 或目的地区。")
                default: needed = L("请补充访问域名。")
                }
                message = L("第 \(active[i].offset + 1) 条缺少信息。") + needed
            } else { message = L("请补充域名、IP 或地区。") }
        } else if missing != nil {
            message = L("部分条件未知，无法确认首条命中。预计") + how
        } else if let hit = matches.first {
            message = L("第 \(hit.index + 1) 条 · \(hit.rule.text) → ") + how
        } else { message = L("没有命中规则 → ") + how }
        // A name entered in the tester can be absent on the real flow. A later
        // IP or region may still settle the path even when the row is unknown.
        var withoutName = facts
        withoutName.names = nil
        let needsHostname = ordered && !name.isEmpty && !result.uncertain && policy.decide(withoutName).uncertain
        return RuleTrace(message, path: path, hits: matches, winner: winner, region: facts.region,
                         needsHostname: needsHostname)
    }
}

struct SimulationInput: Equatable {
    var application = ""
    var host = ""
    var address = ""
    var region = ""
}

struct RuleTrace {
    struct Hit: Identifiable {
        let index: Int
        let rule: ExternalSavedRule
        var id: UUID { rule.id }
    }
    let message: String
    let path: RulePath?
    let hits: [Hit]
    let winner: UUID?
    let region: String?
    let needsHostname: Bool
    init(_ message: String, path: RulePath? = nil, hits: [Hit] = [], winner: UUID? = nil, region: String? = nil,
         needsHostname: Bool = false) {
        self.message = message; self.path = path; self.hits = hits; self.winner = winner; self.region = region
        self.needsHostname = needsHostname
    }
}
#endif
