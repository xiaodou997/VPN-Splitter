// SPDX-License-Identifier: MIT
import Foundation

/// No authority to select a path. The extension must still confirm an exact
/// host key and evaluate the full policy. Both processes use this Mac's uptime.
public struct WebCandidates: Equatable, Codable, Sendable {
    public struct Entry: Hashable, Codable, Sendable {
        public let address: UInt32
        public let key: String
        public let until: UInt64
        public init(_ address: UInt32, key: String, until: UInt64) {
            self.address = address; self.key = key; self.until = until
        }
    }
    public static let limit = 256
    public static let lifetime: UInt64 = 60
    public static var now: UInt64 { UInt64(ProcessInfo.processInfo.systemUptime) }
    public let tunnel: UInt32
    public let revision: UInt64
    public let entries: [Entry]

    public init(tunnel: UInt32, revision: UInt64, entries: [Entry]) {
        self.tunnel = tunnel; self.revision = revision; self.entries = entries
    }

    func validate(after old: Self?, plan: ApplicationFlowPlan) throws {
        guard plan.order != nil, plan.tunnel == nil, plan.ipv6Tunnel == nil,
              tunnel != 0, tunnel != plan.interfaceIndex, revision < .max,
              entries.count <= Self.limit else { throw ApplicationFlowError.invalid }
        if let old {
            guard tunnel == old.tunnel, self == old || revision > old.revision else { throw ApplicationFlowError.wrongOrder }
        } else if revision != 0 || !entries.isEmpty { throw ApplicationFlowError.wrongOrder }
        let maximum = Self.now + Self.lifetime
        var seen = [UInt32: Set<String>]()
        for entry in entries {
            guard entry.until <= maximum, entry.key.utf8.count == 44,
                  let bytes = Data(base64Encoded: entry.key), bytes.count == 32,
                  bytes.base64EncodedString() == entry.key,
                  seen[entry.address, default: []].insert(entry.key).inserted else { throw ApplicationFlowError.invalid }
        }
    }
}

/// Per session only. These numbers never become part of the exportable probe report.
public struct WebCounts: Equatable, Codable, Sendable {
    public var candidates = 0
    public var confirmed = 0
    public var original = 0
    public var unavailable = 0
    public init() {}
    var valid: Bool {
        (0...10_000_000).contains(candidates) && (0...candidates).contains(confirmed) &&
        (0...candidates).contains(original) && (0...candidates).contains(unavailable) &&
        confirmed + original + unavailable <= candidates
    }
}
