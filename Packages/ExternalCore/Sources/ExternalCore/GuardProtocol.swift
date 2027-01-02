// SPDX-License-Identifier: MIT
import Foundation

/// Only available to the authenticated candidate host and extension.
public struct GuardLease: Codable, Sendable, Equatable {
    public let generation: UUID
    public let sequence: UInt64
    public let sent: UInt64
    public let interface: String?
    public let index: UInt32
    public init(generation: UUID, sequence: UInt64, sent: UInt64, interface: String?, index: UInt32) {
        self.generation = generation
        self.sequence = sequence
        self.sent = sent
        self.interface = interface
        self.index = index
    }
    public static var now: UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC) }
    public func valid(at now: UInt64) -> Bool {
        guard sent <= now, now - sent < 3_000_000_000 else { return false }
        guard let interface else { return index == 0 }
        guard interface.hasPrefix("utun"), let number = UInt32(interface.dropFirst(4)),
              interface == "utun" + String(number), index > 0 else { return false }
        return true
    }
}

public struct GuardConfiguration: Codable, Sendable {
    public let generation: UUID
    public let owner: UInt32
    public let snapshot: Data
    public init(generation: UUID, owner: UInt32, snapshot: Data) throws {
        guard owner > 0, try !DisconnectedFilter(snapshot).ambiguousPacketOrder else { throw ExternalProfileError.invalidRules }
        self.generation = generation
        self.owner = owner
        self.snapshot = snapshot
    }
    public static let key = "VPNGuardV1"
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 48 * 1024 else { throw ExternalProfileError.limitExceeded }
        let config = try JSONDecoder().decode(Self.self, from: data)
        return try Self(generation: config.generation, owner: config.owner, snapshot: config.snapshot)
    }
}
