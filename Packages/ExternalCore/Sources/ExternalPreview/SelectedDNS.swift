// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import Network
import PolicyCore
import ProviderConfiguration
import SystemConfiguration

/// No app identity, IP address or region is available at DNS time.
struct SelectedDNS: Sendable {
    let list: SplitList
    let bases: Set<String>
    private let policy: OrderedPolicy
    private let rules: [ExternalSavedRule]

    static func choices(_ list: SplitList) -> Set<String> {
        guard list.needsOrdering(.except) else { return [] }
        var values = Set<String>()
        for rule in list.enabledRules where rule.path(.except) == .direct && rule.sourceApp == nil {
            if rule.kind == .domainSuffix { values.insert(rule.target) }
            if rule.kind == .geoSite, let group = GeoSite.find(rule.target) { values.formUnion(group.suffixes) }
        }
        return values
    }

    static func registration(_ list: SplitList, adding bases: Set<String>) -> Set<String> {
        bases.union(list.enabledRules.filter { $0.kind == .domainSuffix && $0.path(.except) == .direct }.map(\.target))
    }

    init(_ list: SplitList, bases: Set<String>) throws {
        guard !bases.isEmpty, bases.isSubset(of: Self.choices(list)),
              Self.registration(list, adding: bases).count <= Wildcard.maximum else { throw ApplicationSplitFailure.web }
        self.list = try list.validated()
        self.bases = bases
        rules = list.enabledRules
        let owners = Array(Set(rules.compactMap { $0.sourceApp?.identifier })).sorted()
        let bytes = try OrderedRules.encode(rules, way: .except, owners: owners)
        policy = try OrderedRules.decode(bytes, way: .except, owners: owners,
                                         regions: Set(rules.filter { $0.kind == .region }.map(\.target)))
    }

    func allows(_ name: String) -> Bool {
        guard bases.contains(where: { Wildcard.covers($0, name) }),
              let names = OrderedRules.names(name) else { return false }
        let result = policy.decide(.init(names: names))
        guard !result.uncertain, result.action == .direct, let index = result.index else { return false }
        let row = rules[index]
        return row.sourceApp == nil && [.domain, .domainSuffix, .geoSite].contains(row.kind)
    }

    /// Permit a standard recursive A question, optionally with a single empty EDNS OPT.
    /// Never send the caller's additional sections or flags to a different resolver.
    func question(_ query: NameQuery, id: UInt16) -> NameQuery? {
        guard query.kind == .ipv4, allows(query.name) else { return nil }
        let standard = ManagedDNSMessage.question(query.name, .ipv4, id: id)
        let bytes = [UInt8](query.message)
        guard bytes[2] == 1, bytes[3] == 0, bytes[10] == 0 else { return nil }
        if bytes[11] == 1 {
            let opt = Array(bytes.dropFirst(standard.count))
            guard opt.count == 11, opt.prefix(3).elementsEqual([0, 0, 41]),
                  opt.dropFirst(5).allSatisfy({ $0 == 0 }) else { return nil }
        } else if bytes[11] != 0 || bytes.count != standard.count { return nil }
        return NameQuery(standard)
    }

    static func accepted(_ data: Data, for question: NameQuery, original: NameQuery) -> Data? {
        guard data.count <= 512, question.matches(data), question.name == original.name,
              data[data.startIndex + 2] & 2 == 0,
              case .addresses(let found) = ManagedDNSMessage.reply(data, to: question.name, .ipv4, id: question.id),
              !found.ipv4.isEmpty, found.ipv4.allSatisfy(ExternalPlanner.publicApplicationHost) else { return nil }
        // Keep the resolver's TTLs and CNAME chain. Restore only the transaction ID.
        return Data(original.message.prefix(2)) + data.dropFirst(2)
    }
}

struct DNSCounts: Equatable {
    var local = 0
    var fallback = 0
    var original = 0
}

/// Pinned to one physical service, not the VPN's global DNS.
final class PhysicalDNS: Sendable {
    typealias Send = @Sendable (NameQuery, NameServer) async -> Data?
    private let path: ApplicationPath
    private let server: NameServer?
    private let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])

    init(_ path: ApplicationPath) {
        self.path = path
        server = Self.current(path, question: nil, own: nil)
        monitor.start(queue: DispatchQueue(label: "vpnsplitter.selected-dns"))
    }

    deinit { monitor.cancel() }

    func send(_ question: NameQuery, own: NameServer) async -> Data? {
        let current = monitor.currentPath
        guard current.status == .satisfied, let server, let index = path.link.linkIndex,
              let interface = current.availableInterfaces.first(where: {
                  $0.index == Int(index) && $0.name == path.link.name && ($0.type == .wifi || $0.type == .wiredEthernet)
              }),
              Self.current(path, question: question.name, own: own) == server,
              let address = try? PolicyCore.IPv4Address(server.host),
              let source = ExternalIPv4PathProbe.selection(address, boundTo: index).address,
              path.link.addresses.contains(where: { $0.rawValue == source }), !Task.isCancelled,
              let reply = await NameLookup.forwardOnce(question, to: server, interface: interface),
              !Task.isCancelled, monitor.currentPath.status == .satisfied,
              Self.current(path, question: question.name, own: own) == server else { return nil }
        return reply
    }

    private static func current(_ path: ApplicationPath, question: String?, own: NameServer?) -> NameServer? {
        guard let store = SCDynamicStoreCreate(nil, "VPN Splitter DNS" as CFString, nil, nil),
              let values = SCDynamicStoreCopyMultiple(store, nil,
                    ["State:/Network/Service/[^/]+/(DNS|IPv4)"] as CFArray) as? [String: Any] else { return nil }
        return choose(path, values: values, question: question, own: own)
    }

    static func choose(_ path: ApplicationPath, values: [String: Any], question: String?, own: NameServer?) -> NameServer? {
        let key = "State:/Network/Service/" + path.physical.service
        guard let state = values[key + "/IPv4"] as? [String: Any],
              state["InterfaceName"] as? String == path.link.name,
              state["Router"] as? String == path.physical.gateway.description,
              let addresses = state["Addresses"] as? [String], !addresses.isEmpty,
              Set(addresses).isSubset(of: Set(path.link.addresses.map(\.description))),
              let dns = values[key + "/DNS"] as? [String: Any],
              dns["SupplementalMatchDomains"] == nil, dns["ServerURL"] == nil, dns["ServerName"] == nil,
              dns["ServerPort"] == nil || dns["ServerPort"] as? Int == 53,
              let host = (dns["ServerAddresses"] as? [String])?.first,
              let ip = try? PolicyCore.IPv4Address(host), ip.description == host,
              !ExternalPlanner.isUnroutableForDirect(ip), !path.link.addresses.contains(ip),
              !path.vpn.addresses.contains(ip),
              ExternalPlanner.publicApplicationHost(ip) || path.physical.networks.contains(where: { $0.contains(ip) })
        else { return nil }
        if let question {
            for (key, value) in values where key.hasSuffix("/DNS") {
                guard let item = value as? [String: Any] else { return nil }
                if let own, item["ServerAddresses"] as? [String] == [own.host],
                   item["ServerPort"] as? Int == Int(own.port) { continue }
                guard let raw = item["SupplementalMatchDomains"] else { continue }
                guard let domains = raw as? [String] else { return nil }
                for domain in domains {
                    let base = domain.lowercased().trimmingCharacters(in: ["."])
                    if !base.isEmpty && Wildcard.covers(base, question) { return nil }
                }
            }
        }
        return NameServer(host)
    }
}
#endif
