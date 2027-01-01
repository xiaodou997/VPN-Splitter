// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import Foundation
import PolicyCore

/// One in-memory table, shared by the two halves of a split. A stopped generation
/// cannot acknowledge an address for its successor, even with the same list.
@MainActor
final class IPv6SessionRoutes {
    /// Only the preference survives a restart. Every grant belongs to one generation.
    var enabled = false
    private(set) var generation: UUID?
    private var manual = Set<String>()
    private var exact = [String: Set<IPv6Address>]()
    private var last = [String: TimeInterval]()
    private var wild = WildcardAnswers<IPv6Address>()
    private var confirmed: UInt64?
    private(set) var snapshot = IPv6Destinations(revision: 0, blocks: [])
    var active: Bool { generation != nil }
    var ready: Bool { active && confirmed == snapshot.revision }
    var namesWithIPv6: Set<String> { Set(exact.filter { !$0.value.isEmpty }.keys) }

    static func participates(_ rule: ExternalSavedRule) -> Bool {
        [.application, .domain, .domainSuffix, .geoSite, .region, .ipCIDR6].contains(rule.kind)
    }
    func begin(_ rules: [ExternalSavedRule]) throws {
        clear()
        let entries = rules.filter { $0.enabled && Self.participates($0) }
        let blocks = entries.filter { $0.kind == .ipCIDR6 }
        guard blocks.isEmpty || enabled else { throw RuleInputError.ipv6Disabled }
        guard enabled, !entries.isEmpty else { return }
        guard blocks.count <= ExternalIPv6Target.maximumManual else { throw RuleInputError.ipv6Limit }
        manual = Set(try blocks.map { try $0.validated().target })
        generation = UUID()
        rebuild()
    }
    func clear() {
        generation = nil
        manual = []; exact = [:]; last = [:]; wild = .init()
        snapshot = .init(revision: 0, blocks: [])
        confirmed = nil
    }
    private func rebuild() {
        let sites = Set(exact.values.flatMap { $0 }).union(wild.addresses)
        let blocks = manual.union(sites.map { $0.description + "/128" }).sorted()
        if snapshot.blocks != blocks { snapshot = .init(revision: snapshot.revision + 1, blocks: blocks) }
    }
    func acknowledge(_ sent: IPv6Destinations, generation: UUID) {
        guard self.generation == generation, snapshot == sent else { return }
        confirmed = sent.revision
    }
    func replace(_ answers: [String: [IPv6Address]], at now: TimeInterval) {
        guard active else { return }
        for (name, values) in answers {
            let addresses = Set(values.filter(ExternalIPv6Target.allowed)).sorted().prefix(NameAnswerLimits.perName)
            if addresses.isEmpty { exact[name] = nil; last[name] = nil }
            else { exact[name] = Set(addresses); last[name] = now }
        }
        rebuild()
    }
    func expire(at now: TimeInterval) {
        guard active else { return }
        let old = last.filter { now - $0.value >= NameAnswerLimits.retention }
        if !old.isEmpty {
            for name in old.keys { exact[name] = nil; last[name] = nil }
            rebuild()
        }
    }
    func count(_ name: String) -> Int { exact[name]?.count ?? 0 }

    /// Wait for the existing control channel, without sending concurrent provider messages.
    func publish(_ name: String, _ values: Set<IPv6Address>, at now: TimeInterval) async -> Set<IPv6Address> {
        guard let generation else { return [] }
        let addresses = Set(wild.record(name, values.filter(ExternalIPv6Target.allowed), at: now))
        guard !addresses.isEmpty else { return [] }
        rebuild()
        let wanted = Set(addresses.map { $0.description + "/128" })
        for _ in 0..<120 {
            guard self.generation == generation, !Task.isCancelled, wanted.isSubset(of: snapshot.blocks) else { return [] }
            if ready { return addresses }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return [] }
        }
        return []
    }
}
#endif
