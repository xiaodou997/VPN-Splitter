// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import ManagedSettings
import PolicyCore

/// Allocates Apple settings objects only. No provider, manager, or application API.
/// Kept out of LocalDev and out of the deliberately nonfunctional S1 provider.
public enum PacketTunnelSettingsFactory {
    public static func makeForInspection(_ draft: ManagedSettingsDraft,
                                         current: SettingsInput) throws -> NEPacketTunnelNetworkSettings {
        try draft.check(against: current)
        // A display value, NOT endpoint protection. Every endpoint is separately checked
        // in the draft and excluded from this tunnel by the compiled route intent.
        guard let remote = draft.input.endpoints.first else { throw SettingsError.invalidAddress }
        let result = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: remote.description)
        let ipv4 = NEIPv4Settings(addresses: draft.input.addresses.map { $0.address.description },
                                 subnetMasks: draft.interfaceMasks)
        ipv4.includedRoutes = draft.includedRoutes.map {
            NEIPv4Route(destinationAddress: $0.destination, subnetMask: $0.subnetMask)
        }
        ipv4.excludedRoutes = draft.excludedRoutes.map {
            NEIPv4Route(destinationAddress: $0.destination, subnetMask: $0.subnetMask)
        }
        result.ipv4Settings = ipv4
        if let ipv6 = draft.input.ipv6 {
            // The upstream WireGuard app found that a longer prefix has no effect in the system. A
            // shorter one would route more of the VPN's own network than the rules say.
            let settings = NEIPv6Settings(addresses: ipv6.addresses.map(\.description),
                                          networkPrefixLengths: ipv6.addresses.map { _ in 120 })
            settings.includedRoutes = ipv6.included.map(route)
            settings.excludedRoutes = ipv6.excluded.map(route)
            result.ipv6Settings = settings
        }
        switch draft.input.dns {
        case .keepSystemExplicitly: result.dnsSettings = nil
        case .tunnelDefault(let servers): result.dnsSettings = resolvers(servers.map(\.description), for: [""])
        case .answeredHere(let domains): result.dnsSettings = resolvers([TunnelNameServer.address.description], for: domains)
        case .tunnelMatching(let servers, let domains): result.dnsSettings = resolvers(servers.map(\.description), for: domains)
        }
        switch draft.input.mtu {
        case .explicit(let value): result.mtu = NSNumber(value: value)
        case .automaticOverhead80: result.tunnelOverheadBytes = 80
        }
        return result
    }
    private static func route(_ cidr: IPv6CIDR) -> NEIPv6Route {
        NEIPv6Route(destinationAddress: cidr.networkAddress.description, networkPrefixLength: NSNumber(value: cidr.prefixLength))
    }
    private static func resolvers(_ servers: [String], for domains: [String]) -> NEDNSSettings {
        let dns = NEDNSSettings(servers: servers)
        dns.matchDomains = domains
        dns.matchDomainsNoSearch = true
        dns.searchDomains = []
        return dns
    }
}
