// SPDX-License-Identifier: MIT
import Foundation
import Network
@preconcurrency import NetworkExtension
import ManagedSettings
import PolicyCore
import ProviderConfiguration

/// Finds the addresses of a website where the programs of this Mac find them too: at the
/// VPN's resolvers when the connection uses them for this name, otherwise at the system's.
struct ManagedSiteLookup: Sendable {
    private let resolvers: [NameServer]
    private let interface: NWInterface?
    private let own: OwnQuestions?

    @MainActor
    init(_ provider: NEPacketTunnelProvider, _ resolvers: [PolicyCore.IPv4Address], own: OwnQuestions? = nil) {
        self.init(resolvers: resolvers.map { .init($0.description) }, interface: resolvers.isEmpty ? nil : provider.virtualInterface, own: own)
    }
    init(resolvers: [NameServer], interface: NWInterface?, own: OwnQuestions? = nil) {
        self.resolvers = resolvers; self.interface = interface; self.own = own
    }

    /// Until the next round: soon while a name has no address, then every minute.
    static func pause(_ round: Int, complete: Bool) -> Duration {
        .seconds(complete ? NameAnswerLimits.interval : min(NameAnswerLimits.interval, 3 * Double(1 << min(round, 5))))
    }

    struct Answer: Sendable {
        var addresses = ManagedSiteAddresses()
        /// An address is known, and nobody still owes an answer about the other family.
        var complete = false
    }
    func addresses(_ name: String) async -> Answer {
        guard !resolvers.isEmpty else {
            let found = await ManagedServerNames.all(name)
            let addresses = ManagedSiteAddresses(ipv4: Set(found.compactMap { try? PolicyCore.IPv4Address($0) }),
                                                 ipv6: Set(found.compactMap { try? PolicyCore.IPv6Address($0) }))
            return .init(addresses: addresses, complete: !addresses.isEmpty)
        }
        let said = await answer(name)
        return .init(addresses: said.addresses, complete: said.ipv4 != nil && said.ipv6 != nil && !said.addresses.isEmpty)
    }
    /// Straight from a server, because the system itself waits for this answer.
    func answer(_ name: String) async -> NameAnswer { await lookup(name)?.answer(name) ?? .init() }
    func forward(_ query: NameQuery) async -> Data? { await lookup(query.name)?.forward(query) }

    /// Without the interface a question to the VPN's resolver would leave on the open network.
    private func lookup(_ name: String) -> NameLookup? {
        guard resolvers.isEmpty else { return interface.map { NameLookup(resolvers, interface: $0, own: own) } }
        return NameLookup(SystemResolvers.servers(for: name, except: .init(TunnelNameServer.address.description)), memory: Self.memory)
    }
    private static let memory = NameServerMemory()
}
