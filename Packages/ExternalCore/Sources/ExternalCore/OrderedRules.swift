// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore
#if os(macOS)
import CryptoKit
#endif

public struct RuleApplication: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let identifier: String
    public init(name: String, identifier: String) { self.name = name; self.identifier = identifier }
    public func rule(_ id: UUID) -> ExternalSavedRule {
        .init(id: id, kind: .application, target: name, applicationIdentifier: identifier)
    }
}

public enum RulePath: String, Codable, Sendable, CaseIterable {
    case direct, vpn
    public var name: String { self == .direct ? SplitLanguage.current.text("直连") : SplitLanguage.current.text("走 VPN") }
    public var action: PolicyAction { self == .direct ? .direct : .vpn }
}

public struct RuleRouting: Codable, Equatable, Sendable {
    public let path: RulePath
    public let application: RuleApplication?
    public init(_ path: RulePath, application: RuleApplication? = nil) {
        self.path = path; self.application = application
    }
}

extension SplitWay {
    public var exception: RulePath { self == .except ? .direct : .vpn }
    public var fallback: RulePath { self == .except ? .vpn : .direct }
}

extension ExternalSavedRule {
    public func path(_ way: SplitWay) -> RulePath { routing?.path ?? way.exception }
    public var sourceApp: RuleApplication? {
        if kind == .application, let applicationIdentifier { return .init(name: target, identifier: applicationIdentifier) }
        return routing?.application
    }
    public var condition: [String] { [sourceApp?.identifier ?? "", kind.rawValue, kind == .application ? "" : target] }
    public func covers(_ other: Self) -> Bool {
        Coverage(self).covers(Coverage(other))
    }
}

/// Static row hints only. An earlier rule for one app never covers a shared target.
private struct Coverage {
    private enum Target {
        case group(GeoSite)
        case app, v4(IPv4CIDR?), v6(IPv6CIDR?), suffix(String, String), exact(ExternalSavedRuleKind, String)
    }
    private let owner: String?
    private let target: Target

    init(_ rule: ExternalSavedRule) {
        owner = rule.sourceApp?.identifier
        switch rule.kind {
        case .geoSite:
            target = GeoSite.find(rule.target).map(Target.group) ?? .exact(rule.kind, rule.target)
        case .application: target = .app
        case .ipCIDR: target = .v4(try? IPv4CIDR(rule.target))
        case .ipCIDR6: target = .v6(try? IPv6CIDR(rule.target))
        case .domainSuffix: target = .suffix(rule.target, "." + rule.target)
        default: target = .exact(rule.kind, rule.target)
        }
    }

    func covers(_ other: Self) -> Bool {
        if let owner, owner != other.owner { return false }
        switch (target, other.target) {
        case (.app, _): return true
        case let (.group(group), .exact(.domain, name)): return group.exact.contains(name) || group.coversSuffix(name)
        case let (.group(group), .suffix(name, _)): return group.coversSuffix(name)
        case let (.group(group), .group(other)):
            return group.id == other.id || (other.suffixes.isSubset(of: group.suffixes) && other.exact.isSubset(of: group.exact))
        case let (.v4(a?), .v4(b?)): return a.prefixLength <= b.prefixLength && a.contains(b.networkAddress)
        case let (.v6(a?), .v6(b?)): return a.prefixLength <= b.prefixLength && a.contains(b.networkAddress)
        case let (.suffix(base, suffix), .suffix(name, _)), let (.suffix(base, suffix), .exact(.domain, name)):
            return name == base || name.hasSuffix(suffix)
        case let (.exact(a, left), .exact(b, right)): return a == b && left == right
        default: return false
        }
    }
}

extension SplitList {
    /// Only earlier rules can cover a row. Parse each enabled target once per
    /// requested prefix and preserve table positions, including disabled gaps.
    public func coveringRows(first count: Int = maximumRules) -> [Int?] {
        let conditions = rules.prefix(max(0, count)).map { $0.enabled ? Coverage($0) : nil }
        return conditions.indices.map { i in
            guard let target = conditions[i] else { return nil }
            return conditions[..<i].firstIndex { $0?.covers(target) == true }
        }
    }

    public func needsOrdering(_ way: SplitWay) -> Bool {
        rules.contains { $0.enabled && ($0.kind == .geoSite || $0.routing?.application != nil || $0.path(way) != way.exception) }
    }
}

