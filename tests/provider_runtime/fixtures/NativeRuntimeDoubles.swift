// SPDX-License-Identifier: MIT
// TEST DOUBLES: the Mac's network and the extension's own runtime object.
import Foundation
import NetworkExtension
import PolicyCore
import ProviderConfiguration

@MainActor
final class ManagedExtensionRuntime {
    static let shared: ManagedExtensionRuntime? = .init()
    func finishRun(_ attempt: UUID) { Trace.shared.record("finishRun") }
}
struct ManagedUnderlaySnapshot: Equatable, Sendable {
    var gateway = "192.168.1.1", lan = "192.168.1.0/24", mtu = 1500, interface = "en0"
    func constraints(context: PlanContext) throws -> IPv4ConstraintInput {
        .init(context: context, infrastructure: [
            .init(id: "physical-gateway", role: .physicalGateway, cidr: try IPv4CIDR(gateway + "/32")),
            .init(id: "physical-lan-0", role: .physicalLAN, cidr: try IPv4CIDR(lan))])
    }
    func resolvedMTU(_ configured: Int?) throws -> Int { min(configured ?? 1280, mtu - 80) }
}
/// What the part for selected applications was told about the tunnel, in order.
@MainActor
enum ToldPaths {
    static private(set) var all: [ManagedTunnelPath?] = []
    /// What the routes of the last path already do as the list says.
    static var listed: String { all.last??.listed.map(\.description).joined(separator: ",") ?? "-" }
    static func listen() { ManagedTunnelPaths.changed = { path, provider in precondition((path == nil) == (provider == nil)); all.append(path) } }
    /// "en0 -" is a network under a tunnel that takes everything, "- 10.0.0.0/8" none under one that does not.
    static func take() -> [String] {
        defer { all = [] }
        return all.map { path in path.map { ($0.physical ?? "-") + " " + ($0.ranges.isEmpty ? "-" : $0.ranges.map(\.description).joined(separator: ",")) } ?? "end" }
    }
}
@MainActor
final class ManagedUnderlayMonitor {
    typealias State = Result<ManagedUnderlaySnapshot, ManagedRunFailure>
    static var first: State = .success(.init())
    static weak var latest: ManagedUnderlayMonitor?
    private(set) var state: State = .failure(.network)
    private var changed: (() -> Void)?
    func start(changed: @escaping () -> Void) throws { state = Self.first; self.changed = changed; Self.latest = self }
    func stop() { changed = nil }
    func become(_ next: State) { state = next; changed?() }
}
