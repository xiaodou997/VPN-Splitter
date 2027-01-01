// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import Network
import PolicyCore

/// Only decisions that differ from the underlying path need a replacement
/// connection. All rows are considered together before selecting an interface.
struct OrderedRelay: Sendable {
    let policy: OrderedPolicy
    private let plan: ApplicationFlowPlan
    private let table: RegionTable?
    private let usesNames: Bool
    var slot: Int { plan.slotCount - 1 }

    init?(_ plan: ApplicationFlowPlan, table: () throws -> RegionTable) throws {
        guard let bytes = plan.order else { return nil }
        self.plan = plan
        self.table = plan.regions.isEmpty ? nil : try table()
        let policy = try OrderedRules.decode(bytes, way: plan.tunnel == .through ? .only : .except,
                                             owners: plan.applications.map(\.identifier), regions: Set(plan.regions))
        if plan.ipv6Tunnel == nil, policy.entries.contains(where: { if case .ipv6 = $0.target { true } else { false } }) {
            throw ApplicationFlowError.invalid
        }
        self.policy = policy
        usesNames = policy.entries.contains { $0.target.usesNames }
    }

    struct Flow: Sendable {
        let relay: OrderedRelay
        let application: String?
        let first: NWEndpoint
        let hostname: String?

        var firstPortIs443: Bool {
            guard case .hostPort(_, let port) = first else { return false }
            return port.rawValue == 443
        }

        /// Called only for an otherwise undecidable external connection.
        func candidate(_ web: WebCandidates, now: UInt64, ipv6: ExternalIPv6Relay? = nil) -> WebCheck? {
            guard relay.plan.tunnel == nil, case .hostPort(let host, let port) = first,
                  port == 80 || port == 443 else { return nil }
            let address: WebCandidates.Address
            switch host {
            case .ipv4(let raw):
                guard raw.interface == nil, let ip = ApplicationRouteQueue.address(of: first) else { return nil }
                address = .v4(ip)
            case .ipv6(let raw):
                guard raw.interface == nil, relay.plan.ipv6Tunnel == web.tunnel else { return nil }
                address = .v6(raw.rawValue.reduce(UInt128.zero) { $0 << 8 | UInt128($1) })
            default: return nil
            }
            guard web.entries.contains(where: { $0.address == address && now < $0.until }) else { return nil }
            if case .v6(let raw) = address {
                let ip = PolicyCore.IPv6Address(rawValue: raw)
                guard ExternalIPv6Target.allowed(ip), ipv6?.allows(ip) == true else { return nil }
            }
            return WebCheck(flow: self, address: address, port: port.rawValue, initial: web)
        }

        func way(_ endpoint: NWEndpoint, paths: RelayTunnel.Paths?, ipv6: ExternalIPv6Relay?,
                 missingName: (() -> Void)? = nil, matched: ((Int) -> Void)? = nil,
                 observe: ((String?, Int?, Bool) -> Void)? = nil,
                 unavailableIPv6: (() -> Void)? = nil) -> RegionRelay.Way {
            let plan = relay.plan
            guard case .hostPort(let host, let port) = endpoint, port.rawValue != 53, port.rawValue != 0 else { return .system }
            if plan.tunnel != nil && paths == nil { return .refuse }
            var facts = OrderedPolicy.Input(application: application)
            switch host {
            case .ipv4(let raw):
                guard raw.interface == nil, let ip = ApplicationRouteQueue.address(of: endpoint),
                      !plan.resolvers.contains(ip), !plan.direct.contains(where: { $0.contains(ip) }) else { return .system }
                let address = PolicyCore.IPv4Address(rawValue: ip)
                if let paths, plan.tunnel != nil {
                    guard !paths.leaves(address) else { return .system }
                } else if !ExternalPlanner.publicApplicationHost(address) { return .system }
                facts.ipv4 = address
                facts.region = relay.table?.code(ipv4: ip)
            case .ipv6(let address):
                guard address.interface == nil else { return .system }
                let ip = PolicyCore.IPv6Address(rawValue: address.rawValue.reduce(UInt128.zero) { $0 << 8 | UInt128($1) })
                guard ExternalIPv6Target.allowed(ip), plan.tunnel != nil || ipv6 != nil else { return .system }
                facts.ipv6 = ip
                facts.region = relay.table?.code(ipv6: UInt64(ip.rawValue >> 64))
            default: return .system
            }
            if relay.usesNames && endpoint == first { facts.names = OrderedRules.names(hostname) }
            let answer = relay.policy.decide(facts)
            observe?(facts.region, answer.certainIndex, answer.uncertain || answer.index != answer.certainIndex)
            if let index = answer.certainIndex { matched?(index) }
            if answer.uncertain {
                if facts.names == nil, plan.tunnel == nil { missingName?() }
                return plan.tunnel == .through ? .refuse : .system
            }
            if plan.tunnel == .through {
                if answer.action != .vpn { return .system }
                return facts.ipv6 == nil ? .selected : .refuse
            }
            guard answer.action == .direct else { return .system }
            if let address = facts.ipv6, plan.tunnel == nil, ipv6?.allows(address) != true {
                unavailableIPv6?()
                return .system
            }
            return .selected
        }
    }

    struct WebCheck: Sendable {
        let flow: Flow
        let address: WebCandidates.Address
        let port: UInt16
        let initial: WebCandidates

        /// A DNS entry is only a candidate. The same exact name must be live
        /// both when the flow arrived and when the decision is made.
        func directRow(_ name: String?, current: WebCandidates, now: UInt64, ipv6: ExternalIPv6Relay? = nil) -> Int? {
            if case .v6 = address, flow.relay.plan.ipv6Tunnel != current.tunnel { return nil }
            guard let name, let key = OrderedRules.names(name)?.first, current.tunnel == initial.tunnel,
                  [initial, current].allSatisfy({ snapshot in
                      snapshot.entries.contains { $0.address == address && $0.key == key && now < $0.until }
                  }) else { return nil }
            let confirmed = Flow(relay: flow.relay, application: flow.application, first: flow.first, hostname: name)
            var row: Int?
            guard confirmed.way(flow.first, paths: nil, ipv6: ipv6, matched: { row = $0 }) == .selected,
                  let row, flow.relay.policy.entries[row].target.usesNames else { return nil }
            return row
        }
    }

    func flow(_ endpoint: NWEndpoint?, hostname: String?, source: ApplicationFlowPlan.SourceMatch?,
              bound: Bool, own: Bool, identified: Bool) -> Flow? {
        guard !bound, !own, let endpoint else { return nil }
        // The empty string is not a valid signing identifier. It means an
        // identified, unrelated app, distinct from a missing or stale identity.
        let owner = source?.owner ?? (identified && source == .unselected ? "" : nil)
        return .init(relay: self, application: owner, first: endpoint, hostname: hostname)
    }
}
#endif