#if os(macOS)
/// Compact comparison keys travel only on the transient app/extension channel.
/// The hash avoids plaintext names in that message. It is not a secrecy guarantee.
public enum OrderedRules {
    private struct Line: Codable {
        let a: Int?
        let k: ExternalSavedRuleKind
        let t: String
        let v: Bool
    }

    private static func key(_ name: String) -> String {
        Data(SHA256.hash(data: Data(name.utf8))).base64EncodedString()
    }
    // One comparison token per immutable group. A different catalog cannot
    // silently assign different names to a saved position.
    private static let groups: [String: (token: String, target: OrderedPolicy.Target)] =
        Dictionary(uniqueKeysWithValues: GeoSite.all.map { group in
            let token = key(([group.id] + group.patterns).joined(separator: "\n"))
            let target = OrderedPolicy.Target.websites(suffixes: Set(group.suffixes.map(key)), exact: Set(group.exact.map(key)))
            return (group.id, (token, target))
        })

    public static func names(_ name: String?) -> [String]? {
        guard let name, name.utf8.count <= 254,
              let domain = ExternalSavedRule.normalizedDomainValue(name, suffix: false),
              SplitList.isName(domain), (try? IPv4Address(domain)) == nil else { return nil }
        var labels = domain.split(separator: ".")[...], values = [String]()
        while labels.count >= 2 {
            values.append(key(labels.joined(separator: ".")))
            labels.removeFirst()
        }
        return values
    }

    public static func encode(_ rules: [ExternalSavedRule], way: SplitWay, owners: [String]) throws -> Data {
        let rows = try SplitList(rules: rules).validated().enabledRules.map { item in
            let index = item.sourceApp.flatMap { owners.firstIndex(of: $0.identifier) }
            guard item.sourceApp == nil || index != nil else { throw ExternalProfileError.invalidRules }
            let value: String
            switch item.kind {
            case .geoSite:
                guard let group = groups[item.target] else { throw ExternalProfileError.invalidRules }
                value = group.token
            case .application: value = ""
            case .domain, .domainSuffix: value = key(item.target)
            default: value = item.target
            }
            return Line(a: index, k: item.kind, t: value, v: item.path(way) == .vpn)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    public static func decode(_ data: Data, way: SplitWay, owners: [String], regions: Set<String>) throws -> OrderedPolicy {
        guard data.count <= 32768 else { throw ExternalProfileError.limitExceeded }
        let rows = try JSONDecoder().decode([Line].self, from: data)
        guard (1...SplitList.maximumRules).contains(rows.count) else { throw ExternalProfileError.invalidRules }
        let entries = try rows.map { row -> OrderedPolicy.Entry in
            if let i = row.a, !owners.indices.contains(i) { throw ExternalProfileError.invalidRules }
            let target: OrderedPolicy.Target
            switch row.k {
            case .application:
                guard row.a != nil, row.t.isEmpty else { throw ExternalProfileError.invalidRules }
                target = .any
            case .domain, .domainSuffix:
                guard let bytes = Data(base64Encoded: row.t), bytes.count == 32, bytes.base64EncodedString() == row.t else {
                    throw ExternalProfileError.invalidRules
                }
                target = .site(row.t, descendants: row.k == .domainSuffix)
            case .ipCIDR:
                let block = try IPv4CIDR(row.t)
                guard block.description == row.t else { throw ExternalProfileError.invalidRules }
                target = .ipv4(block)
            case .ipCIDR6:
                let block = try IPv6CIDR(row.t)
                guard ExternalIPv6Target.allowed(block), block.description == row.t else { throw ExternalProfileError.invalidRules }
                target = .ipv6(block)
            case .region:
                guard regions.contains(row.t) else { throw ExternalProfileError.invalidRules }
                target = .region(row.t)
            case .geoSite:
                guard let group = groups.values.first(where: { $0.token == row.t }) else { throw ExternalProfileError.invalidRules }
                target = group.target
            case .domainKeyword: throw ExternalProfileError.invalidRules
            }
            return .init(application: row.a.map { owners[$0] }, target: target, action: row.v ? .vpn : .direct)
        }
        return .init(entries, fallback: way.fallback.action)
    }
}
#endif
