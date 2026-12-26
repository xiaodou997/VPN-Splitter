// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// What a server said about a name. Nil: nobody answered for this family.
public struct NameAnswer: Equatable, Sendable {
    public var ipv4: Set<IPv4Address>?
    public var ipv6: Set<IPv6Address>?
    public init(ipv4: Set<IPv4Address>? = nil, ipv6: Set<IPv6Address>? = nil) { self.ipv4 = ipv4; self.ipv6 = ipv6 }
    public var addresses: ManagedSiteAddresses { .init(ipv4: ipv4 ?? [], ipv6: ipv6 ?? []) }
}

/// Answers for the names below the wildcards of a list. A program learns an address only after
/// everything was arranged for it, so that its first connection already goes the right way.
@MainActor
public final class NameDesk {
    public let bases: [String]
    private let ask: @Sendable (String) async -> NameAnswer
    private let forward: @Sendable (NameQuery) async -> Data?
    private let arrange: @MainActor (String, ManagedSiteAddresses) async -> ManagedSiteAddresses
    /// Programs ask for both families at once, and several of them for the same name.
    private var open: [String: Task<(NameAnswer, ManagedSiteAddresses), Never>] = [:]

    /// `arrange` makes the addresses go where the list says and returns the ones the program gets.
    public init(_ bases: [String], ask: @escaping @Sendable (String) async -> NameAnswer,
                forward: @escaping @Sendable (NameQuery) async -> Data?,
                arrange: @escaping @MainActor (String, ManagedSiteAddresses) async -> ManagedSiteAddresses) {
        self.bases = bases; self.ask = ask; self.forward = forward; self.arrange = arrange
    }

    public func reply(to query: NameQuery) async -> Data {
        guard Wildcard.base(of: query.name, in: bases) != nil else { return query.refusal }
        switch query.kind {
        case .service: return query.answer(.init())
        case .other: return await forward(query) ?? query.failure
        case .ipv4, .ipv6: break
        }
        let (said, given) = await found(query.name)
        guard query.kind == .ipv4 ? said.ipv4 != nil : said.ipv6 != nil else { return query.failure }
        return query.answer(given)
    }
    private func found(_ name: String) async -> (NameAnswer, ManagedSiteAddresses) {
        if let task = open[name] { return await task.value }
        let task = Task { [ask, arrange] in
            let said = await ask(name)
            return (said, said.addresses.isEmpty ? .init() : await arrange(name, said.addresses))
        }
        open[name] = task
        let result = await task.value
        open[name] = nil
        return result
    }
}
