// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import PolicyCore

extension SplitProduct {
    var plan: SplitLists.Plan? { lists.lists?.selected(source.rawValue, way) }
    var planName: String { plan?.name ?? (way == .except ? "日常分流" : "仅指定项目走 VPN") }
    var planChoices: [SplitLists.Plan] { lists.lists?.library?.plans ?? [] }
    var canSelectPlan: Bool { editable && current == nil && !lists.busy && !tunnel.locked && power.state == .off }
    var fallbackLabel: String { source == .app ? "跟随原 VPN" : way.fallback.name }
    var ruleGuide: String {
        if effect.ordered {
            if effect.rules.contains(where: { $0.kind == .domain || $0.kind == .domainSuffix }) {
                return way == .except ? "首条匹配生效。无法确定域名且影响走法时，保留原路径。仅试用新连接。" :
                    "首条匹配生效。无法确定域名且影响走法时，可能拒绝这次连接。仅试用新连接。"
            }
            return "首条匹配生效。试用仅处理新的 TCP 和 UDP 连接，实际出口待验证。"
        }
        return "从上往下，首条匹配的规则生效。拖动规则可调整优先级。"
    }
    var headline: SplitSummary {
        var value = summary
        if value.tone == .on && !effect.ordered {
            value.title = source == .app ? "分流已开启" : "VPN 已连接"
        }
        return value
    }
    func choosePlan(_ id: UUID?, way target: SplitWay) throws {
        guard canSelectPlan, obstacle(.init(target)) == nil else { throw ExternalProfileError.busy }
        try lists.update { doc in
            if var library = doc.library {
                if let id, !library.plans.contains(where: { $0.id == id && $0.way == target }) { throw ExternalProfileError.staleRevision }
                library.choices[source.rawValue + "." + target.rawValue] = id
                doc.library = library
            } else if id != nil { throw ExternalProfileError.staleRevision }
        }
        show(target)
    }
    func duplicatePlan(_ name: String, way target: SplitWay, empty: Bool) throws {
        guard canSelectPlan, obstacle(.init(target)) == nil else { throw ExternalProfileError.busy }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 32, !["日常分流", "仅指定项目走 VPN"].contains(name),
              !planChoices.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw ExternalProfileError.invalidName
        }
        let copy: [ExternalSavedRule] = empty ? [] : rules.map { row in
            var item = row
            if way != target { item.routing = .init(row.path(way), application: row.routing?.application) }
            return item
        }
        try lists.update { doc in
            var library = doc.library ?? .init()
            let new = SplitLists.Plan(name, way: target, list: SplitList(rules: copy))
            library.plans.append(new)
            library.choices[source.rawValue + "." + target.rawValue] = new.id
            doc.library = library
        }
        show(target)
    }
    func deletePlan(_ id: UUID) throws {
        guard canSelectPlan, plan?.id == id else { throw ExternalProfileError.busy }
        try lists.update { doc in
            guard var library = doc.library else { throw ExternalProfileError.staleRevision }
            library.plans.removeAll { $0.id == id }
            library.choices = library.choices.filter { $0.value != id }
            doc.library = library.plans.isEmpty ? nil : library
        }
    }

    /// Simulation shares the provider interpreter, without DNS, sockets or history.
    func simulate(application: String, host: String, address: String) throws -> String {
        let active = rules.filter(\.enabled)
        if active.isEmpty { return "没有启用的规则，未匹配时" + fallbackLabel }
        let owners = Array(Set(active.compactMap { $0.sourceApp?.identifier })).sorted()
        let data = try OrderedRules.encode(active, way: way, owners: owners)
        let policy = try OrderedRules.decode(data, way: way, owners: owners, regions: Set(active.filter { $0.kind == .region }.map(\.target)))
        var facts = OrderedPolicy.Input(application: application, names: effect.ordered ? nil : [])
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            guard case .name(let domain) = try SiteTarget(name) else { throw RuleInputError.invalid(name) }
            facts.names = OrderedRules.names(domain)
        }
        let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ip.isEmpty {
            if let v4 = try? IPv4Address(ip) { facts.ipv4 = v4; facts.region = regions?.code(v4) }
            else if let v6 = try? IPv6Address(ip) {
                if source == .app && !tryIPv6 { return "未开启 IPv6 试用，IPv6 仍按系统选路。" }
                facts.ipv6 = v6; facts.region = regions?.code(v6)
            } else { throw RuleInputError.invalid(ip) }
        }
        let result = policy.decide(facts)
        if result.uncertain { return "条件不足，暂时无法判断。请补充网站和目标 IP，并确认地区可识别。" }
        let how = result.action == .direct ? "直连" : source == .app ? "跟随原 VPN" : "走 VPN"
        if let i = result.index, let position = rules.firstIndex(where: { $0.id == active[i].id }) {
            return "第 \(position + 1) 条 · \(active[i].text) → " + how
        }
        return "没有命中规则 → " + how
    }
}
#endif
