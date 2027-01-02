// SPDX-License-Identifier: MIT
import Foundation
import CryptoKit
import PolicyCore

/// New outbound sockets only. Passing this filter never certifies an egress path.
public struct DisconnectedFilter: Sendable {
    public enum Failure: Error { case invalid, unsupportedCondition, noActiveLocks }
    public enum Destination { case ipv4(UInt32), ipv6, unknown }
    public struct Identity: Codable, Hashable, Sendable {
        public let identifier: String
        public let codeHash: Data
        public init(identifier: String, codeHash: Data) {
            self.identifier = identifier
            self.codeHash = codeHash
        }
        // A one-way comparison tag, not the original component identity.
        var tag: Self {
            let name = Data(identifier.utf8)
            return .init(identifier: Data(SHA256.hash(data: name)).base64EncodedString(),
                         codeHash: Data(SHA256.hash(data: name + codeHash).prefix(20)))
        }
        public var valid: Bool { (1...255).contains(identifier.utf8.count) && codeHash.count == 20 }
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
    public let needsSource: Bool

    public static func compile(_ list: SplitList, way: SplitWay, masterEnabled: Bool,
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
                guard family.allSatisfy({ $0.valid }) else { throw Failure.invalid }
                condition = .application(family.map { $0.tag })
            default: throw Failure.unsupportedCondition
            }
            return Entry(condition: condition, blocked: row.path(way) == .vpn && list.isLocked(row.id))
        }
        let data = try JSONEncoder().encode(Snapshot(version: 1, entries: entries))
        _ = try Self(data)
        return data
    }

    public init(_ data: Data) throws {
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

    public enum Decision: Equatable { case pass, protect, reject }
    public func blocks(_ destination: Destination, source: Identity? = nil) -> Bool {
        decision(destination, source: source) != .pass
    }

    public func decision(_ destination: Destination, source: Identity?) -> Decision {
        let tag = source.flatMap { $0.valid ? $0.tag : nil }

        for (match, blocked) in rules {
            switch match {
            case .application(let family):
                guard let source = tag else { return .reject }
                if family.contains(source) { return blocked ? .protect : .pass }
                // Never allow an outdated component by signing identifier alone.
                if family.contains(where: { $0.identifier == source.identifier }) { return .reject }
            case .address(let cidr):
                switch destination {
                case .unknown: return .reject
                case .ipv6: continue
                case .ipv4(let raw):
                    if cidr.contains(IPv4Address(rawValue: raw)) { return blocked ? .protect : .pass }
                }
            }
        }
        return .pass
    }

    public func protectsAddress(_ raw: UInt32) -> Bool {
        for (match, blocked) in rules {
            if case .address(let cidr) = match, cidr.contains(IPv4Address(rawValue: raw)) { return blocked }
        }
        return false
    }

    public var ambiguousPacketOrder: Bool {
        var appException = false
        for (match, blocked) in rules {
            switch match {
            case .application: if !blocked { appException = true }
            case .address: if blocked && appException { return true }
            }
        }
        return false
    }
}
