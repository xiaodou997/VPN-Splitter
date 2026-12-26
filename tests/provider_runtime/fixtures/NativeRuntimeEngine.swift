// SPDX-License-Identifier: MIT
// TEST DOUBLE: no sockets, packets or cryptography. tests/packet_flow covers the real pump.
import Foundation
import NetworkExtension

public final class SplitterPacketFlowBackend: @unchecked Sendable {
    nonisolated(unsafe) public static var break_: (@Sendable () -> Void)?
    /// Whether the engine would answer in place of the VPN.
    nonisolated(unsafe) public static var refuses: (@Sendable (Data) -> Bool)?
    nonisolated(unsafe) public static var counts: (@Sendable (Int, Int) -> Void)?
    public static func start(provider: NEPacketTunnelProvider, configuration: TunnelConfiguration, mtu: Int,
                             isCurrent: @escaping @Sendable () -> Bool,
                             refuse: @escaping @Sendable (Data) -> Data?,
                             count: @escaping @Sendable (Int, Int) -> Void,
                             failure: @escaping @Sendable (Int) -> Void) throws -> SplitterPacketFlowBackend {
        precondition(isCurrent())
        Trace.shared.record("engineStart " + endpoints(configuration)); break_ = { failure(1) }; refuses = { refuse($0) != nil }; counts = count
        Trace.shared.record("ranges " + configuration.peers.flatMap(\.allowedIPs).map(\.stringRepresentation).joined(separator: ","))
        return .init()
    }
    private static func endpoints(_ value: TunnelConfiguration) -> String {
        value.peers.map { $0.endpoint?.stringRepresentation ?? "-" }.joined(separator: ",")
    }
    public func hasHandshake() -> Bool { false }
    public func refresh(_ configuration: TunnelConfiguration) { Trace.shared.record("engineRefresh " + Self.endpoints(configuration)) }
    public func stop() { Trace.shared.record("engineStop"); Self.break_ = nil }
}
