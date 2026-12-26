// SPDX-License-Identifier: MIT
import PolicyCore

/// Network epoch view only. Raw rows remain authoritative for ownership/readback.
/// ADR-EX-INT-11 drops cloned neighbor cache rows from the comparison entirely,
/// subsuming the ADR-EX-INT-04 RTF_IFREF normalization for the same exact pattern.
/// ADR-EX-INT-19 adds the cloned broadcast and multicast rows.
public enum ExternalRouteEpoch {
    /// Exactly UP/HOST/LLINFO/WASCLONED/IFSCOPE, for a neighbor, a broadcast or a multicast
    /// address, with or without IFREF. The kernel makes such a row whenever any program
    /// picks a path to the address, and drops it later. No route decision depends on it.
    static let cloned: Set<String> = ["UHLWI", "UHLWIi", "UHLWbI", "UHLWbIi", "UHmLWI", "UHmLWIi"]

    /// Static, owned (G/S/PROTO2), non-/32 and any other flag combination stay in the view.
    private static func isCloned(_ row: ExternalRoute) -> Bool {
        row.destination.prefixLength == 32 && cloned.contains(row.flags)
    }
    public static func rows(_ routes: Set<ExternalRoute>) -> Set<ExternalRoute> {
        let retained = routes.filter { !isCloned($0) }
        // Ambiguity never widens the exemption: a drop that would empty a non-empty
        // table falls back to the raw set. Retained rows are unmodified, so key
        // collapse cannot occur.
        return retained.isEmpty && !routes.isEmpty ? routes : retained
    }

    /// For logs: the kind of each row, without an address, gateway or interface name.
    public static func shapes(_ rows: Set<ExternalRoute>, limit: Int = 2) -> String {
        let rendered = rows.map { row in
            let kind = row.interface.hasPrefix("utun") ? "utun" : (row.interface.hasPrefix("en") ? "en" : "other")
            let flags = row.flags.filter { "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".contains($0) }.prefix(24)
            let gateway = (try? IPv4Address(row.gateway)) != nil ? "ipv4" : (row.gateway.hasPrefix("link#") ? "link" : "other")
            return "p\(row.destination.prefixLength)/f=\(flags)/if=\(kind)/gw=\(gateway)/expired=\(row.isExpired)"
        }.sorted()
        let head = rendered.prefix(limit).joined(separator: ",")
        return rendered.count > limit ? head + ",+\(rendered.count - limit)" : head
    }
}
