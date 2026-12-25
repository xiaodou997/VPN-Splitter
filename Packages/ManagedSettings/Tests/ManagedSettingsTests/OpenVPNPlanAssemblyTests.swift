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
                     underlay: [InfrastructureRequirement] = []) throws -> ManagedSettingsDraft {
    try PreparedOpenVPNPlan.prepare(source: source, policy: policy, context: value, underlay: .init(context: context, infrastructure: underlay))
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
