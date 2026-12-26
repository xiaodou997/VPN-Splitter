// SPDX-License-Identifier: MIT
import Foundation
import ProviderConfiguration
import PolicyCore
import WireGuardKit

public enum ManagedWireGuardNativeInputError: String, Error {
    case conversion, projectionChanged
}

/// Converts the exact 08D snapshot to actual WireGuardKit model objects. Secrets
/// remain in memory; neither parser errors nor raw config are exposed as diagnostics.
/// Every requested configuration is a fresh reference, not the retained mutable one.
/// The whole file is compared first; only the part that runs then reaches the engine. The
/// interface keeps its IPv4 addresses alone, because the engine itself uses none of them.
public final class ManagedWireGuardNativeInput: CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let rules: ManagedTrafficRules
    private let interface: InterfaceConfiguration
    private let peers: [PeerConfiguration]

    public init(_ admitted: CheckedManagedWireGuardInput) throws {
        let native: TunnelConfiguration
        do {
            native = try admitted.withValidatedSource { source, _ in
                guard let text = String(data: source, encoding: .utf8) else {
                    throw ManagedWireGuardNativeInputError.conversion
                }
                return try SplitterNativeConfiguration.parseAdmittedText(text)
            }
        } catch { throw ManagedWireGuardNativeInputError.conversion }
        let metadata = admitted.metadata
        func explicitPrefix(_ value: String) -> String { value.contains("/") ? value : value + "/32" }
        guard native.peers.count == metadata.peers.count,
              native.interface.addresses.count == metadata.addresses.count,
              native.interface.listenPort.map(Int.init) == metadata.listenPort,
              native.interface.mtu.map(Int.init) == metadata.mtu,
              zip(native.peers, metadata.peers).allSatisfy({ peer, expected in
                  peer.allowedIPs.count == expected.allowedIPs.count &&
                  peer.persistentKeepAlive.map(Int.init) == expected.persistentKeepalive &&
                  (peer.preSharedKey != nil) == expected.hadPresharedKey &&
                  (expected.endpoint?.isIPv6 == true || peer.endpoint?.stringRepresentation == expected.endpoint?.display)
              }) else { throw ManagedWireGuardNativeInputError.projectionChanged }
        // IPv6 text has several spellings, so only the IPv4 part is compared as text.
        let part = admitted.part
        var interface = native.interface
        let addresses6 = try interface.addresses.filter(Self.isIPv6).map { try Self.network($0, single: true).networkAddress }
        guard part.addresses6.allSatisfy(addresses6.contains) else { throw ManagedWireGuardNativeInputError.projectionChanged }
        interface.addresses = interface.addresses.filter { !Self.isIPv6($0) }
        interface.dns = []; interface.dnsSearch = []
        guard interface.addresses.map(\.stringRepresentation) == part.addresses.map({ explicitPrefix($0.text) }) else {
            throw ManagedWireGuardNativeInputError.projectionChanged
        }
        peers = try part.peers.map { expected in
            var peer = native.peers[expected.index]
            let ranges = peer.allowedIPs.filter { !Self.isIPv6($0) }, ranges6 = part.addresses6.isEmpty ? [] : peer.allowedIPs.filter(Self.isIPv6)
            guard ranges.map(\.stringRepresentation) == expected.ranges.map({ explicitPrefix($0.text) }),
                  try part.addresses6.isEmpty || ranges6.map({ try Self.network($0) }) == expected.ranges6 else {
                throw ManagedWireGuardNativeInputError.projectionChanged
            }
            peer.allowedIPs = ranges + ranges6
            return peer
        }
        self.interface = interface; rules = admitted.rules
    }
    private static func isIPv6(_ range: IPAddressRange) -> Bool { range.stringRepresentation.contains(":") }
    private static func network(_ range: IPAddressRange, single: Bool = false) throws -> IPv6CIDR {
        let text = range.stringRepresentation
        do { return try IPv6CIDR(single ? String(text.prefix { $0 != "/" }) : text) } catch { throw ManagedWireGuardNativeInputError.projectionChanged }
    }
    /// Server names in the order of `makeConfiguration().peers`; nil where the file has an address.
    public var serverNames: [String?] { peers.map { $0.endpoint?.hostname() } }

    /// `servers` holds the resolved address for each name. The engine never resolves names.
    public func makeConfiguration(servers: [String?]) throws -> TunnelConfiguration {
        guard servers.count == peers.count else { throw ManagedWireGuardNativeInputError.conversion }
        let resolved = try zip(peers, servers).map { peer, address -> PeerConfiguration in
            guard let name = peer.endpoint, name.hostname() != nil else { return peer }
            guard let address, let endpoint = Endpoint(from: "\(address):\(name.port)"), endpoint.hostname() == nil else {
                throw ManagedWireGuardNativeInputError.conversion
            }
            var copy = peer
            copy.endpoint = endpoint
            return copy
        }
        return TunnelConfiguration(name: nil, interface: interface, peers: resolved)
    }
    public var description: String { "ManagedWireGuardNativeInput(<redacted>; native-model-only)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}
