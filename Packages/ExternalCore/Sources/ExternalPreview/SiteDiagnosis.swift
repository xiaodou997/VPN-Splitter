// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation
import PolicyCore

/// An IPv6 literal is a question, never a rule or an instruction to the route service.
enum SiteTarget: Equatable, Sendable {
    case name(String), v4(IPv4Address), v6(IPv6Address)

    init(_ input: String) throws {
        typealias Problem = SiteAnswer.Problem
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 8192 else { throw Problem.invalid }
        if let block = try? IPv4CIDR(text), block.prefixLength < 32 { throw Problem.network }
        if text.contains("/"), (try? IPv6CIDR(text)) != nil { throw Problem.network }
        if let address = try? IPv6Address(text) {
            guard ExternalIPv6PathProbe.canQuery(address) else { throw Problem.unsupported }
            self = .v6(address)
            return
        }
        guard let host = URLComponents(string: text.contains("://") ? text : "https://" + text)?.encodedHost else { throw Problem.invalid }
        if host.hasPrefix("["), host.hasSuffix("]") {
            let literal = String(host.dropFirst().dropLast())
            guard !literal.contains("%") else { throw Problem.unsupported }
            guard let address = try? IPv6Address(literal) else { throw Problem.invalid }
            guard ExternalIPv6PathProbe.canQuery(address) else { throw Problem.unsupported }
            self = .v6(address)
            return
        }
        guard !host.contains(":"), let rule = try? ExternalRuleTransfer.target(host) else { throw Problem.invalid }
        if let block = ExternalSites.block(rule) { self = .v4(block.networkAddress) }
        else if rule.kind == .domain { self = .name(rule.target) }
        else { throw Problem.invalid }
    }

    var rule: ExternalSavedRule? {
        switch self {
        case .name(let name): .init(kind: .domain, target: name)
        case .v4(let ip): .init(kind: .ipCIDR, target: ip.description + "/32")
        case .v6: nil
        }
    }
    var text: String {
        switch self { case .name(let name): name; case .v4(let ip): ip.description; case .v6(let ip): ip.description }
    }
}

/// One family may still supply useful answers when the other resolver stalls.
struct SitePaths<Address: Hashable & Sendable>: Sendable {
    typealias Way = ExternalIPv4PathProbe.Way
    enum Issue: String { case empty = "系统未返回地址", failed = "查询失败", timeout = "查询超时" }
    var issue: Issue?
    var addresses: [Address] = []
    var ways: [Way] = []
    var truncated = false
    var comparison: ExternalIPv6PathProbe.Comparison?

    var systemTitle: String {
        if truncated { return L("仅检查前 32 个地址") }
        switch SiteAnswer.path(ways) {
        case .direct: return L("直接连接")
        case .vpn: return L("走隧道")
        case .unclear:
            if ways.allSatisfy({ $0 == .none }) { return L("没有可用路径") }
            if ways.contains(.unknown) { return L("无法确定") }
            return L("各地址走法不同")
        }
    }

    static func read(_ lookup: () throws -> [Address], _ select: ([Address]) -> [Way]) -> Self {
        var seen = Set<Address>(), values: [Address] = []
        let all: [Address]
        do { all = try lookup() } catch { return .init(issue: .failed) }
        for item in all where seen.insert(item).inserted {
            if values.count == 32 { break }
            values.append(item)
        }
        guard !values.isEmpty else { return .init(issue: .empty) }
        let ways = select(values)
        return .init(addresses: values, ways: ways.count == values.count ? ways : Array(repeating: .unknown, count: values.count),
                     truncated: seen.count > values.count)
    }
}

/// Render the policy's IPv4 explanation separately from the system's two path observations.
struct SiteDiagnosis: Equatable {
    struct Section: Equatable {
        let family: String
        var title: String
        var detail: String = ""
        var rows: [SiteAnswer.Row] = []
        var warning = false
        var list = ""
        var places = ""
        var notes: [String] = []
    }
    let name: String
    var sections: [Section] = []
    var addable = false
    var notice: String?
    var proxy: Bool

