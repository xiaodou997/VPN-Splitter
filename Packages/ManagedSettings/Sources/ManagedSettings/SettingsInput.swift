// SPDX-License-Identifier: MIT
import PolicyCore

/// Static errors only: no input addresses, keys, or arbitrary framework errors.
public enum SettingsError: String, Error, Sendable {
    case contextChanged = "E_SETTINGS_CONTEXT"
    case wrongBackend = "E_SETTINGS_BACKEND"
    case peerMismatch = "E_SETTINGS_PEERS"
    case invalidAddress = "E_SETTINGS_ADDRESS"
    case invalidMTU = "E_SETTINGS_MTU"
    case inputLimit = "E_SETTINGS_INPUT_LIMIT"
    case routeLimit = "E_SETTINGS_ROUTE_LIMIT"
    case infrastructureMismatch = "E_SETTINGS_INFRASTRUCTURE"
    case dnsChoice = "E_SETTINGS_DNS_CHOICE"
    case dnsRoute = "E_SETTINGS_DNS_ROUTE"
    case emptyVPN = "E_SETTINGS_NO_VPN_ROUTES"
}

/// An interface address is NOT a route network address. Host bits must survive.
public struct TunnelIPv4Address: Equatable, Sendable {
    public let address: IPv4Address
    public let prefixLength: Int
    public var subnetMask: String { Self.mask(prefixLength) }

    public init(_ text: String) throws {
        do {
            let cidr = try IPv4CIDR(text)
            guard let host = text.split(separator: "/").first else { throw SettingsError.invalidAddress }
            self.address = try IPv4Address(String(host))
            self.prefixLength = cidr.prefixLength
        } catch { throw SettingsError.invalidAddress }
    }
    static func mask(_ prefix: Int) -> String {
        IPv4Address(rawValue: prefix == 0 ? 0 : UInt32.max << (32 - prefix)).description
    }
}

/// The server for the names below wildcards when the VPN has none of its own. It exists only
/// inside the tunnel, where the provider answers for it. An address for examples (RFC 5737), so
/// it is in nobody's way (ADR-RULE-WILD-01). It is also the one route of a tunnel that takes
/// nothing by its address; there nobody answers.
public enum TunnelNameServer {
    public static let address = IPv4Address(rawValue: 0xC000_0235)
}

/// No implicit DNS fallback. Keeping system DNS requires a caller's explicit choice.
public enum ManagedDNSChoice: Equatable, Sendable {
    case keepSystemExplicitly
    case tunnelDefault(servers: [IPv4Address])
    /// Only these names, and what is below them, are looked up through the tunnel.
    case tunnelMatching(servers: [IPv4Address], domains: [String])
    /// The same for `TunnelNameServer`. The rest keeps the system's resolvers.
    case answeredHere(domains: [String])
}

/// Explicit IPv4 MTU or the upstream macOS overhead candidate, not path discovery.
public enum ManagedMTU: Equatable, Sendable {
    case explicit(Int)
    case automaticOverhead80
}

/// What of IPv6 enters the tunnel. It follows the same list as IPv4 and does not depend on what
/// the VPN carries, because IPv6 beside the tunnel goes around the VPN unseen (ADR-MG-IP6-01).
public struct TunnelIPv6: Equatable, Sendable {
    /// Lets the system hand over IPv6 when the VPN assigned no address. Random, private, never sent anywhere.
    public static let placeholder = IPv6Address(rawValue: 0xFD5B_7C1E_9A42_0000_0000_0000_0000_0001)
    public let addresses: [IPv6Address]
    public let included: [IPv6CIDR]
    public let excluded: [IPv6CIDR]

    /// `sites` are the addresses of the list's websites. Nil: IPv6 stays as it is, either because
    /// nothing of it is for the VPN, or because the link is too small for it.
    public init?(defaultAction: PolicyAction, sites: [IPv6Address], assigned: [IPv6Address], mtu: Int) {
        guard mtu >= minimumIPv6MTU, defaultAction == .vpn || !sites.isEmpty else { return nil }
        let hosts = Set(sites).sorted().compactMap { try? IPv6CIDR(address: $0, prefixLength: 128) }
        addresses = assigned.isEmpty ? [Self.placeholder] : assigned
        included = defaultAction == .vpn ? [.all] : hosts
        excluded = defaultAction == .vpn ? hosts : []
    }
}

/// Complete key-free projection supplied by the future protocol adapter.
/// Callers must reject unsupported hostname projections before construction.
/// No endpoint resolution, credential access, or network discovery occurs here.
public struct SettingsInput: Equatable, Sendable {
    public let context: PlanContext
    public let addresses: [TunnelIPv4Address]
    public let endpoints: [IPv4Address]
    public let protocolPeers: [WireGuardPeerRange]
    public let dns: ManagedDNSChoice
    public let mtu: ManagedMTU
    public let ipv6: TunnelIPv6?

    public init(context: PlanContext, addresses: [TunnelIPv4Address], endpoints: [IPv4Address],
                protocolPeers: [WireGuardPeerRange], dns: ManagedDNSChoice, mtu: ManagedMTU, ipv6: TunnelIPv6? = nil) {
        self.context = context; self.addresses = addresses; self.endpoints = endpoints
        self.protocolPeers = protocolPeers; self.dns = dns; self.mtu = mtu; self.ipv6 = ipv6
    }
}
