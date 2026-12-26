// SPDX-License-Identifier: MIT
import Testing
import PolicyCore
@testable import ManagedSettings

private let context = PlanContext(sessionID: "openvpn-test", backendID: BackendCapabilities.openVPN.backendID, generation: 3, networkEpoch: 1)
private func source(address: String = "10.8.0.6", prefix: Int = 24, servers: [String] = ["198.51.100.20", "203.0.113.5"],
                    dns: [String] = [], mtu: Int = 1400) -> OpenVPNPlanSource {
    .init(address: address, prefix: prefix, servers: servers, dnsServers: dns, mtu: mtu)
}
private func policy(_ cidr: String, _ action: PolicyAction, other: PolicyAction) throws -> IPv4Policy {
    try IPv4Policy(defaultAction: other, rules: [PolicyRule(id: "target", match: .ipv4(IPv4CIDR(cidr)), action: action)])
}
private func prepare(_ source: OpenVPNPlanSource = source(), _ policy: IPv4Policy, context value: PlanContext = context,
                     underlay: [InfrastructureRequirement] = [], standsAlone: Bool = false) throws -> ManagedSettingsDraft {
    try PreparedOpenVPNPlan.prepare(source: source, policy: policy, context: value, underlay: .init(context: context, infrastructure: underlay), standsAlone: standsAlone)
}

