// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// What uses the tunnel. The rest stays direct.
public enum ManagedTrafficScope: Sendable, CaseIterable {
    /// `listed`: only what the list names. `unlisted`: everything but that, which may be nothing.
    /// `applications`: everything the selected applications send. The system tells them
    /// apart, so the archive only says that it has to.
    /// `relayed`: nothing by its address. The proxy of the same extension passes in what belongs
    /// there, such as the connections to a country (ADR-RULE-GEO-01).
    case listed, unlisted, applications, relayed

    var schema: String {
        switch self {
        case .listed: "managed-ipv4-include-draft-v1"
        case .unlisted: "managed-ipv4-bypass-draft-v1"
        case .applications: "managed-applications-draft-v1"
        case .relayed: "managed-relayed-draft-v1"
        }
    }
    /// A list with websites. An extension that does not know them refuses it and leaves none out.
    fileprivate var schemaWithSites: String? {
        switch self {
        case .listed: "managed-include-draft-v2"
        case .unlisted: "managed-bypass-draft-v2"
        case .applications, .relayed: nil
        }
    }
    /// What is not named stays outside the tunnel.
    var staysDirect: Bool { self == .listed || self == .relayed }
    fileprivate var list: String { staysDirect ? "vpnCIDRs" : "directCIDRs" }
    fileprivate var action: String { staysDirect ? "DIRECT" : "VPN" }
    /// How many entries of both kinds.
    fileprivate var count: ClosedRange<Int> {
        switch self {
        case .listed: 1...ManagedWireGuardInput.maximumRules
        case .unlisted: 0...ManagedWireGuardInput.maximumRules
        case .applications, .relayed: 0...0
        }
    }
}

/// A list as it reaches the extension: written addresses, and websites whose addresses the
/// extension finds out while it runs (ADR-MG-RULE-01).
public struct ManagedTrafficRules: Equatable, Sendable {
    public static let maximumSites = 32
    public let scope: ManagedTrafficScope
    /// The written addresses alone.
    public let policy: IPv4Policy
    public let sites: [String]
    /// Without their `*.`: the names themselves and everything below them (ADR-RULE-WILD-01).
    public let wildcards: [String]
    /// The list alone gives the tunnel nothing to do, and yet it has to be there.
    public var standsAlone: Bool { scope == .relayed }
    /// There is something for this tunnel, or it is needed without: `policy` with the websites found so far.
    public func suffices(_ policy: IPv4Policy, resolvers: [IPv4Address]) -> Bool {
        policy.defaultAction == .vpn || !policy.rules.isEmpty || !resolvers.isEmpty || !wildcards.isEmpty || standsAlone
    }
    /// Every website as the list writes it, in the order of a report.
    public var entries: [String] { sites + wildcards.map { "*." + $0 } }
    /// What the system has to look up elsewhere when the VPN's resolver answers for the list.
    public var domains: [String] { sites + wildcards.filter { !sites.contains($0) } }

    /// One name in the only spelling the archive takes. Neither an address nor a web link.
    public static func isSite(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        return text.utf8.count <= 253 && labels.count > 1 && labels.last!.utf8.contains { (97...122).contains($0) } && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }

    /// `*.` and a name.
    static func wildcard(_ text: String) -> String? {
        text.hasPrefix("*.") && isSite(String(text.dropFirst(2))) ? String(text.dropFirst(2)) : nil
    }
    static func isEntry(_ text: String) -> Bool { isSite(text) || wildcard(text) != nil }

    private var written: [IPv4CIDR] {
        policy.rules.compactMap { if case .ipv4(let cidr) = $0.match { cidr } else { nil } }
    }

    /// The offered resolvers that this connection uses: for every name when all traffic goes
    /// through the VPN, otherwise only for the websites of the list. One that is reached outside
    /// the tunnel here, or that a peer does not accept, cannot be used through it.
    /// `ranges`: what the WireGuard peers accept, nil where the protocol has no such limit.
    public func resolvers(_ offered: [String], direct: [IPv4CIDR], ranges: [IPv4CIDR]? = nil) -> [IPv4Address] {
        guard policy.defaultAction == .vpn || !entries.isEmpty else { return [] }
        let outside = policy.defaultAction == .vpn ? direct + written : direct
        var result: [IPv4Address] = []
        for text in offered where ManagedWireGuardInput.isUnicast(text) {
            guard let address = try? IPv4Address(text), !result.contains(address), !outside.contains(where: { $0.contains(address) }),
                  ranges?.contains(where: { $0.contains(address) }) ?? true else { continue }
            result.append(address)
        }
        return result
    }

