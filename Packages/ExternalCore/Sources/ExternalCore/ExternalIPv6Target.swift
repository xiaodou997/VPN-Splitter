// SPDX-License-Identifier: MIT
import PolicyCore

/// A common, deliberately narrow scope for manual entries, DNS and DB-IP hits.
/// This check alone never authorizes a connection (ADR-EX-IP6-03).
public enum ExternalIPv6Target {
    public static let maximumManual = 64
    private static let special = ["2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20"].map { try! IPv6CIDR($0) }
    public static func allowed(_ address: IPv6Address) -> Bool {
        address.rawValue >> 125 == 1 && !special.contains { $0.contains(address) }
    }
    public static func allowed(_ block: IPv6CIDR) -> Bool {
        block.prefixLength >= 64 && allowed(block.networkAddress)
    }
}
