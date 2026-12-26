// SPDX-License-Identifier: MIT
import Foundation
import ProviderConfiguration
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Resolves names with the system resolver. The queries go wherever the system's
/// own DNS goes.
enum ManagedServerNames {
    /// The first usable IPv4 address for each name; nil where there is none or no name was given.
    static func resolve(_ names: [String?]) async -> [String?] {
        guard names.contains(where: { $0 != nil }) else { return names.map { _ in nil } }
        return await withCheckedContinuation { done in
            // Blocking lookups stay off the cooperative thread pool.
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: names.map { $0.flatMap { addresses($0, AF_INET).first(where: ManagedWireGuardInput.isUnicast) } }) }
        }
    }
    /// Every address of one name, of both families.
    static func all(_ name: String) async -> [String] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: addresses(name, AF_UNSPEC)) }
        }
    }

    private static func addresses(_ name: String, _ family: Int32) -> [String] {
        var hints = addrinfo()
        hints.ai_family = family
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_DGRAM
        #else
        hints.ai_socktype = Int32(SOCK_DGRAM.rawValue)
        #endif
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &first) == 0 else { return [] }
        defer { freeaddrinfo(first) }
        var next = first, found: [String] = []
        while let item = next?.pointee {
            next = item.ai_next
            guard let socket = item.ai_addr.map(UnsafeRawPointer.init) else { continue }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN)), written: UnsafePointer<CChar>?
            switch item.ai_family {
            case AF_INET:
                var ip = socket.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                written = inet_ntop(AF_INET, &ip, &text, socklen_t(text.count))
            case AF_INET6:
                var ip = socket.assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                written = inet_ntop(AF_INET6, &ip, &text, socklen_t(text.count))
            default: continue
            }
            guard written != nil else { continue }
            found.append(String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }
        return found
    }
}
