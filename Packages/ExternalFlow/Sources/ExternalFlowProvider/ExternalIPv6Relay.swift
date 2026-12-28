// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import Network
import PolicyCore

/// The immutable routing snapshot of an external proxy lease. No global IPv6 route
/// is created. A match still requires a separate path check for the actual address.
struct ExternalIPv6Relay: Sendable {
    typealias Address = PolicyCore.IPv6Address
    let revision: UInt64
    private let hosts: Set<Address>
    private let networks: [IPv6CIDR]
    private let region: RegionChoice?
    private let first: Int, other: Int
    private let unavailable: @Sendable () -> Void
    private let permit: @Sendable (Address) -> Bool

    init(_ plan: ApplicationFlowPlan, _ entries: IPv6Destinations, table: () throws -> RegionTable,
         unavailable: @escaping @Sendable () -> Void = {}, permit: @escaping @Sendable (Address) -> Bool) throws {
        guard plan.tunnel == nil, plan.ipv6Tunnel != nil, entries.blocks.count <= IPv6Destinations.limit else {
            throw ApplicationFlowError.invalid
        }
        var hosts = Set<Address>(), networks = [IPv6CIDR]()
        for text in entries.blocks {
            guard let block = try? IPv6CIDR(text), block.description == text, ExternalIPv6Target.allowed(block) else {
                throw ApplicationFlowError.invalid
            }
            if block.prefixLength == 128 { hosts.insert(block.networkAddress) } else { networks.append(block) }
        }
        guard networks.count <= ExternalIPv6Target.maximumManual else { throw ApplicationFlowError.invalid }
        self.hosts = hosts; self.networks = networks
        self.revision = entries.revision
        region = plan.regions.isEmpty ? nil : try RegionChoice(plan.regions, in: table())
        first = plan.sourceCount
        other = plan.slotCount - 1
        self.unavailable = unavailable
        self.permit = permit
    }

    /// Only a direct, verified component can select an otherwise unlisted target.
    /// The application's slot wins a tie so a single flow is never counted twice.
    func slot(_ endpoint: NWEndpoint?, bound: Bool, own: Bool, source: ApplicationFlowPlan.SourceMatch? = nil) -> Int? {
        guard !bound, !own, case .hostPort(.ipv6(let address), let port)? = endpoint,
              port.rawValue != 0, port.rawValue != 53, address.interface == nil else { return nil }
        let ip = Address(rawValue: address.rawValue.reduce(UInt128.zero) { $0 << 8 | UInt128($1) })
        guard ExternalIPv6Target.allowed(ip) else { return nil }
        let slot: Int
        if case .verified(_, let index) = source { slot = index }
        else if let location = region?.slot(ipv6: UInt64(ip.rawValue >> 64)) { slot = first + location }
        else if hosts.contains(ip) || networks.contains(where: { $0.contains(ip) }) { slot = other }
        else { return nil }
        guard allows(ip) else { return nil }
        return slot
    }

    func allows(_ ip: Address) -> Bool {
        guard permit(ip) else { unavailable(); return false }
        return true
    }
}
#endif