    /// Which addresses of a website can go the way the list says.
    public struct Filter: Equatable, Sendable {
        fileprivate let listed: Bool
        public let direct: [IPv4CIDR], ranges: [IPv4CIDR]?
        fileprivate let resolvers: [IPv4Address]
        public func accepts(_ address: IPv4Address) -> Bool {
            guard !ManagedTrafficRules.neverUsed.contains(where: { $0.contains(address) }) else { return false }
            guard listed else { return !resolvers.contains(address) }
            return !direct.contains { $0.contains(address) } && ranges?.contains { $0.contains(address) } ?? true
        }
        public func accepts(_ address: IPv6Address) -> Bool { ManagedIPv6Gate.isRoutable(address) }
    }
    public func filter(direct: [IPv4CIDR], resolvers: [IPv4Address], ranges: [IPv4CIDR]? = nil) -> Filter {
        .init(listed: scope == .listed, direct: direct, ranges: ranges, resolvers: resolvers)
    }

    /// The written addresses and what the websites stand for now. An address that cannot be used
    /// as the list says is left out: answers change at any time and must not end a connection.
    /// `direct` never enters the tunnel, `resolvers` always do. `ranges6`: what the VPN carries of
    /// IPv6. The IPv6 addresses of the websites get routes either way, against the default.
    public func resolved(_ answers: ManagedSiteAnswers, wild: ManagedWildcardAnswers = .init(), filter: Filter,
                         ranges6: [IPv6CIDR]) -> (policy: IPv4Policy, sites6: [IPv6Address], sites: [ManagedSiteState]) {
        let own = written
        var added: [IPv4Address] = [], sites6: Set<IPv6Address> = []
        func add(_ usable: [IPv4Address], _ routed: [IPv6Address]) {
            for address in usable where !added.contains(address) && !own.contains(where: { $0.contains(address) }) { added.append(address) }
            sites6.formUnion(routed)
        }
        // What the VPN refuses is routed into the tunnel, but does not make the website work.
        func works(_ address: IPv6Address) -> Bool { scope != .listed || ranges6.contains { $0.contains(address) } }
        var states = sites.map { site -> ManagedSiteState in
            guard let known = answers.ipv4.addresses(site), let known6 = answers.ipv6.addresses(site) else { return .looking }
            guard !known.isEmpty || !known6.isEmpty else { return .unanswered }
            let usable = known.filter(filter.accepts), routed = known6.filter(filter.accepts)
            add(usable, routed)
            let count = usable.count + routed.count(where: works)
            return count == 0 ? .unusable : .used(count)
        }
        let given = wild.ipv4.addresses.filter(filter.accepts), given6 = wild.ipv6.addresses.filter(filter.accepts)
        add(given, given6)
        let good = Set(given), good6 = Set(given6.filter(works))
        states += wildcards.map { base in
            let names = wild.ipv4.names(of: base, in: wildcards).filter { !$0.value.isDisjoint(with: good) }.keys
            let names6 = wild.ipv6.names(of: base, in: wildcards).filter { !$0.value.isDisjoint(with: good6) }.keys
            let count = Set(names).union(names6).count
            return count > 0 ? .used(count) : wild.blocked.contains(base) ? .unusable : .looking
        }
        let rules = added.sorted().enumerated().compactMap { index, address in
            (try? IPv4CIDR(address: address, prefixLength: 32)).map {
                PolicyRule(id: "site-\(index + 1)", match: .ipv4($0), action: scope == .listed ? .vpn : .direct)
            }
        }
        return (IPv4Policy(defaultAction: policy.defaultAction, rules: policy.rules + rules), sites6.sorted(), states)
    }
    /// The last one is what other tunnels hand out in place of a real address (fake-ip).
    fileprivate static let neverUsed = (ManagedWireGuardInput.reservedRanges + ["198.18.0.0/15"]).compactMap { try? IPv4CIDR($0) }
}

/// The archive keeps the binary plist of 08C. A list without websites is written byte for byte as before.
extension ManagedWireGuardInput {
    public static func encodeIncludePolicy(_ text: String) throws -> Data { try encodePolicy(text, scope: .listed) }

