// SPDX-License-Identifier: MIT
import PolicyCore

public struct IPv4RouteDescriptor: Equatable, Sendable {
    public let cidr: IPv4CIDR
    public var destination: String { cidr.networkAddress.description }
    public var subnetMask: String { TunnelIPv4Address.mask(cidr.prefixLength) }
    init(_ cidr: IPv4CIDR) { self.cidr = cidr }
}

public enum SettingsLimitation: String, Sendable, CaseIterable {
    case inspectionOnly, suppliedTopologyOnly, nativeRoutingUnverified
    case protocolEngineNotLinked, noSystemKillSwitch
}

/// An inspectable object recipe, not permission or a transaction to apply it.
/// Public callers cannot construct arbitrary route arrays or alter a prepared draft.
public struct ManagedSettingsDraft: Equatable, Sendable {
    public let input: SettingsInput
    public let mode: PolicyMode
    public let includedRoutes: [IPv4RouteDescriptor]
    public let excludedRoutes: [IPv4RouteDescriptor]
    public let limitations: [SettingsLimitation]

    public var context: PlanContext { input.context }

    /// What the routes alone already treat as the list says.
    public var listed: [IPv4CIDR] { (mode == .include ? includedRoutes : excludedRoutes).map(\.cidr) }

    /// Include gives the interface host masks. The prefix in the configuration would
    /// otherwise route the VPN's own subnet, which counts only if a rule selects it.
    public var interfaceMasks: [String] {
        input.addresses.map { mode == .include ? TunnelIPv4Address.mask(32) : $0.subnetMask }
    }

    /// A second freshness check immediately before native object construction.
    /// This comparison is not a runtime epoch detector or a TOCTOU guarantee.
    public func check(against current: SettingsInput) throws {
        guard input.context.check(against: current.context) == .current else { throw SettingsError.contextChanged }
        guard input == current else { throw SettingsError.infrastructureMismatch }
    }

