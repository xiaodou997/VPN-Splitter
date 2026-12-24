// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalControl
import ExternalCore
import PolicyCore

actor ApplicationScopeClient {
    private let id: UUID
    private let index: UInt32
    private var channel: ScopedChannel?
    private var sequence: UInt64 = 0

    init(id: UUID, index: UInt32) {
        self.id = id
        self.index = index
    }

    func send(_ addresses: [UInt32]) throws {
        if sequence == 0 {
            guard addresses.isEmpty else { throw ApplicationSplitFailure.network }
            channel = try ScopedChannel.connect()
        }
        guard let channel else { throw ApplicationSplitFailure.network }
        try channel.request(.init(id, sequence, index, sequence == 0 ? .begin : .require, addresses))
        sequence += 1
    }

    func close() throws {
        defer { channel = nil }
        if let channel, sequence > 0 {
            try channel.request(.init(id, sequence, index, .stop, []))
        }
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
