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
    var gateway = "192.168.1.1", lan = "192.168.1.0/24", mtu = 1500
    func constraints(context: PlanContext) throws -> IPv4ConstraintInput {
        .init(context: context, infrastructure: [
            .init(id: "physical-gateway", role: .physicalGateway, cidr: try IPv4CIDR(gateway + "/32")),
            .init(id: "physical-lan-0", role: .physicalLAN, cidr: try IPv4CIDR(lan))])
    }
    func resolvedMTU(_ configured: Int?) throws -> Int { min(configured ?? 1280, mtu - 80) }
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
