// SPDX-License-Identifier: MIT
// TEST DOUBLE: no sockets, packets or cryptography. tests/packet_flow covers the real pump.
import Foundation
import NetworkExtension

public final class SplitterPacketFlowBackend: @unchecked Sendable {
    nonisolated(unsafe) public static var break_: (@Sendable () -> Void)?
    public static func start(provider: NEPacketTunnelProvider, configuration: TunnelConfiguration, mtu: Int,
                             isCurrent: @escaping @Sendable () -> Bool,
                             failure: @escaping @Sendable (Int) -> Void) throws -> SplitterPacketFlowBackend {
        precondition(isCurrent())
        Trace.shared.record("engineStart " + endpoints(configuration)); break_ = { failure(1) }
        return .init()
    }
    private static func endpoints(_ value: TunnelConfiguration) -> String {
        value.peers.map { $0.endpoint?.stringRepresentation ?? "-" }.joined(separator: ",")
    }
    public func hasHandshake() -> Bool { false }
    public func refresh(_ configuration: TunnelConfiguration) { Trace.shared.record("engineRefresh " + Self.endpoints(configuration)) }
    public func stop() { Trace.shared.record("engineStop"); Self.break_ = nil }
}
