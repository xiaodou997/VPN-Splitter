// SPDX-License-Identifier: MIT

/// An immutable, first-match policy. The caller supplies the authenticated
/// application and the destination facts. No lookups or system state here.
public struct OrderedPolicy: Sendable {
    public enum Target: Equatable, Sendable {
        case any, ipv4(IPv4CIDR), ipv6(IPv6CIDR), region(String)
        /// A comparison key supplied by the caller, optionally including descendants.
        case site(String, descendants: Bool)
        case websites(suffixes: Set<String>, exact: Set<String>)

        public var usesNames: Bool {
            switch self {
            case .site, .websites: true
            default: false
            }
        }
    }

    public struct Entry: Sendable {
        public let application: String?
        public let target: Target
        public let action: PolicyAction
        public init(application: String?, target: Target, action: PolicyAction) {
            self.application = application; self.target = target; self.action = action
        }
    }

    public struct Input: Sendable {
        public var application: String?
        public var ipv4: IPv4Address?
        public var ipv6: IPv6Address?
        public var region: String?
        /// Exact name first, then each parent. Nil means unavailable.
        public var names: [String]?
        public init(application: String? = nil, ipv4: IPv4Address? = nil, ipv6: IPv6Address? = nil,
                    region: String? = nil, names: [String]? = nil) {
            self.application = application; self.ipv4 = ipv4; self.ipv6 = ipv6
            self.region = region; self.names = names
        }
    }

    public struct Decision: Equatable, Sendable {
        public let action: PolicyAction
        public let index: Int?
        /// A higher rule could require another path. Never infer DIRECT from missing metadata.
        public let uncertain: Bool
        /// Earlier missing facts can leave the action known but the winning row unknown.
        public let certainIndex: Int?
    }
    public let entries: [Entry]
    public let fallback: PolicyAction
    public init(_ entries: [Entry], fallback: PolicyAction) {
        self.entries = entries; self.fallback = fallback
    }

    public func decide(_ input: Input) -> Decision {
        var possible = Set<PolicyAction>()
        func finish(_ action: PolicyAction, _ index: Int?) -> Decision {
            let uncertain = possible.contains { $0 != action }
            return Decision(action: uncertain ? .reject : action, index: uncertain ? nil : index,
                            uncertain: uncertain, certainIndex: possible.isEmpty ? index : nil)
        }
        for (index, entry) in entries.enumerated() {
            switch entry.match(input) {
            case .some(false): continue
            case nil: possible.insert(entry.action)
            case .some(true): return finish(entry.action, index)
            }
        }
        return finish(fallback, nil)
    }

    /// Only the offline inspector enumerates rows beyond the first match.
    /// nil means that a missing fact could change whether the row matches.
    public func matches(_ input: Input) -> [Bool?] { entries.map { $0.match(input) } }
}

private extension OrderedPolicy.Entry {
    func match(_ input: OrderedPolicy.Input) -> Bool? {
        if let application, let actual = input.application, application != actual { return false }
        let matches: Bool?
        switch target {
        case .any: matches = true
        case .ipv4(let block): matches = input.ipv4.map(block.contains) ?? (input.ipv6 == nil ? nil : false)
        case .ipv6(let block): matches = input.ipv6.map(block.contains) ?? (input.ipv4 == nil ? nil : false)
        case .region(let code): matches = input.region.map { $0 == code }
        case .websites(let suffixes, let exact):
            matches = input.names.map { names in
                names.first.map(exact.contains) == true || names.contains(where: suffixes.contains)
            }
        case .site(let name, let children):
            matches = input.names.map { children ? $0.contains(name) : $0.first == name }
        }
        if matches == false { return false }
        if application != nil && input.application == nil { return nil }
        return matches
    }
}
