// SPDX-License-Identifier: MIT
import Foundation
import ProviderConfiguration
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Resolves the server names of a configuration to IPv4 with the system resolver.
/// The queries go wherever the system's own DNS goes: the tunnel never changes it.
enum ManagedServerNames {
    /// The first usable address for each name; nil where there is none or no name was given.
    static func resolve(_ names: [String?]) async -> [String?] {
        guard names.contains(where: { $0 != nil }) else { return names.map { _ in nil } }
        return await withCheckedContinuation { done in
            // Blocking lookups stay off the cooperative thread pool.
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: names.map { $0.flatMap(address) }) }
        }
    }

    private static func address(_ name: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_DGRAM
        #else
        hints.ai_socktype = Int32(SOCK_DGRAM.rawValue)
        #endif
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &first) == 0 else { return nil }
        defer { freeaddrinfo(first) }
        var next = first
        while let item = next?.pointee {
            next = item.ai_next
            guard item.ai_family == AF_INET, let socket = item.ai_addr else { continue }
            var ip = UnsafeRawPointer(socket).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ip, &text, socklen_t(text.count)) != nil else { continue }
            let value = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if ManagedWireGuardInput.isUnicast(value) { return value }
        }
        return nil
    }
}
