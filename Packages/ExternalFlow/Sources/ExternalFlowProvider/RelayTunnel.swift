// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import ExternalFlowWire
import PolicyCore

/// This app's own tunnel, which runs in the same process, as far as the relay has to know it
/// (ADR-MG-APP-01). The tunnel says which network it uses; the relay never looks for one.
public final class RelayTunnel: @unchecked Sendable {
    public struct Paths: Sendable {
        /// The network that the tunnel itself uses. Nil while there is none.
        public let physical: String?
        public let tunnel: NWInterface?
        /// Never into the tunnel: the local network and the server itself.
        public let outside: [IPv4CIDR]
        /// What the VPN accepts. Empty: everything.
        public let ranges: [IPv4CIDR]
        /// What the routes of the tunnel already treat as the list says: its websites and addresses.
        public let listed: [IPv4CIDR]
        public init(physical: String?, tunnel: NWInterface?, outside: [IPv4CIDR] = [], ranges: [IPv4CIDR] = [], listed: [IPv4CIDR] = []) {
            self.physical = physical; self.tunnel = tunnel; self.outside = outside; self.ranges = ranges; self.listed = listed
        }

        /// Connections that go on by themselves, as those of every other application do.
        func leaves(_ address: PolicyCore.IPv4Address) -> Bool {
            outside.contains { $0.contains(address) } || !ranges.isEmpty && !ranges.contains { $0.contains(address) }
        }
    }
    public static let shared = RelayTunnel()
    private let lock = NSLock()
    private var value: Paths?
    /// Nil while no tunnel is up. Then nothing may be relayed for one.
    public var paths: Paths? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

extension RegionTable {
    /// The one in this extension. Read when a plan first needs it.
    static let own = Result<RegionTable, any Error> {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent(RegionTable.file) else { throw ApplicationFlowError.unavailable }
        return try RegionTable(contentsOf: file)
    }
}

/// Where the connections to selected countries and regions go (ADR-RULE-GEO-01). Every application
/// counts; the ones that must keep their way are left alone.
struct RegionRelay: Sendable {
    let choice: RegionChoice
    let tunnel: ApplicationFlowPlan.Tunnel?
    /// Next to the VPN of another application: what leaves directly anyway, and the system's DNS.
    let direct: [ApplicationFlowPlan.Network]
    let resolvers: [UInt32]
    /// Behind the slots of the applications.
    private let first: Int

    init?(_ plan: ApplicationFlowPlan, table: () throws -> RegionTable) throws {
        guard !plan.regions.isEmpty else { return nil }
        choice = try RegionChoice(plan.regions, in: table())
        first = plan.sourceCount
        tunnel = plan.tunnel; direct = plan.direct; resolvers = plan.resolvers
    }

    /// The slot of the region that an address belongs to. Nil: the connection stays where it is.
    func slot(_ endpoint: NWEndpoint?) -> Int? {
        guard case .hostPort(let host, let port)? = endpoint, port.rawValue != 0, port.rawValue != 53 else { return nil }
        switch host {
        case .ipv4:
            guard let address = endpoint.flatMap(ApplicationRouteQueue.address), !resolvers.contains(address),
                  !direct.contains(where: { $0.contains(address) }) else { return nil }
            return choice.slot(ipv4: address).map { first + $0 }
        case .ipv6(let address):
            guard tunnel != nil else { return nil }
            return choice.slot(ipv6: address.rawValue.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }).map { first + $0 }
        default: return nil
        }
    }

    /// One UDP socket can send to many places. Taken over for the first one, the others still have to
    /// go where they would have gone without it.
    enum Way: Equatable { case selected, physical, tunnel, system, refuse }
    func way(_ endpoint: NWEndpoint, _ paths: RelayTunnel.Paths?) -> Way {
        let address = ApplicationRouteQueue.address(of: endpoint).map(PolicyCore.IPv4Address.init(rawValue:))
        guard let tunnel else { return slot(endpoint) == nil ? .system : .selected }
        guard let paths else { return .refuse }
        if let address, paths.leaves(address) { return .physical }
        guard slot(endpoint) != nil || address.map({ address in paths.listed.contains { $0.contains(address) } }) == true else {
            return tunnel == .around ? .tunnel : .physical
        }
        return tunnel == .through && address == nil ? .refuse : .selected
    }

    /// The connections of this app and this process. Relaying them would never end.
    static func isOwn(_ identifier: String, token: Data?) -> Bool {
        guard !ApplicationFlowPlan.isOwn(identifier) else { return true }
        // The process is the sixth number of an audit token.
        guard let token, token.count == 32 else { return false }
        return token.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: pid_t.self) } == getpid()
    }
}

/// What happens to one connection of a selected application.
enum RelayAdmission: Equatable {
    case relay, leave, refuse

    /// `tunnel` nil: next to the VPN of another application, for which only IPv4 has a direct route.
    static func decide(_ endpoint: NWEndpoint?, _ tunnel: ApplicationFlowPlan.Tunnel?, _ paths: RelayTunnel.Paths?) -> Self {
        guard let endpoint else { return .relay } // A UDP socket that has not said where it sends.
        guard case .hostPort(let host, let port) = endpoint, port.rawValue != 0, port.rawValue != 53 else { return .refuse }
        switch (host, tunnel) {
        case (.ipv4, .through):
            guard let paths, let address = ApplicationRouteQueue.address(of: endpoint) else { return .refuse }
            return paths.leaves(PolicyCore.IPv4Address(rawValue: address)) ? .leave : .relay
        case (.ipv4, _): return .relay
        // Out of the VPN over the network's own IPv6. Into it only IPv4 goes; the program tries that next.
        case (.ipv6, .around): return .relay
        default: return .refuse
        }
    }
}
#endif
