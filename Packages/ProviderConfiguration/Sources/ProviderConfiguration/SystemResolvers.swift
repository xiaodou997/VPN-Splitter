// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import PolicyCore
import SystemConfiguration

/// The servers that this Mac would ask for a name if VPN Splitter were not there. Read only.
public enum SystemResolvers {
    /// `own`: the server that VPN Splitter itself is, to which the system sends these names now.
    public static func servers(for name: String, except own: NameServer) -> [NameServer] {
        guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter resolvers" as CFString, nil, nil),
              let values = SCDynamicStoreCopyMultiple(store, ["State:/Network/Global/DNS"] as CFArray,
                                                      ["State:/Network/Service/[^/]+/DNS"] as CFArray) as? [String: Any] else { return [] }
        let global = values["State:/Network/Global/DNS"] as? [String: Any]
        return choose(name, global: global, services: values.sorted { $0.key < $1.key }.compactMap { $0.key.contains("/Service/") ? $0.value as? [String: Any] : nil }, own: own)
    }

    /// Like the system: the server for the longest matching domain, and otherwise the general one.
    static func choose(_ name: String, global: [String: Any]?, services: [[String: Any]], own: NameServer) -> [NameServer] {
        var best: (length: Int, order: Int, servers: [NameServer])?
        for service in services {
            let list = servers(service)
            guard !list.isEmpty, !list.contains(own), let domains = service["SupplementalMatchDomains"] as? [String] else { continue }
            let orders = service["SupplementalMatchOrders"] as? [Int] ?? []
            for (index, text) in domains.enumerated() {
                let domain = text.lowercased().trimmingCharacters(in: ["."])
                guard domain.isEmpty || Wildcard.covers(domain, name) else { continue }
                let order = orders.indices.contains(index) ? orders[index] : .max
                if best.map({ (-domain.utf8.count, order) < (-$0.length, $0.order) }) ?? true { best = (domain.utf8.count, order, list) }
            }
        }
        return best?.servers ?? servers(global ?? [:]).filter { $0 != own }
    }
    private static func servers(_ values: [String: Any]) -> [NameServer] {
        let port = (values["ServerPort"] as? Int).flatMap(UInt16.init(exactly:)) ?? 53
        return (values["ServerAddresses"] as? [String] ?? []).map { .init($0, port: port) }
    }
}
#endif
