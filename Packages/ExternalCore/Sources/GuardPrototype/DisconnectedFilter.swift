// SPDX-License-Identifier: MIT
import Foundation
import ExternalCore
import PolicyCore

/// New outbound sockets only. Passing this filter never certifies an egress path.
struct DisconnectedFilter: Sendable {
    enum Failure: Error { case invalid, unsupportedCondition, noActiveLocks }
    enum Destination { case ipv4(UInt32), ipv6, unknown }
    struct Identity: Codable, Hashable, Sendable {
        let identifier: String
        let codeHash: Data
        var valid: Bool { (1...255).contains(identifier.utf8.count) && codeHash.count == 20 }
    }
    private enum Condition: Codable, Sendable {
        case address(String)
        case application([Identity])
    }
    private struct Entry: Codable, Sendable {
        let condition: Condition
        let blocked: Bool
    }
    private struct Snapshot: Codable {
        let version: Int
        let entries: [Entry]
    }
    private enum Match: Sendable {
        case address(IPv4CIDR)
        case application(Set<Identity>)
    }
    private static let limit = 32 * 1024
    private let rules: [(Match, Bool)]
    let needsSource: Bool

    static func compile(_ list: SplitList, way: SplitWay, masterEnabled: Bool,
                        verifiedFamilies: [UUID: [Identity]] = [:]) throws -> Data {
        _ = try list.validated()
        let rows = list.enabledRules
        guard masterEnabled, let last = rows.lastIndex(where: {
            $0.path(way) == .vpn && list.isLocked($0.id)
        }) else { throw Failure.noActiveLocks }
        // A later unlocked row cannot change a preceding decision.
        let entries = try rows[...last].map { row in
            guard row.routing?.application == nil else { throw Failure.unsupportedCondition }
            let condition: Condition
            switch row.kind {
            case .ipCIDR: condition = .address(row.target)
            case .application:
                guard let family = verifiedFamilies[row.id],
                      family.contains(where: { $0.identifier == row.applicationIdentifier }) else {
                    throw Failure.unsupportedCondition
                }
                condition = .application(family)
            default: throw Failure.unsupportedCondition
            }
            return Entry(condition: condition, blocked: row.path(way) == .vpn && list.isLocked(row.id))
        }
        let data = try JSONEncoder().encode(Snapshot(version: 1, entries: entries))
        _ = try Self(data)
        return data
    }

    init(_ data: Data) throws {
        guard data.count <= Self.limit else { throw Failure.invalid }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1, snapshot.entries.count <= SplitList.maximumRules,
              snapshot.entries.last?.blocked == true else { throw Failure.invalid }
        var seen = Set<String>()
        rules = try snapshot.entries.map { entry in
            switch entry.condition {
            case .address(let text):
                let cidr = try IPv4CIDR(text)
                guard cidr.description == text else { throw Failure.invalid }
                return (.address(cidr), entry.blocked)
            case .application(let family):
                let ids = Set(family.map { $0.identifier })
                guard (1...64).contains(family.count), family.allSatisfy({ $0.valid }),
                      seen.isDisjoint(with: ids) else { throw Failure.invalid }
                seen.formUnion(ids)
                return (.application(Set(family)), entry.blocked)
            }
        }
        needsSource = !seen.isEmpty
    }

    func blocks(_ destination: Destination, source: Identity? = nil) -> Bool {
        for (match, blocked) in rules {
            switch match {
            case .application(let family):
                guard let source, source.valid else { return true }
                if family.contains(source) { return blocked }
                // Never allow an outdated component by signing identifier alone.
                if family.contains(where: { $0.identifier == source.identifier }) { return true }
            case .address(let cidr):
                switch destination {
                case .unknown: return true
                case .ipv6: continue
                case .ipv4(let raw):
                    if cidr.contains(IPv4Address(rawValue: raw)) { return blocked }
                }
            }
        }
        return false
    }
}
