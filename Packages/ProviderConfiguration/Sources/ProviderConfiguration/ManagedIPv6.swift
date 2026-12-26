// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// The addresses that one answer gives a website.
public struct ManagedSiteAddresses: Equatable, Sendable {
    public var ipv4: Set<IPv4Address>
    public var ipv6: Set<IPv6Address>
    public init(ipv4: Set<IPv4Address> = [], ipv6: Set<IPv6Address> = []) { self.ipv4 = ipv4; self.ipv6 = ipv6 }
    public var isEmpty: Bool { ipv4.isEmpty && ipv6.isEmpty }
}

/// What the websites of a list currently stand for.
public struct ManagedSiteAnswers: Equatable, Sendable {
    private(set) var ipv4 = NameAnswers<IPv4Address>()
    private(set) var ipv6 = NameAnswers<IPv6Address>()
    public init() {}
    public mutating func record(_ name: String, _ found: ManagedSiteAddresses, at now: Double) {
        ipv4.record(name, found.ipv4, at: now); ipv6.record(name, found.ipv6, at: now)
    }
    public func knows(_ name: String) -> Bool { ipv4.addresses(name)?.isEmpty == false || ipv6.addresses(name)?.isEmpty == false }
}

/// What programs were given for the names below the wildcards of a list.
public struct ManagedWildcardAnswers: Equatable, Sendable {
    private(set) var ipv4 = WildcardAnswers<IPv4Address>()
    private(set) var ipv6 = WildcardAnswers<IPv6Address>()
    /// Wildcards whose last name had no address that can go the way the list says.
    private(set) public var blocked: Set<String> = []
    public init() {}

    /// The name already stands for all of these.
    public func holds(_ name: String, _ addresses: ManagedSiteAddresses) -> Bool {
        (ipv4.knows(name) || ipv6.knows(name)) && addresses.ipv4.isSubset(of: ipv4.addresses) && addresses.ipv6.isSubset(of: ipv6.addresses)
    }

    /// What the program gets. When nothing can go the way of the list it gets the real answer.
    public mutating func give(_ name: String, _ found: ManagedSiteAddresses, _ filter: ManagedTrafficRules.Filter,
                              wildcards: [String], at now: Double) -> ManagedSiteAddresses {
        let usable = found.ipv4.filter(filter.accepts), usable6 = found.ipv6.filter(filter.accepts)
        guard let base = Wildcard.base(of: name, in: wildcards), !found.isEmpty else { return found }
        guard !usable.isEmpty || !usable6.isEmpty else { blocked.insert(base); return found }
        blocked.remove(base)
        return .init(ipv4: Set(ipv4.record(name, usable, at: now)), ipv6: Set(ipv6.record(name, usable6, at: now)))
    }
}

/// IPv6 for the VPN always enters the tunnel, also when the VPN has none: outside, it would go
/// around the VPN unseen. What the VPN does not carry is refused at once, like by a host without
/// that service, and the program goes on with IPv4 (ADR-MG-IP6-01).
public struct ManagedIPv6Gate: Equatable, Sendable {
    /// What the VPN carries. Empty: nothing.
    public let ranges: [IPv6CIDR]
    public init(_ ranges: [IPv6CIDR]) { self.ranges = ranges }

    /// Addresses that never leave this Mac or its network.
    public static func isRoutable(_ address: IPv6Address) -> Bool { !local.contains { $0.contains(address) } }
    private static let local = ["::/96", "::ffff:0:0/96", "fe80::/10", "ff00::/8"].compactMap { try? IPv6CIDR($0) }

    /// Nil when the VPN carries the packet. Otherwise the answer to its sender, empty when it gets none.
    public func refusal(_ packet: Data) -> Data? {
        packet.withUnsafeBytes { bytes in
            guard bytes.count >= 40, bytes[0] >> 4 == 6, Self.word(bytes, 4) == bytes.count - 40 else { return Data() }
            let target = IPv6Address(rawValue: bytes[24..<40].reduce(0) { $0 << 8 | UInt128($1) })
            guard Self.isRoutable(target), bytes[8..<24].contains(where: { $0 != 0 }) else { return Data() }
            guard !ranges.contains(where: { $0.contains(target) }) else { return nil }
            let part = UnsafeRawBufferPointer(rebasing: bytes[40...])
            switch bytes[6] {
            case 6: return Self.reset(part).map { Self.answer(bytes, 6, $0, checksum: 16) } ?? Data()
            case 17: return Self.answer(bytes, 58, [1, 4, 0, 0, 0, 0, 0, 0] + bytes.prefix(1_232), checksum: 2) // No such port.
            case 58 where part.first == 128: return Self.answer(bytes, 58, [1, 0, 0, 0, 0, 0, 0, 0] + bytes.prefix(1_232), checksum: 2) // No route, for a ping.
            default: return Data()
            }
        }
    }

    /// A refused connection (RFC 9293, 3.10.7.1). Never an answer to another reset.
    private static func reset(_ segment: UnsafeRawBufferPointer) -> [UInt8]? {
        guard segment.count >= 20, segment[13] & 4 == 0 else { return nil }
        let header = Int(segment[12] >> 4) * 4, flags = segment[13]
        guard header >= 20, header <= segment.count else { return nil }
        var result = [UInt8](segment[2..<4]) + segment[0..<2]
        if flags & 16 != 0 { result += segment[8..<12] + [0, 0, 0, 0, 0x50, 4] } // It names the number we have to use.
        else {
            let number = segment[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let next = number &+ UInt32(segment.count - header) &+ UInt32(flags >> 1 & 1) &+ UInt32(flags & 1)
            result += [0, 0, 0, 0] + (0..<4).map { UInt8(truncatingIfNeeded: next >> (24 - 8 * $0)) } + [0x50, 20]
        }
        return result + [0, 0, 0, 0, 0, 0]
    }
    private static func answer(_ packet: UnsafeRawBufferPointer, _ kind: UInt8, _ content: [UInt8], checksum: Int) -> Data {
        let ends = [UInt8](packet[24..<40]) + packet[8..<24]
        let length = [UInt8(content.count >> 8), UInt8(content.count & 255)]
        let covered = ends + [0, 0] + length + [0, 0, 0, kind] + content
        var sum = stride(from: 0, to: covered.count, by: 2).reduce(UInt32(0)) {
            $0 + UInt32(covered[$1]) << 8 + ($1 + 1 < covered.count ? UInt32(covered[$1 + 1]) : 0)
        }
        while sum > 0xffff { sum = sum & 0xffff + sum >> 16 }
        var content = content
        content[checksum] = ~UInt8(sum >> 8); content[checksum + 1] = ~UInt8(sum & 255)
        return Data([0x60, 0, 0, 0] + length + [kind, 64] + ends + content)
    }
    private static func word(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
}
