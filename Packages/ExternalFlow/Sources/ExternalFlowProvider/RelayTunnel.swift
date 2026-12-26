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
        public init(physical: String?, tunnel: NWInterface?, outside: [IPv4CIDR] = [], ranges: [IPv4CIDR] = []) {
            self.physical = physical; self.tunnel = tunnel; self.outside = outside; self.ranges = ranges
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
