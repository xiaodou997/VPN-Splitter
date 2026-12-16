// SPDX-License-Identifier: MIT
import PolicyCore

extension ExternalPlanner {
    /// EX-INT-14. The caller has already established one physical default, one
    /// tunnel and the upper /1. Require a complete partition, never a percentage.
    static func hasSegmentedDefault(_ observation: ExternalObservation, vpn: ExternalInterface,
                                    physical: ExternalPhysicalPath) -> Bool {
        guard vpn.addresses.count == 1, let address = vpn.addresses.first,
              address != physical.gateway, !isReserved(address),
              !isUnroutableForDirect(physical.gateway) else { return false }
        let nextHop = address.description
        var segments: [IPv4CIDR] = []
        for row in observation.routes where !row.scoped && row.destination.prefixLength > 0 {
            let length = row.destination.prefixLength
            if row.interface == vpn.name {
                // A local point-to-point host is not part of the coverage proof.
                if length == 32, row.destination.networkAddress == address,
                   row.gateway == nextHop, row.flags == "UH", row.usable { continue }
                guard length <= 24, segments.count < 64, row.flags == "UGSc",
                      row.usable, row.gateway == nextHop else { return false }
                segments.append(row.destination)
            } else if length < 32 {
                // Preserve ordinary connected links, loopback and local multicast.
                // An existing bounded exception still needs target-by-target review.
                if isLocalLink(row, in: observation) { continue }
                if length >= 24, row.interface == physical.interface, row.usable,
                   row.gateway == physical.gateway.description, row.flags.contains("G") { continue }
                return false
            }
        }

        // An exact tie with a connected or previously installed exception
        // cannot be resolved by ordering the printed table.
        let keys = Set(segments)
        guard !observation.routes.contains(where: {
            !$0.scoped && $0.interface != vpn.name && keys.contains($0.destination)
        }) else { return false }
        var cursor: UInt64 = 1 << 24 // Exactly 0/8 is outside the covered interval.
        var sawLocalGap = false
        for segment in segments.sorted() {
            let start = UInt64(segment.networkAddress.rawValue)
            guard start >= cursor else { return false }
            if start > cursor {
                guard !sawLocalGap, start - cursor == 256, cursor.isMultiple(of: 256),
                      let gap = try? IPv4CIDR(address: IPv4Address(rawValue: UInt32(cursor)), prefixLength: 24),
                      isLocalGap(gap, in: observation) else { return false }
                sawLocalGap = true
            }
            cursor = start + segment.addressCount
        }
        return cursor == 1 << 32
    }

    private static func isLocalLink(_ row: ExternalRoute, in observation: ExternalObservation) -> Bool {
        if row.interface == "lo0", row.flags == "UCS", row.usable,
           row.destination.description == "127.0.0.0/8" { return true }
        guard let link = observation.interfaces.first(where: { $0.name == row.interface }),
              link.isUp, !link.isTunnelCandidate, let index = link.linkIndex, index > 0,
              row.gateway == "link#\(index)" else { return false }
        // Darwin also publishes link-local and multicast parents without a
        // matching interface address. Neither can fill a gap or become a target.
        if row.flags == "UmCS", row.destination.description == "224.0.0.0/4" { return true }
        guard (row.flags == "UC" || row.flags == "UCS"), row.isConnectedLANEvidence else { return false }
        return row.destination.description == "169.254.0.0/16" ||
            (link.networks.contains(row.destination) && link.addresses.contains(where: row.destination.contains))
    }

    private static func isLocalGap(_ gap: IPv4CIDR, in observation: ExternalObservation) -> Bool {
        guard ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"].contains(where: {
            (try? IPv4CIDR($0))?.contains(gap.networkAddress) == true
        }) else { return false }
        let links = observation.interfaces.filter { $0.isUp && $0.addresses.contains(where: gap.contains) }
        guard links.count == 1, let link = links.first, !link.isTunnelCandidate,
              link.addresses.contains(where: {
                  gap.contains($0) && $0 != gap.networkAddress && $0.rawValue != gap.networkAddress.rawValue + 255
              }) else { return false }
        let parents = observation.routes.filter { $0.destination == gap }
        guard parents.count == 1, let parent = parents.first, !parent.scoped else { return false }
        return parent.interface == link.name && isLocalLink(parent, in: observation)
    }
}