    /// `standsAlone`: a tunnel that takes nothing by its address, because a proxy passes in what
    /// belongs there (ADR-RULE-GEO-01). Its one route leads to an address that exists nowhere else.
    public static func prepare(_ plan: ConstrainedIPv4PolicyPlan, input: SettingsInput, standsAlone: Bool = false,
                               maxRoutes: Int = CompilationLimits.routeCeiling) throws -> Self {
        guard plan.context.check(against: input.context) == .current,
              plan.input.context.check(against: input.context) == .current else { throw SettingsError.contextChanged }
        // Only WireGuard has ranges of its own, one set for each peer.
        let peers: ClosedRange<Int>
        switch input.context.backendID {
        case BackendCapabilities.wireGuard.backendID: peers = 1...64
        case BackendCapabilities.openVPN.backendID: peers = 0...0
        default: throw SettingsError.wrongBackend
        }
        guard (1...64).contains(input.addresses.count), (1...64).contains(input.endpoints.count),
              peers.contains(input.protocolPeers.count) else { throw SettingsError.inputLimit }
        guard Set(input.addresses.map(\.address)).count == input.addresses.count else { throw SettingsError.invalidAddress }
        if case .explicit(let value) = input.mtu, !(576...65535).contains(value) { throw SettingsError.invalidMTU }
        if let ipv6 = input.ipv6 {
            // The system enables no IPv6 on a smaller link, and does not say so.
            if case .explicit(let value) = input.mtu, value < minimumIPv6MTU { throw SettingsError.invalidMTU }
            guard (1...64).contains(ipv6.addresses.count), ipv6.included.count + ipv6.excluded.count <= CompilationLimits.routeCeiling else { throw SettingsError.inputLimit }
            guard Set(ipv6.addresses).count == ipv6.addresses.count else { throw SettingsError.invalidAddress }
            guard (ipv6.included == [.all]) == (plan.userIntent.defaultAction == .vpn) else { throw SettingsError.infrastructureMismatch }
        }
        guard plan.input.wireGuardPeers ?? [] == input.protocolPeers else { throw SettingsError.peerMismatch }
        // Reject unprotected endpoints/addresses AND stale extra entries of these roles.
        let declared = plan.input.infrastructure
        let expectedEndpoints = Set(input.endpoints)
        let expectedAddresses = Set(input.addresses.map(\.address))
        guard Set(declared.filter { $0.role == .vpnEndpoint }.map { $0.cidr.networkAddress }) == expectedEndpoints,
              Set(declared.filter { $0.role == .localAddress }.map { $0.cidr.networkAddress }) == expectedAddresses else {
            throw SettingsError.infrastructureMismatch
        }
        // The constrained compiler already rejects explicit contrary user rules.
        for host in expectedEndpoints.union(expectedAddresses) {
            guard plan.decision(for: host).action == .direct else { throw SettingsError.infrastructureMismatch }
        }
        let mode: PolicyMode = plan.userIntent.defaultAction == .direct ? .include : .bypass
        func check(_ servers: [IPv4Address]) throws {
            guard (1...32).contains(servers.count), Set(servers).count == servers.count else { throw SettingsError.dnsChoice }
            let declaredDNS = Set(declared.filter { $0.role == .vpnDNS }.map { $0.cidr.networkAddress })
            guard declaredDNS == Set(servers), servers.allSatisfy({ plan.decision(for: $0).action == .vpn }) else { throw SettingsError.dnsRoute }
        }
        // The empty domain means every name, and that is not what a list of names says.
        func check(_ domains: [String]) throws {
            guard (1...64).contains(domains.count), Set(domains).count == domains.count,
                  domains.allSatisfy({ (1...253).contains($0.utf8.count) && $0.contains(".") }) else { throw SettingsError.dnsChoice }
        }
        var here: [IPv4CIDR] = []
        switch input.dns {
        case .keepSystemExplicitly: break
        case .answeredHere(let domains):
            try check(domains)
            here = [try IPv4CIDR(address: TunnelNameServer.address, prefixLength: 32)]
        case .tunnelDefault(let servers):
            // Bypass has an explicit default route; Include must not accidentally take all DNS.
            guard mode == .bypass else { throw SettingsError.dnsChoice }
            try check(servers)
        case .tunnelMatching(let servers, let domains):
            guard mode == .include else { throw SettingsError.dnsChoice }
            try check(domains)
            try check(servers)
        }
        if standsAlone, mode == .include, here.isEmpty { here = [try IPv4CIDR(address: TunnelNameServer.address, prefixLength: 32)] }
        let vpn = plan.routes.filter { $0.action == .vpn }.map(\.cidr)
        let direct = plan.routes.filter { $0.action == .direct }.map(\.cidr)
        guard !vpn.isEmpty || !here.isEmpty else { throw SettingsError.emptyVPN }
        // Include uses the compiler's VPN partition, never peer AllowedIPs or interface CIDRs.
        // Bypass uses /0 plus the compiler's disjoint DIRECT partition as explicit exclusions.
        // The provider's own server needs its route also where a rule excludes its network.
        let included = try ((mode == .include ? vpn : [IPv4CIDR("0.0.0.0/0")]) + here.filter { server in
            mode == .bypass || !vpn.contains { $0.contains(server.networkAddress) }
        }).sorted()
        // Include installs nothing for the rest: it never enters the tunnel, and a list of
        // exclusions would become routes of its own over the user's other networks.
        // Bypass leaves out what never uses a default route: the interface's own address and
        // loopback, link-local or multicast space. The system keeps its own routes for those.
        let own = declared.filter { $0.role == .localAddress || $0.role == .systemReserved }.map(\.cidr)
        let excluded = mode == .include ? [] : direct.filter { cidr in
            !own.contains { $0.prefixLength <= cidr.prefixLength && $0.contains(cidr.networkAddress) }
        }
        guard (1...CompilationLimits.routeCeiling).contains(maxRoutes),
              included.count <= maxRoutes, excluded.count <= maxRoutes - included.count else {
            throw SettingsError.routeLimit
        }
        return Self(input: input, mode: mode, includedRoutes: included.map(IPv4RouteDescriptor.init),
                    excludedRoutes: excluded.map(IPv4RouteDescriptor.init), limitations: SettingsLimitation.allCases)
    }
}
