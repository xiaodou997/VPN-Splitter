// SPDX-License-Identifier: MIT
@preconcurrency import NetworkExtension
import PolicyCore
import ProviderConfiguration

/// Where this tunnel runs, for the part of the extension that passes on the connections of
/// selected applications (ADR-MG-APP-01). A build without that part hears nothing.
struct ManagedTunnelPath: Equatable, Sendable {
    /// The network under the tunnel. Nil while there is none.
    var physical: String?
    /// The local network, the server and the like.
    var outside: [IPv4CIDR]
    /// What the VPN accepts. Empty: everything.
    var ranges: [IPv4CIDR]
    /// What the routes already treat as the list says.
    var listed: [IPv4CIDR]
}
@MainActor
enum ManagedTunnelPaths {
    static var changed: ((ManagedTunnelPath?, NEPacketTunnelProvider?) -> Void)?
    private static var last: ManagedTunnelPath?

    /// The system works with these settings now, or the network under them is gone.
    static func use(_ network: ManagedUnderlaySnapshot?, _ filter: ManagedTrafficRules.Filter, _ listed: [IPv4CIDR], _ provider: NEPacketTunnelProvider?) {
        tell(.init(physical: network?.interface, outside: filter.direct, ranges: filter.ranges ?? [], listed: listed), provider)
    }
    static func end() { tell(nil, nil) }
    private static func tell(_ next: ManagedTunnelPath?, _ provider: NEPacketTunnelProvider?) {
        guard next != last else { return }
        last = next; changed?(next, provider)
    }
}
