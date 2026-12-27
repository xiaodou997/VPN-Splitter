// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore
#if canImport(Darwin)
import Darwin

/// Blocking system resolver (the current VPN's DNS included), called off the main actor.
/// No third-party DNS, no result caching and no logging of queried names.
public enum ExternalSystemResolver {
    /// Route planning keeps its IPv4-only, all-errors-throw contract.
    public static func resolveIPv4(_ domain: String) throws -> [IPv4Address] {
        try lookup(domain, family: AF_INET, diagnostic: false, read: ipv4)
    }

    #if os(macOS)
    /// A missing family is different from an unavailable resolver in the site query.
    public static func siteIPv4(_ domain: String) throws -> [IPv4Address] {
        try lookup(domain, family: AF_INET, diagnostic: true, read: ipv4)
    }

    public static func siteIPv6(_ domain: String) throws -> [IPv6Address] {
        try lookup(domain, family: AF_INET6, diagnostic: true) { record in
            guard record.ai_addrlen == MemoryLayout<sockaddr_in6>.size, let sa = record.ai_addr else { return nil }
            return ExternalIPv6PathProbe.address(UnsafeRawPointer(sa).loadUnaligned(as: sockaddr_in6.self).sin6_addr)
        }
    }
    #endif

    private static func ipv4(_ record: addrinfo) -> IPv4Address? {
        guard record.ai_addrlen == MemoryLayout<sockaddr_in>.size, let sa = record.ai_addr else { return nil }
        let raw = UnsafeRawPointer(sa).loadUnaligned(as: sockaddr_in.self).sin_addr.s_addr
        return IPv4Address(rawValue: UInt32(bigEndian: raw))
    }

    private static func lookup<Address>(_ domain: String, family: Int32, diagnostic: Bool,
                                        read: (addrinfo) -> Address?) throws -> [Address] {
        var hints = addrinfo()
        hints.ai_family = family
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(domain, nil, &hints, &list)
        if diagnostic && (status == EAI_NONAME || status == EAI_NODATA) { return [] }
        guard status == 0, let first = list else { throw ExternalError.domainResolutionFailed }
        defer { freeaddrinfo(first) }
        var addresses: [Address] = []
        for cursor in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard cursor.pointee.ai_family == family, let address = read(cursor.pointee) else { continue }
            addresses.append(address)
        }
        return addresses
    }
}
#endif
