// SPDX-License-Identifier: MIT

/// `*.example.com`: the name itself and everything below it (ADR-RULE-WILD-01).
public enum Wildcard {
    /// Enabled ones in a list.
    public static let maximum = 16
    /// Addresses that a program gets for one name, and that a session holds for all of them.
    public static let perName = 4
    public static let maximumAddresses = 128

    public static func covers(_ base: String, _ name: String) -> Bool { name == base || name.hasSuffix("." + base) }
    /// The entry closest to the name, so that a row only counts what is its own.
    public static func base(of name: String, in bases: [String]) -> String? {
        bases.filter { covers($0, name) }.max { $0.utf8.count < $1.utf8.count }
    }
}

/// The addresses that programs were given for names below wildcards. Nothing is asked again:
/// whoever uses an address got it from here, so it stays until its place is needed. Then the
/// one that was given longest ago goes first. Times are seconds of a clock that never goes back.
public struct WildcardAnswers<Address: Hashable & Comparable & Sendable>: Equatable, Sendable {
    private var given: [Address: Double] = [:]
    private var names: [String: Set<Address>] = [:]
    public init() {}

    /// What the program gets of `found`: what it or another one already uses, then the others.
    public mutating func record(_ name: String, _ found: some Collection<Address>, at now: Double) -> [Address] {
        let chosen = Array(Set(found).sorted { (given[$0] == nil ? 1 : 0, $0) < (given[$1] == nil ? 1 : 0, $1) }.prefix(Wildcard.perName))
        guard !chosen.isEmpty else { return [] }
        for address in chosen { given[address] = now }
        names[name, default: []].formUnion(chosen)
        let surplus = given.count - Wildcard.maximumAddresses
        if surplus > 0 {
            let kept = Set(chosen)
            for address in addresses.reversed().filter({ !kept.contains($0) }).prefix(surplus) { given[address] = nil }
            names = names.compactMapValues { held in
                let left = held.filter { given[$0] != nil }
                return left.isEmpty ? nil : left
            }
        }
        return chosen
    }
    public func knows(_ name: String) -> Bool { names[name] != nil }
    /// Latest first; the order inside one answer does not matter, only that it is stable.
    public var addresses: [Address] { given.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key) }
    /// The names that an entry of the list currently stands for, with what each of them uses.
    public func names(of base: String, in bases: [String]) -> [String: Set<Address>] {
        names.filter { Wildcard.base(of: $0.key, in: bases) == base }
    }
}
