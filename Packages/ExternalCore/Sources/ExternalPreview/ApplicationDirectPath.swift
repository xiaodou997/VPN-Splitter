// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation
import PolicyCore

/// No resolver or payload. UDP connect only asks the kernel to select a source.
/// The TCP handshake is exclusive to an explicitly confirmed application start.
enum ApplicationDirectPath {
    typealias Sample = ExternalIPv4PathProbe.Sample
    static let samples = Sample.allCases

    static func verifyRoutes(_ path: ApplicationPath, scoped: Bool = false, sites: [IPv4CIDR] = [],
                             lookup: (ExternalIPv4PathProbe.Sample, UInt32?) -> UInt32? = { ExternalIPv4PathProbe.source($0, $1).address }) throws {
        guard let index = path.link.linkIndex, index > 0 else { throw ApplicationSplitFailure.network }
        let physical = Set(path.link.addresses.map(\.rawValue))
        let tunnel = Set(path.vpn.addresses.map(\.rawValue))
        guard !physical.isEmpty, !tunnel.isEmpty, physical.isDisjoint(with: tunnel) else {
            throw ApplicationSplitFailure.network
        }
        // A sample inside the user's own sites leaves directly on purpose. It still
        // shows the bound path, but nothing about where other connections go.
        let original = Set(ExternalIPv4PathProbe.samples(outside: sites))
        for host in scoped ? [.upper] : samples {
            guard let normal = lookup(host, nil), (original.contains(host) ? tunnel : physical).contains(normal) else {
                throw ApplicationSplitFailure.originalRoute
            }
            guard let bound = lookup(host, index), physical.contains(bound) else {
                throw ApplicationSplitFailure.noDirectRoute
            }
        }
    }

    static func handshake(_ path: ApplicationPath) async throws {
        guard let index = path.link.linkIndex, index > 0 else { throw ApplicationSplitFailure.noDirectRoute }
        guard let local = try? await ExternalIPv4PathProbe.connect443(.upper, boundTo: index),
              path.link.addresses.contains(where: { $0.rawValue == local }) else {
            throw ApplicationSplitFailure.handshake
        }
    }
}
#endif
