// SPDX-License-Identifier: MIT
import Foundation

/// Short-lived, local display only. Separate from lease renewals and exported reports.
public struct LiveQuery: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case open, poll, close }
    public static let prefix = Data("live-v1:".utf8)
    public let session: UUID
    public let viewer: UUID
    public let action: Action
    public init(_ session: UUID, _ viewer: UUID, _ action: Action) {
        self.session = session
        self.viewer = viewer
        self.action = action
    }
    public func encoded() throws -> Data { Self.prefix + (try JSONEncoder().encode(self)) }
    public static func read(_ data: Data) throws -> Self {
        guard data.count <= 256, data.starts(with: prefix) else { throw ApplicationFlowError.invalid }
        return try JSONDecoder().decode(Self.self, from: data.dropFirst(prefix.count))
    }
}

public struct LiveConnection: Codable, Identifiable, Sendable, Equatable {
    public enum Path: String, Codable, Sendable { case system, checking, direct, tunnel, relay, refused }
    public enum End: String, Codable, Sendable { case completed, failed, cancelled, limit }
    public let id: UUID
    public let source: String?
    public var hostname: String?
    public let region: String?
    public let udp: Bool
    public let ipv6: Bool
    /// Optional additions to the ephemeral v1 view. No port numbers or packet data.
    public let udp443: Bool?
    public var ipv6PathUnavailable: Bool?
    public var rule: Int?
    public let uncertain: Bool
    public var path: Path = .system
    public var end: End?
    public var bytes: Int64 = 0
    public init(source: String, hostname: String?, region: String?, udp: Bool, ipv6: Bool, rule: Int?, uncertain: Bool, udp443: Bool? = nil) {
        id = UUID()
        self.source = (1...128).contains(source.utf8.count) && source.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0)
        } ? source : nil
        self.hostname = hostname
        self.region = region
        self.udp = udp
        self.udp443 = udp ? udp443 : nil
        self.ipv6 = ipv6
        self.rule = rule
        self.uncertain = uncertain
    }
}

public struct LiveSnapshot: Codable, Sendable {
    public static let capacity = 64
    public static let maximumBytes = 49152
    public let session: UUID
    public let viewer: UUID
    public let rows: [LiveConnection]
    public init(_ query: LiveQuery, _ rows: [LiveConnection]) {
        session = query.session
        viewer = query.viewer
        self.rows = rows
    }
    public static func read(_ data: Data, for query: LiveQuery) throws -> Self {
        guard data.count <= maximumBytes else { throw ApplicationFlowError.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.session == query.session, value.viewer == query.viewer, value.rows.count <= capacity,
              Set(value.rows.map(\.id)).count == value.rows.count,
              value.rows.allSatisfy({ $0.bytes >= 0 && ($0.udp || $0.udp443 == nil) && ($0.ipv6 || $0.ipv6PathUnavailable == nil) }) else { throw ApplicationFlowError.invalid }
        return value
    }
}