    /// One IPv4 network or website per line. Canonicalization is limited to these, never to
    /// the interface's host address, protocol AllowedIPs, endpoint or key bytes.
    public static func encodePolicy(_ text: String, scope: ManagedTrafficScope) throws -> Data {
        let entries = try lines(text, scope)
        var sites: [String] = []
        for site in entries where ManagedTrafficRules.isEntry(site) && !sites.contains(site) { sites.append(site) }
        guard sites.count(where: ManagedTrafficRules.isSite) <= ManagedTrafficRules.maximumSites else { throw ManagedWireGuardInputError.siteLimit }
        guard sites.count(where: { !ManagedTrafficRules.isSite($0) }) <= Wildcard.maximum else { throw ManagedWireGuardInputError.wildcardLimit }
        let cidrs: [String]
        do { cidrs = try entries.filter { !ManagedTrafficRules.isEntry($0) }.map { try IPv4CIDR($0).description } }
        catch { throw ManagedWireGuardInputError.policy }
        var fields: [String: Any] = ["schema": scope.schema, "default": scope.action, scope.list: cidrs]
        if !sites.isEmpty {
            guard let schema = scope.schemaWithSites else { throw ManagedWireGuardInputError.policy }
            fields["schema"] = schema; fields["sites"] = sites
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0) else {
            throw ManagedWireGuardInputError.policy
        }
        guard data.count <= maximumBytes else { throw ManagedWireGuardInputError.policyLimit }
        return data
    }

    /// A list that is still being written: a network has to be given by its first address, so
    /// that nobody widens a single host by accident.
    static func draftRules(_ targets: String, scope: ManagedTrafficScope) throws -> ManagedTrafficRules {
        let entries = try lines(targets, scope).map { line -> String in
            if ManagedTrafficRules.isEntry(line) { return line }
            let text = line.contains("/") ? line : line + "/32"
            guard let cidr = try? IPv4CIDR(text), cidr.description == text else { throw ManagedWireGuardInputError.policy }
            return text
        }
        return try decode(encodePolicy(entries.joined(separator: "\n"), scope: scope))
    }

    static func decode(_ data: Data) throws -> ManagedTrafficRules {
        do {
            var format = PropertyListSerialization.PropertyListFormat.binary
            guard let fields = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any],
                  format == .binary, let schema = fields["schema"] as? String,
                  let scope = ManagedTrafficScope.allCases.first(where: { $0.schema == schema || $0.schemaWithSites == schema }) else {
                throw ManagedWireGuardInputError.policy
            }
            let named = scope.schema != schema
            guard Set(fields.keys) == Set(["schema", "default", scope.list] + (named ? ["sites"] : [])), fields["default"] as? String == scope.action,
                  let values = fields[scope.list] as? [String], let entries = named ? fields["sites"] as? [String] : [],
                  scope.count.contains(values.count + entries.count), named == !entries.isEmpty,
                  Set(entries).count == entries.count, entries.allSatisfy(ManagedTrafficRules.isEntry) else {
                throw ManagedWireGuardInputError.policy
            }
            let sites = entries.filter(ManagedTrafficRules.isSite), wildcards = entries.compactMap(ManagedTrafficRules.wildcard)
            guard sites.count <= ManagedTrafficRules.maximumSites, wildcards.count <= Wildcard.maximum else { throw ManagedWireGuardInputError.policy }
            let rules = try values.enumerated().map { index, text -> PolicyRule in
                let cidr = try IPv4CIDR(text)
                guard text == cidr.description else { throw ManagedWireGuardInputError.policy }
                return PolicyRule(id: "managed-\(scope.staysDirect ? "vpn" : "direct")-\(index + 1)", match: .ipv4(cidr), action: scope.staysDirect ? .vpn : .direct)
            }
            return .init(scope: scope, policy: IPv4Policy(defaultAction: scope.staysDirect ? .direct : .vpn, rules: rules), sites: sites, wildcards: wildcards)
        } catch { throw ManagedWireGuardInputError.policy }
    }

    private static func lines(_ text: String, _ scope: ManagedTrafficScope) throws -> [String] {
        guard text.utf8.count <= maximumBytes else { throw ManagedWireGuardInputError.policyLimit }
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard scope.count.contains(lines.count) else { throw ManagedWireGuardInputError.policyLimit }
        return lines
    }
}