@Test func openVPNRoutesComeFromTheRulesAlone() throws {
    let draft = try prepare(source(), policy("10.9.0.0/16", .vpn, other: .direct))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["10.9.0.0/16"])
    #expect(draft.input.protocolPeers.isEmpty && draft.input.dns == .keepSystemExplicitly)
    #expect(draft.input.endpoints.map(\.description) == ["198.51.100.20", "203.0.113.5"])
}
@Test func openVPNForEverythingKeepsEveryServerOutside() throws {
    let draft = try prepare(source(dns: ["10.8.0.1"]), policy("192.0.2.0/24", .direct, other: .vpn))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["0.0.0.0/0"])
    for address in ["198.51.100.20", "203.0.113.5", "192.0.2.9"] {
        #expect(draft.excludedRoutes.contains { $0.cidr.contains(try! IPv4Address(address)) }, "\(address)")
    }
    #expect(draft.input.dns == .tunnelDefault(servers: [try IPv4Address("10.8.0.1")]))
}
@Test func openVPNRefusesWhatItCannotKeep() throws {
    let rules = try policy("10.9.0.0/16", .vpn, other: .direct)
    #expect(throws: PolicyCompilationError.self) { try prepare(source(servers: ["10.9.1.1"]), rules) }
    #expect(throws: SettingsError.invalidAddress) { try prepare(source(servers: ["198.51.100.20", "198.51.100.20"]), rules) }
    #expect(throws: SettingsError.inputLimit) { try prepare(source(servers: []), rules) }
    #expect(throws: SettingsError.contextChanged) {
        try prepare(source(), rules, context: .init(sessionID: "other", backendID: BackendCapabilities.openVPN.backendID, generation: 3, networkEpoch: 1))
    }
    #expect(throws: SettingsError.wrongBackend) {
        try prepare(source(), rules, context: .init(sessionID: "openvpn-test", backendID: "wireguard", generation: 3, networkEpoch: 1))
    }
}
@Test func openVPNResolversForWebsitesAreReachedThroughTheTunnel() throws {
    let list = try policy("10.9.0.0/16", .vpn, other: .direct)
    let named = OpenVPNPlanSource(address: "10.8.0.6", prefix: 24, servers: ["198.51.100.20"], dnsServers: ["10.8.0.1"], domains: ["example.com"], mtu: 1400)
    let draft = try prepare(named, list)
    #expect(draft.input.dns == .tunnelMatching(servers: [try IPv4Address("10.8.0.1")], domains: ["example.com"]))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["10.8.0.1/32", "10.9.0.0/16"])
    // Nothing else is needed: the resolver alone is a reason to connect.
    #expect(try prepare(named, IPv4Policy(defaultAction: .direct, rules: [])).includedRoutes.map(\.cidr.description) == ["10.8.0.1/32"])
    // A connection for everything asks its resolvers about everything.
    #expect(throws: SettingsError.dnsChoice) { try prepare(named, policy("192.0.2.0/24", .direct, other: .vpn)) }
}
@Test func iPv6FollowsTheListAndNotWhatTheVPNHas() throws {
    let sites = try ["2001:db8::9", "2001:db8::1", "2001:db8::9"].map { try IPv6Address($0) }, own = try [IPv6Address("fd00::2")]
    // The websites alone, once each and in order.
    var value = try #require(TunnelIPv6(defaultAction: .direct, sites: sites, assigned: own, mtu: 1280))
    #expect(value.included.map(\.description) == ["2001:db8::1/128", "2001:db8::9/128"] && value.excluded.isEmpty && value.addresses == own)
    // Everything but the websites. Without an address of the VPN a private one stands in.
    value = try #require(TunnelIPv6(defaultAction: .vpn, sites: sites, assigned: [], mtu: 1420))
    #expect(value.included.map(\.description) == ["::/0"] && value.excluded.count == 2 && value.addresses.map(\.description) == ["fd5b:7c1e:9a42::1"])
    #expect(TunnelIPv6(defaultAction: .vpn, sites: [], assigned: own, mtu: 1280)?.excluded == [])
    // Nothing for the VPN, or a link too small for IPv6.
    #expect(TunnelIPv6(defaultAction: .direct, sites: [], assigned: own, mtu: 1420) == nil)
    #expect(TunnelIPv6(defaultAction: .vpn, sites: sites, assigned: own, mtu: 1279) == nil)
}
@Test func iPv6HasToMatchTheRestOfThePlan() throws {
    func draft(_ ipv6: TunnelIPv6?, _ policy: IPv4Policy, mtu: Int = 1400) throws -> ManagedSettingsDraft {
        try prepare(.init(address: "10.8.0.6", prefix: 24, servers: ["198.51.100.20"], dnsServers: [], mtu: mtu, ipv6: ipv6), policy)
    }
    let site = try [IPv6Address("2001:db8::1")], list = try policy("10.9.0.0/16", .vpn, other: .direct), rest = try policy("192.0.2.0/24", .direct, other: .vpn)
    let some = try #require(TunnelIPv6(defaultAction: .direct, sites: site, assigned: [], mtu: 1400))
    let all = try #require(TunnelIPv6(defaultAction: .vpn, sites: site, assigned: [], mtu: 1400))
    #expect(try draft(some, list).input.ipv6 == some && draft(all, rest).input.ipv6 == all && draft(nil, rest).input.ipv6 == nil)
    #expect(throws: SettingsError.infrastructureMismatch) { try draft(all, list) }
    #expect(throws: SettingsError.infrastructureMismatch) { try draft(some, rest) }
    #expect(throws: SettingsError.invalidMTU) { try draft(some, list, mtu: 1279) }
    let twice = try #require(TunnelIPv6(defaultAction: .direct, sites: site, assigned: site + site, mtu: 1400))
    #expect(throws: SettingsError.invalidAddress) { try draft(twice, list) }
}
/// ADR-RULE-GEO-01: only a proxy passes something in.
@Test func aTunnelCanStandAlone() throws {
    let source = OpenVPNPlanSource(address: "10.8.0.6", prefix: 24, servers: ["198.51.100.20"], dnsServers: [], mtu: 1400)
    let nothing = IPv4Policy(defaultAction: .direct, rules: [])
    #expect(throws: SettingsError.emptyVPN) { try prepare(source, nothing) }
    var draft = try prepare(source, nothing, standsAlone: true)
    #expect(draft.includedRoutes.map(\.cidr.description) == ["192.0.2.53/32"] && draft.listed.map(\.description) == ["192.0.2.53/32"])
    #expect(draft.excludedRoutes.isEmpty && draft.input.dns == .keepSystemExplicitly && draft.input.ipv6 == nil)
    // It changes nothing for a tunnel that takes everything.
    let rest = try policy("192.0.2.0/24", .direct, other: .vpn)
    draft = try prepare(source, rest, standsAlone: true)
    #expect(try draft == prepare(source, rest) && draft.listed.map(\.description).contains("192.0.2.0/24"))
}
@Test func namesBelowWildcardsAreAnsweredInsideTheTunnel() throws {
    func source(_ answered: [String]) -> OpenVPNPlanSource {
        .init(address: "10.8.0.6", prefix: 24, servers: ["198.51.100.20"], dnsServers: [], answered: answered, mtu: 1400)
    }
    // Nothing is known yet, and still there is something to connect for.
    var draft = try prepare(source(["example.com"]), IPv4Policy(defaultAction: .direct, rules: []))
    #expect(draft.input.dns == .answeredHere(domains: ["example.com"]))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["192.0.2.53/32"])
    // Once, also where the list already has its network, and never left out by it.
    draft = try prepare(source(["example.com"]), policy("192.0.2.0/24", .vpn, other: .direct))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["192.0.2.0/24"])
    draft = try prepare(source(["example.com"]), policy("192.0.2.0/24", .direct, other: .vpn))
    #expect(draft.includedRoutes.map(\.cidr.description) == ["0.0.0.0/0", "192.0.2.53/32"])
    #expect(draft.excludedRoutes.contains { $0.cidr.description == "192.0.2.0/24" })
    // The empty domain would be every name of this Mac.
    for wrong in [[""], ["example.com", "example.com"], ["com"], (0...64).map { "n\($0).example.com" }] {
        #expect(throws: SettingsError.dnsChoice) { try prepare(source(wrong), policy("10.9.0.0/16", .vpn, other: .direct)) }
    }
}
