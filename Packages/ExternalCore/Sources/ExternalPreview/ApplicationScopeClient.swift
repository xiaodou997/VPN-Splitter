// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalControl
import ExternalCore
import PolicyCore

@MainActor final class ApplicationScopeClient {
    private let client: RouteServiceClient
    init(id: UUID, index: UInt32) {
        client = RouteServiceClient(session: id, index: index)
    }
    func begin() async throws { try await client.send(.begin) }
    func update(_ requested: [UInt32], release: [UInt32]) async throws {
        try await client.send(.update, add: requested, release: release)
    }
    func close() async throws {
        defer { client.close() }
        try await client.send(.stop)
    }

    /// Before a session: after an app update the previous service still runs.
    static func useInstalledService() async throws {
        guard markerAbsent else { throw ApplicationSplitFailure.scopeRecovery }
        try await RouteServiceClient.registerAgainIfUpdated()
    }

    static func audit() async throws {
        let client = RouteServiceClient(session: UUID(), index: 0)
        defer { client.close() }
        try await client.send(.audit)
    }

    nonisolated static var markerAbsent: Bool {
        var info = stat()
        return lstat("/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial/active", &info) == -1 && errno == ENOENT
    }
}

extension ApplicationPath {
    /// Compare against the unmodified baseline, except for exactly the rows
    /// just acknowledged on this connection. No trust in an arbitrary /32.
    func matches(_ initial: Self, granted: Set<UInt32>) -> Bool {
        guard !granted.isEmpty else { return self == initial }
        guard granted.count <= 48, physical == initial.physical, link == initial.link, vpn == initial.vpn,
              pattern == initial.pattern, dns == initial.dns, routes.isSuperset(of: initial.routes) else { return false }
        let additions = routes.subtracting(initial.routes)
        guard additions.count == granted.count,
              Set(additions.map { $0.destination.networkAddress.rawValue }) == granted else { return false }
        return additions.allSatisfy { row in
            row.destination.prefixLength == 32 && row.scoped && row.usable &&
            ExternalPlanner.publicApplicationHost(row.destination.networkAddress) &&
            row.gateway == physical.gateway.description && row.interface == link.name &&
            Set("UGHIS2").isSubset(of: Set(row.flags)) && !row.flags.contains { "WLDMBR".contains($0) }
        }
    }
}
#endif