    init(_ target: SiteTarget, v4: SitePaths<IPv4Address>?, v6: SitePaths<IPv6Address>?, now: SiteAnswer.Situation) throws {
        name = target.text
        let ordered = SplitList(rules: now.rules).needsOrdering(now.way)
        proxy = now.systemProxy
        if v4?.addresses.isEmpty != false && v6?.addresses.isEmpty != false {
            if v4?.issue == .timeout || v6?.issue == .timeout { throw SiteAnswer.Problem.slow }
            if v4?.issue == .failed || v6?.issue == .failed { throw SiteAnswer.Problem.failed }
            throw SiteAnswer.Problem.unanswered(name)
        }
        if let v4, let rule = target.rule {
            if let issue = v4.issue {
                sections.append(.init(family: "IPv4", title: NSLocalizedString(issue.rawValue, comment: ""), warning: issue != .empty))
            } else {
                var situation = now
                situation.systemProxy = false // Shown once for both families.
                let answer = SiteAnswer(rule, zip(v4.addresses, v4.ways).map { (address: $0, way: $1) }, situation)
                addable = answer.addable
                var section = Section(family: "IPv4", title: v4.systemTitle, detail: answer.reason, rows: answer.rows,
                                      warning: answer.differs || v4.truncated || SiteAnswer.path(v4.ways) == .unclear,
                                      list: answer.list, places: answer.places, notes: answer.notes)
                if let later = answer.later { section.detail += later }
                if v4.truncated { section.detail = L("其余地址的走法尚未确认。") }
                if ordered {
                    section = .init(family: "IPv4", title: v4.systemTitle, detail: L("这里显示代理处理前的选路。请用「规则测试」核对应用和规则顺序。"),
                                    rows: answer.rows, warning: v4.truncated, places: answer.places)
                    addable = false
                }
                sections.append(section)
            }
        }
        if let v6 {
            if let issue = v6.issue {
                sections.append(.init(family: "IPv6", title: NSLocalizedString(issue.rawValue, comment: ""), warning: issue != .empty))
            } else {
                let external = now.source == .app
                let path = SiteAnswer.path(v6.ways)
                let rows = zip(v6.addresses, v6.ways).map { ip, way in
                    let text = if case .tunnel(let id) = way { L("隧道（\(id)）") } else { SiteAnswer.words(way) }
                    return SiteAnswer.Row(address: ip.description, way: text)
                }
                let detail = external ? (now.ipv6Active ? L("这里是代理处理前的系统选路。应用、地区、网站和 IP 规则可能改变实际走法。") :
                    L("VPN 应用模式只分流 IPv4。IPv6 仍按系统原来的方式连接。"))
                    : L("这里只显示系统选路。应用和地区规则、隧道内的处理可能改变实际结果。")
                let places = Set(v6.addresses.compactMap(now.region6)).sorted().map(RegionName.of).joined(separator: L("、"))
                var section = Section(family: "IPv6", title: v6.systemTitle, detail: detail, rows: rows,
                                      warning: path == .unclear || v6.truncated, places: places)
                if ordered, now.ipv6Active || !external {
                    section.list = L("按应用和规则顺序处理，请用「规则测试」核对")
                } else if external, now.on, now.ipv6Active, !v6.truncated {
                    let regions = Set(now.rules.filter { $0.enabled && $0.kind == .region }.map(\.target))
                    let hits = v6.addresses.count { ip in
                        ExternalIPv6Target.allowed(ip) && (now.ipv6Blocks.contains { $0.contains(ip) } ||
                            now.region6(ip).map(regions.contains) == true)
                    }
                    let byApp = now.rules.contains { $0.enabled && $0.kind == .application }
                    section.list = hits == 0 ? (byApp ? L("未匹配 IPv6 目标，还要看发起连接的应用") : L("没有匹配的 IPv6 目标")) :
                        hits == v6.addresses.count ? L("匹配 IPv6 直连规则，出口待验证") : L("部分地址匹配 IPv6 直连规则")
                }
                if external, now.on, !v6.truncated, path == .vpn, let comparison = v6.comparison {
                    switch comparison {
                    case .hasSource: section.detail += L("物理网卡有可选的 IPv6 源地址，尚未验证能否直连。")
                    case .noPath: section.detail += L("物理网卡没有可用的 IPv6 路径。")
                    case .uncertain: section.detail += L("无法确认物理网卡的 IPv6 路径。")
                    }
                }
                sections.append(section)
                if let v4, !v4.truncated, !v6.truncated {
                    switch (SiteAnswer.path(v4.ways), path) {
                    case (.vpn, .direct): notice = L("系统把 IPv4 交给隧道，IPv6 直接连接。")
                    case (.direct, .vpn): notice = L("系统让 IPv4 直接连接，IPv6 走隧道。")
                    default: break
                    }
                }
            }
        }
    }
}
#endif
