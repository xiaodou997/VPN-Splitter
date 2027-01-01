// SPDX-License-Identifier: MIT
import Foundation

/// No authority to select a path. The extension must still confirm an exact
/// host key and evaluate the full policy. Both processes use this Mac's uptime.
public struct WebCandidates: Equatable, Codable, Sendable {
    /// Identifies the immutable table in the current lease. No entry or expiry
    /// can be added through a reference.
    public struct Reference: Equatable, Codable, Sendable {
        public let tunnel: UInt32
        public let revision: UInt64
    }
    public var reference: Reference { .init(tunnel: tunnel, revision: revision) }

    /// Preserve the original numeric IPv4 encoding. A full-width hexadecimal
    /// string keeps IPv6 distinct, without rounding a JSON number to 53 bits.
    public enum Address: Hashable, Codable, Sendable {
        case v4(UInt32), v6(UInt128)

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(UInt32.self) { self = .v4(number); return }
            let text = try value.decode(String.self)
            guard text.utf8.count == 32, let raw = UInt128(text, radix: 16),
                  raw >> 125 == 1, String(raw, radix: 16) == text else { throw ApplicationFlowError.invalid }
            self = .v6(raw)
        }

        public func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .v4(let raw): try value.encode(raw)
            case .v6(let raw):
                guard raw >> 125 == 1 else { throw ApplicationFlowError.invalid }
                try value.encode(String(raw, radix: 16))
            }
        }
    }

    public struct Entry: Hashable, Codable, Sendable {
        public let address: Address
        public let key: String
        public let until: UInt64
        public init(_ address: UInt32, key: String, until: UInt64) {
            self.init(.v4(address), key: key, until: until)
        }
        public init(_ address: Address, key: String, until: UInt64) {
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
        guard plan.order != nil, plan.tunnel == nil, plan.ipv6Tunnel == nil || plan.ipv6Tunnel == tunnel,
              tunnel != 0, tunnel <= Int32.max, tunnel != plan.interfaceIndex, revision < .max,
              entries.count <= Self.limit else { throw ApplicationFlowError.invalid }
        if let old {
            guard tunnel == old.tunnel, self == old || revision > old.revision else { throw ApplicationFlowError.wrongOrder }
        } else if revision != 0 || !entries.isEmpty { throw ApplicationFlowError.wrongOrder }
        let maximum = Self.now + Self.lifetime
        var seen = [Address: Set<String>]()
        for entry in entries {
            if case .v6(let raw) = entry.address {
                guard plan.ipv6Tunnel == tunnel, raw >> 125 == 1 else { throw ApplicationFlowError.invalid }
            }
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
    /// Optional so a pre-dual provider cannot appear to have accepted IPv6.
    public var confirmedIPv6: Int?
    public var original = 0
    public var unavailable = 0
    public init() {}
    var valid: Bool {
        (0...10_000_000).contains(candidates) && (0...candidates).contains(confirmed) &&
        (0...candidates).contains(original) && (0...candidates).contains(unavailable) &&
        confirmed + original + unavailable <= candidates && (0...confirmed).contains(confirmedIPv6 ?? 0)
    }
}
