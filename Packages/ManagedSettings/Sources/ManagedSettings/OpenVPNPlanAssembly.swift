// SPDX-License-Identifier: MIT
import PolicyCore

/// What an OpenVPN server assigned to this Mac, and the servers of the file. The routes a
/// server proposes are not here: the user's rules alone decide what enters the tunnel.
public struct OpenVPNPlanSource: Equatable, Sendable {
    public let address: String
    public let prefix: Int
    /// The connected server first. Every one of them has to stay reachable outside.
    public let servers: [String]
    /// Empty: the system keeps its own resolvers.
    public let dnsServers: [String]
    /// The names they answer for. Empty: every name.
    public let domains: [String]
    /// Without any such server: the names that the provider answers for itself.
    public let answered: [String]
    public let mtu: Int
    /// Everything above is IPv4.
    public let ipv6: TunnelIPv6?
    public init(address: String, prefix: Int, servers: [String], dnsServers: [String], domains: [String] = [], answered: [String] = [], mtu: Int, ipv6: TunnelIPv6? = nil) {
        self.address = address; self.prefix = prefix; self.servers = servers
        self.dnsServers = dnsServers; self.domains = domains; self.answered = answered; self.mtu = mtu; self.ipv6 = ipv6
    }
}

/// Planning only, like the WireGuard assembly: no permission to apply anything.
public enum PreparedOpenVPNPlan {
    public static func prepare(source: OpenVPNPlanSource, policy: IPv4Policy, context: PlanContext,
                               underlay: IPv4ConstraintInput, standsAlone: Bool = false, limits: CompilationLimits = .init()) throws -> ManagedSettingsDraft {
        guard context.backendID == BackendCapabilities.openVPN.backendID else { throw SettingsError.wrongBackend }
        guard context.check(against: underlay.context) == .current else { throw SettingsError.contextChanged }
        guard underlay.wireGuardPeers == nil, underlay.infrastructure.allSatisfy({
            $0.role == .physicalGateway || $0.role == .physicalLAN || $0.role == .systemReserved
        }) else { throw SettingsError.infrastructureMismatch }
        guard (1...64).contains(source.servers.count), source.dnsServers.count <= 32 else { throw SettingsError.inputLimit }
        let address = try TunnelIPv4Address("\(source.address)/\(source.prefix)")
        let servers: [IPv4Address], resolvers: [IPv4Address]
        do {
            servers = try source.servers.map(IPv4Address.init)
            resolvers = try source.dnsServers.map(IPv4Address.init)
        } catch { throw SettingsError.invalidAddress }
        guard Set(servers).count == servers.count else { throw SettingsError.invalidAddress }
        func host(_ id: String, _ role: InfrastructureRole, _ address: IPv4Address) throws -> InfrastructureRequirement {
            .init(id: id, role: role, cidr: try IPv4CIDR(address: address, prefixLength: 32))
        }
        var requirements = [try host("ovpn-local", .localAddress, address.address)]
        requirements += try servers.enumerated().map { try host("ovpn-server-\($0 + 1)", .vpnEndpoint, $1) }
        requirements += try resolvers.enumerated().map { try host("ovpn-dns-\($0 + 1)", .vpnDNS, $1) }
        requirements += underlay.infrastructure.enumerated().map {
            InfrastructureRequirement(id: "underlay-\($0 + 1)", role: $1.role, cidr: $1.cidr)
        }
        let plan = try IPv4ConstrainedPolicyCompiler.compile(policy, capabilities: .openVPN, context: context,
            constraints: .init(context: context, infrastructure: requirements), limits: limits)
        let dns: ManagedDNSChoice = resolvers.isEmpty ? source.answered.isEmpty ? .keepSystemExplicitly : .answeredHere(domains: source.answered) :
            source.domains.isEmpty ? .tunnelDefault(servers: resolvers) : .tunnelMatching(servers: resolvers, domains: source.domains)
        return try ManagedSettingsDraft.prepare(plan, input: SettingsInput(context: context, addresses: [address], endpoints: servers,
            protocolPeers: [], dns: dns, mtu: .explicit(source.mtu), ipv6: source.ipv6),
            standsAlone: standsAlone, maxRoutes: limits.maxRoutes)
    }
}
