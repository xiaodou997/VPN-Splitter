// SPDX-License-Identifier: MIT
// TEST DOUBLE of the website lookup: names under .invalid, no query leaves the process.
import Foundation
import NetworkExtension
import PolicyCore
import ProviderConfiguration

struct ManagedSiteLookup: Sendable {
    /// What the VPN's resolvers know, and what the system's do.
    nonisolated(unsafe) private static var vpn: [String: [String]] = [:]
    nonisolated(unsafe) private static var system: [String: [String]] = [:]
    /// Nobody answers in the time of a test.
    nonisolated(unsafe) private static var silent = false
    private static let lock = NSLock()
    static func become(vpn: [String: [String]] = [:], system: [String: [String]] = [:], silent: Bool = false) {
        lock.lock(); self.vpn = vpn; self.system = system; self.silent = silent; lock.unlock()
    }
    private static func read(_ name: String, _ tunnel: Bool) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return (tunnel ? vpn : system)[name] ?? []
    }
    static func pause(_ round: Int, complete: Bool) -> Duration { .milliseconds(20) }

    private let tunnel: Bool
    @MainActor
    init(_ provider: NEPacketTunnelProvider, _ resolvers: [PolicyCore.IPv4Address], own: OwnQuestions? = nil) { tunnel = !resolvers.isEmpty }
    private static func waits() -> Bool { lock.lock(); defer { lock.unlock() }; return silent }
    struct Answer: Sendable { var addresses = ManagedSiteAddresses(), complete = false }
    func addresses(_ name: String) async -> Answer {
        if Self.waits() { try? await Task.sleep(for: .seconds(30)) }
        let known = Self.read(name, tunnel)
        return .init(addresses: .init(ipv4: Set(known.compactMap { try? PolicyCore.IPv4Address($0) }), ipv6: Set(known.compactMap { try? PolicyCore.IPv6Address($0) })),
                     complete: !known.isEmpty)
    }
    /// For a program that waits: also a name without any address is an answer.
    func answer(_ name: String) async -> NameAnswer {
        let found = await addresses(name).addresses
        return .init(ipv4: found.ipv4, ipv6: found.ipv6)
    }
    func forward(_ query: NameQuery) async -> Data? { query.name.hasPrefix("mail.") ? query.answer(.init()) : nil }
}
