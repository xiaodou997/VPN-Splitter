// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import NetworkExtension
import ExternalFlowCore
import ExternalFlowWire
import ExternalCore

/// NSLock confined to synchronous helpers (Swift 6 forbids it in async bodies).
private final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}

enum ExternalFlowRelayEngineError: Error {
    case connectionFailed
    case connectionRefused
    case connectionTimedOut
    case connectionCancelled

    /// What the app's own connect() reports. A browser says "refused" or "took too
    /// long" then, and not that the Mac is offline.
    var flowError: POSIXErrorCode {
        switch self {
        case .connectionRefused: .ECONNREFUSED
        case .connectionTimedOut: .ETIMEDOUT
        case .connectionFailed, .connectionCancelled: .EHOSTUNREACH
        }
    }
}

/// NEAppProxyTCPFlow is not Sendable; ownership of the flow transfers exactly
/// once from handleNewFlow into its relay task.
private struct FlowBox: @unchecked Sendable {
    let flow: NEAppProxyTCPFlow
}

/// Same single-transfer pattern for NEAppProxyUDPFlow.
private struct UDPFlowBox: @unchecked Sendable {
    let flow: NEAppProxyUDPFlow
}

/// Executes DIRECT decisions for intercepted flows: TCP flows are dialed to the
/// original destination bound to the current physical interface, opened once
/// that connection is ready (the app's connect() succeeds only then), and
/// copied by a bounded bidirectional `ExternalFlowRelay`; UDP flows become
/// an endpoint-keyed bounded `ExternalFlowUDPRelay` (ADR-EX-FLOW-03). Decision
/// happens synchronously in `handle`; everything after `return true` is
/// fail-closed (the flow is closed on any error, limit or timeout, never
/// silently handed back). While paused (ADR-EX-INT-08), DIRECT-matched flows
/// are closed immediately instead of relayed, so a VPN outage cannot turn them
/// into silent direct connections. UDP flows expose no remote endpoint at
/// handleNewFlow time, so their descriptor carries no destination IP and only
/// APPLICATION/DOMAIN-class rules can match (ADR-EX-FLOW-03 decision 2).
/// No flow content is logged or persisted anywhere in this file.
final class ExternalFlowRelayEngine: @unchecked Sendable {
    private struct State {
        var policy: ExternalFlowPolicy?
        var generation = UUID()
        var lease: ApplicationFlowLease?
        var routes: ApplicationRouteQueue?
        var regions: RegionRelay?
        var dualStack = false
        var live: LiveMonitor?
        var ordered = false
        var orderedRelay: OrderedRelay?
        var ipv6: ExternalIPv6Relay?
        var network6: ExternalIPv6PathProbe.Forwarding?
        var flows6 = Set<UUID>()
        var pathLost = false
        var monitor: NWPathMonitor?
        var timer: DispatchSourceTimer?
        var valid: Bool {
            guard let lease else { return true }
            guard !pathLost, !lease.expired(at: .now) else { return false }
            guard lease.plan?.tunnel == nil else { return RelayTunnel.shared.paths != nil }
            return lease.plan?.interfaceIndex == physical.map { UInt32($0.index) }
        }
        var paused = false
        /// This session belongs to our own tunnel (ADR-MG-APP-01).
        var beside = false
        /// The one physical network, and next to our own tunnel all of them.
        var physical: NWInterface?
        var available: [NWInterface] = []
        /// Where relayed connections go. Next to our own tunnel it says so, also after a change of networks.
        var interface: NWInterface? {
            guard let tunnel = lease?.plan?.tunnel else { return physical }
            return tunnel == .through ? RelayTunnel.shared.paths?.tunnel : under
        }
        /// The network under our own tunnel.
        var under: NWInterface? {
            let name = RelayTunnel.shared.paths?.physical
            return available.first { $0.name == name }
        }
        var tunnelGone: Bool { lease?.plan?.tunnel != nil && RelayTunnel.shared.paths == nil }
        var checking: [UUID: TCPFlowPipe] = [:]
        var relays: [UUID: ExternalFlowRelay] = [:]
        var udpRelays: [UUID: ExternalFlowUDPRelay] = [:]
    }
    private let state = LockedBox(State())
    private let registry: ExternalFlowRelayRegistry
    private let limits: ExternalFlowRelayLimits
    private let monitorQueue = DispatchQueue(label: "io.github.xiaodou997.VPNSplitter.FlowRelay.Path")
    private let table: () throws -> RegionTable
    /// Places that connections to a region leave free for the selected applications.
    private static let reserve = 64

    init(limits: ExternalFlowRelayLimits = .default, table: @escaping () throws -> RegionTable = { try RegionTable.own.get() }) {
        self.limits = limits
        self.table = table
        self.registry = ExternalFlowRelayRegistry(limits: limits)
    }

    /// Installs the compiled policy (nil = pure probe) and starts tracking the
    /// physical interface. Called from startProxy.
    func start(policy: ExternalFlowPolicy?, session: UUID? = nil, beside: Bool = false, dualStack: Bool = false, ordered: Bool = false,
               didExpire: @escaping @Sendable () -> Void = {}) {
        let monitor = beside ? NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback]) : NWPathMonitor()
        let generation = UUID()
        let timer = session.map { _ in DispatchSource.makeTimerSource(queue: monitorQueue) }
        // The path reports its own loss. The timer only notices an app that has
        // stopped renewing, 10 seconds after its last message.
        monitor.pathUpdateHandler = { [weak self, state] path in
            let physical = path.availableInterfaces.filter {
                $0.type == .wifi || $0.type == .wiredEthernet
            }
            let lost = state.withLock { s in
                guard s.generation == generation else { return false }
                if beside { s.available = physical; return false }
                s.available = path.availableInterfaces.filter { $0.name.hasPrefix("utun") }
                s.physical = physical.count == 1 ? physical[0] : nil
                if let tunnel = s.lease?.web?.tunnel, !s.available.contains(where: { $0.index == Int(tunnel) }) {
                    s.pathLost = true
                }
                if s.lease?.plan != nil && !s.valid { s.pathLost = true }
                return s.pathLost
            }
            if lost, self?.stop(expiredGeneration: generation) == true { didExpire() }
        }
        timer?.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(100))
        timer?.setEventHandler { [weak self] in
            guard let self else { return }
            self.state.withLock { s in
                if s.generation == generation, let live = s.live, !live.active() {
                    live.close()
                    s.live = nil
                }
            }
            // Without the tunnel there is nothing to go around or through.
            self.state.withLock { if $0.generation == generation, $0.tunnelGone { $0.pathLost = true } }
            if self.stop(expiredGeneration: generation) { didExpire() }
        }
        state.withLock {
            $0.generation = generation
            $0.monitor = monitor
            $0.timer = timer
            $0.paused = false
            $0.beside = beside
            $0.dualStack = dualStack
            $0.ordered = ordered
            $0.pathLost = false
            $0.policy = policy
            $0.lease = session.map { ApplicationFlowLease(session: $0, now: .now) }
            monitor.start(queue: monitorQueue)
            timer?.resume()
        }
    }

    /// Install exactly once after the app has rechecked its saved selection.
    /// An expired or reordered message never extends the life of a policy.
    func accept(_ request: ApplicationFlowRequest, counters: ProbeCounters) throws -> ApplicationRouteQueue.Update {
        try state.withLock { s in
            guard var lease = s.lease, !s.pathLost else { throw ApplicationFlowError.unavailable }
            try lease.accept(request, now: .now)
            guard let plan = lease.plan, (plan.tunnel != nil) == s.beside else { throw ApplicationFlowError.unavailable }
            guard (plan.ipv6Tunnel != nil) == s.dualStack else { throw ApplicationFlowError.unavailable }
            guard (plan.order != nil) == s.ordered else { throw ApplicationFlowError.unavailable }
            if plan.tunnel != nil {
                guard RelayTunnel.shared.paths != nil else { throw ApplicationFlowError.unavailable }
            } else {
                guard let physical = s.physical, physical.index == Int(plan.interfaceIndex) else { throw ApplicationFlowError.unavailable }
            }
            if let web = lease.web {
                guard s.available.contains(where: { $0.index == Int(web.tunnel) }),
                      web.entries.allSatisfy({ entry in
                          switch entry.address {
                          case .v4(let raw): ExternalPlanner.publicApplicationHost(.init(rawValue: raw))
                          case .v6(let raw): s.dualStack && ExternalIPv6Target.allowed(.init(rawValue: raw))
                          }
                      })
                else { throw ApplicationFlowError.unavailable }
            }
            if request.sequence == 0 {
                s.orderedRelay = try OrderedRelay(plan, table: table)
                s.regions = try RegionRelay(plan, table: table)
                s.policy = s.ordered || plan.rules.rules.isEmpty ? nil : try ExternalFlowPolicy(rulesWire: plan.rules)
                s.routes = plan.scoped ? ApplicationRouteQueue() : nil
                counters.recordRulesLoaded(plan.applications.count, slots: plan.slotCount,
                                           dualSources: s.dualStack ? plan.sourceCount : nil,
                                           orderedRows: s.orderedRelay?.policy.entries.count)
            }
            let needed: ApplicationRouteQueue.Update
            // Only a validated, in-order renewal may invalidate an existing grant.
            // A late message from an earlier session must not affect this one.
            do {
                if let tunnel = plan.ipv6Tunnel, let entries = lease.ipv6 {
                    let network = try ExternalIPv6PathProbe.Forwarding(network: plan.interfaceIndex, tunnel: tunnel)
                    guard s.network6 == nil || s.network6 == network else { throw ApplicationFlowError.unavailable }
                    if s.ipv6?.revision != entries.revision {
                        let next = try ExternalIPv6Relay(plan, entries, table: table, unavailable: counters.missedIPv6, permit: network.permits)
                        // A withdrawn address must not keep a TCP or UDP grant.
                        if let old = s.lease?.ipv6, !Set(old.blocks).isSubset(of: entries.blocks) {
                            for id in s.flows6 {
                                if let relay = s.relays[id] { Task { await relay.cancel() } }
                                if let relay = s.udpRelays[id] { Task { await relay.cancel() } }
                            }
                        }
                        s.ipv6 = next
                    }
                    s.network6 = network
                }
                needed = try s.routes?.advance(granted: request.granted, refused: request.refused) ?? .init()
            } catch {
                if s.dualStack { s.pathLost = true }
                throw error
            }
            s.lease = lease
            return needed
        }
    }

    /// Answers a message now or, within its own limit, once a flow needs an address.
    /// `answer(nil)` means that the session has ended.
    func answer(_ request: ApplicationFlowRequest, _ update: ApplicationRouteQueue.Update, counters: ProbeCounters,
                _ answer: @escaping @Sendable (ApplicationRouteQueue.Update?) -> Void) {
        guard update.isEmpty, !counters.stoppedForFailures, let hold = request.hold, hold > 0,
              let routes = state.withLock({ $0.routes }) else { answer(update); return }
        routes.hold(for: .milliseconds(Int64(hold)), answer)
        if counters.stoppedForFailures { routes.wake() }
    }

    func stopLostDualStack() -> Bool {
        let lost = state.withLock { $0.dualStack && $0.pathLost ? $0.generation : nil }
        guard let lost else { return false }
        return stop(expiredGeneration: lost)
    }

    @discardableResult
    func stop(expiredGeneration: UUID? = nil) -> Bool {
        let previous: State? = state.withLock { s in
            if let expiredGeneration {
                guard s.generation == expiredGeneration, let lease = s.lease,
                      s.pathLost || lease.expired(at: .now) else { return nil }
            }
            let previous = s
            s = State()
            return previous
        }
        guard let previous else { return false }
        previous.live?.close()
        previous.routes?.stop()
        for pipe in previous.checking.values { pipe.shut() }
        previous.timer?.cancel()
        previous.monitor?.cancel()
        for relay in previous.relays.values { Task { await relay.cancel() } }
        for relay in previous.udpRelays.values { Task { await relay.cancel() } }
        return true
    }

    /// No interaction with the route queue or the policy lease sequence.
    func live(_ query: LiveQuery) -> Data? {
        let rows: [LiveConnection]? = state.withLock { s in
            guard s.lease?.session == query.session, s.orderedRelay != nil, !s.beside, s.valid else { return nil }
            if query.action == .open {
                s.live?.close()
                s.live = LiveMonitor(query.viewer)
            }
            guard let live = s.live, live.viewer == query.viewer else { return nil }
            if query.action == .close {
                live.close()
                s.live = nil
                return []
            }
            return live.poll()
        }
        guard let rows, let data = try? JSONEncoder().encode(LiveSnapshot(query, rows)),
              data.count <= LiveSnapshot.maximumBytes else { return nil }
        return data
    }

    private struct Admission: Sendable {
        let policy: ExternalFlowPolicy?
        let paused: Bool
        let interface: NWInterface?
        let generation: UUID
        let application: Bool
        let source: ApplicationFlowPlan.SourceMatch?
        var slot: Int? { source?.slot }
        var unverified: Bool { source == .unverified }
        var owner: String? { source?.owner }
        let routes: ApplicationRouteQueue?
        /// Never taken over: these connections go where the system's DNS goes.
        let resolvers: [UInt32]
        let tunnel: ApplicationFlowPlan.Tunnel?
        /// Nil while there is no room for more of them.
        let regions: RegionRelay?
        let ipv6: ExternalIPv6Relay?
        var monitor: LiveMonitor?
        var sample: LiveSample?
        var ordered: OrderedRelay.Flow?
        var web: WebCandidates?
        var original: NWInterface?
        var check: OrderedRelay.WebCheck?
        var refuse = false

        /// The slot of the region that this flow goes to. A selected application comes first. A
        /// program that chose its network interface itself keeps it, as other VPNs do for their server.
        func region(_ flow: NEAppProxyFlow, _ endpoint: NWEndpoint?) -> Int? {
            if let ordered { return ordered.relay.slot }
            guard owner == nil else { return nil }
            if let ipv6 {
                return ipv6.slot(endpoint, bound: flow.isBound,
                    own: RegionRelay.isOwn(flow.metaData.sourceAppSigningIdentifier, token: flow.metaData.sourceAppAuditToken))
            }
            guard let regions, let slot = regions.slot(endpoint), !flow.isBound,
                  !RegionRelay.isOwn(flow.metaData.sourceAppSigningIdentifier, token: flow.metaData.sourceAppAuditToken) else { return nil }
            return slot
        }
    }

    private func admission(_ flow: NEAppProxyFlow, _ endpoint: NWEndpoint?, counters: ProbeCounters) -> Admission? {
        let metadata = flow.metaData
        let identifier = metadata.sourceAppSigningIdentifier
        let code = metadata.sourceAppUniqueIdentifier
        let candidate: Admission? = state.withLock { s in
            let source = s.lease?.sources?.match(identifier: identifier, code: code)
            let authorized = s.lease == nil || source?.owner != nil
            // Left alone, they use the VPN as everything else does. Into the VPN nothing is left out.
            let crowded = s.relays.count + s.udpRelays.count + s.checking.count >= limits.maxConcurrent - Self.reserve
            if s.ordered {
                guard let relay = s.orderedRelay, s.valid, let first = endpoint,
                      let match = relay.flow(first, hostname: flow.remoteHostname, source: source,
                        bound: flow.isBound, own: RegionRelay.isOwn(identifier, token: metadata.sourceAppAuditToken),
                        identified: !identifier.isEmpty && code.count == 20) else { return nil }
                let six: Bool
                switch first {
                case .hostPort(.ipv6, _): six = true
                case .hostPort(.ipv4, _): six = false
                default: return nil
                }
                let tunnel = s.lease?.plan?.tunnel
                guard !crowded || source?.owner != nil || tunnel == .through else { return nil }
                let web = flow is NEAppProxyTCPFlow ? s.lease?.web : nil
                let original = web.flatMap { value in s.available.first { $0.index == Int(value.tunnel) } }
                return Admission(policy: nil, paused: s.paused, interface: s.interface, generation: s.generation,
                                 application: true, source: nil, routes: six ? nil : s.routes, resolvers: [],
                                 tunnel: tunnel, regions: nil, ipv6: six ? s.ipv6 : nil, monitor: s.live, ordered: match,
                                 web: web, original: original)
            }
            if s.dualStack {
                // Never guess the family of an unconnected UDP socket or a hostname.
                switch endpoint {
                case .hostPort(.ipv6, _):
                    guard let ipv6 = s.ipv6, s.valid, !crowded || source?.owner != nil else { return nil }
                    return Admission(policy: authorized ? s.policy : nil, paused: s.paused, interface: s.interface,
                                     generation: s.generation, application: true, source: source,
                                     routes: nil, resolvers: [], tunnel: nil, regions: nil, ipv6: ipv6)
                case .hostPort(.ipv4, _): break
                default: return nil
                }
            }
            return Admission(policy: authorized ? s.policy : nil, paused: s.paused || !s.valid,
                             interface: s.interface, generation: s.generation, application: s.lease != nil,
                             source: source, routes: s.routes,
                             resolvers: s.lease?.plan?.resolvers ?? [], tunnel: s.lease?.plan?.tunnel,
                             regions: crowded && s.regions?.tunnel != .through ? nil : s.regions, ipv6: nil)
        }
        guard var ticket = candidate else { return nil }
        if let match = ticket.ordered {
            var missing = false
            let observer: ((String?, Int?, Bool) -> Void)? = ticket.monitor.map { monitor in
                { region, row, uncertain in
                    ticket.sample = monitor.add(.init(source: identifier, hostname: LiveMonitor.domain(match.hostname),
                        region: region, udp: flow is NEAppProxyUDPFlow, ipv6: ticket.ipv6 != nil, rule: row, uncertain: uncertain,
                        udp443: match.firstPortIs443))
                }
            }
            let ipv6 = ticket.ipv6
            switch match.way(match.first, paths: RelayTunnel.shared.paths, ipv6: ipv6,
                             missingName: { missing = true }, matched: counters.matchedRow, observe: observer,
                             unavailableIPv6: { ticket.sample?.update { $0.ipv6PathUnavailable = true } }) {
            case .selected: break
            case .refuse: ticket.refuse = true
            default:
                guard missing, let web = ticket.web,
                      let check = match.candidate(web, now: WebCandidates.now, ipv6: ticket.ipv6) else { return nil }
                counters.webCandidate()
                guard ticket.original != nil, let source = flow.networkInterface,
                      nw_interface_get_index(source) == web.tunnel else {
                    counters.webDecision(.unavailable)
                    return nil
                }
                ticket.check = check
            }
            return ticket
        }
        // Check the application's path outside the state lock, before its policy
        // can take over the flow. Other sources can still match a destination.
        if let ipv6 = ticket.ipv6, ticket.owner != nil {
            guard ticket.policy != nil, ipv6.slot(endpoint, bound: flow.isBound,
                own: RegionRelay.isOwn(identifier, token: metadata.sourceAppAuditToken), source: ticket.source) != nil else { return nil }
        }
        return ticket
    }

    /// Runtime pause switch (ADR-EX-INT-08). Not persisted: startProxy always
    /// resumes with the compiled policy, so a probe restart clears the pause.
    var isPaused: Bool { state.withLock { $0.paused } }
    func setPaused(_ paused: Bool) { state.withLock { $0.paused = paused } }

    /// Synchronous decision only. Returns true when this flow matched a DIRECT
    /// rule and the engine takes ownership (async, fail-closed); false keeps
    /// the flow on the system/VPN path. While paused, matched flows are taken
    /// over and closed immediately instead of being relayed or handed back.
    func handle(_ flow: NEAppProxyTCPFlow, counters: ProbeCounters) -> Bool {
        guard !counters.stoppedForFailures else { return false }
        guard let ticket = admission(flow, flow.remoteFlowEndpoint, counters: counters) else { return false }
        if ticket.refuse { ticket.sample?.update { $0.path = .refused }; Self.refuse(flow); return true }
        if ApplicationRouteQueue.address(of: flow.remoteFlowEndpoint).map(ticket.resolvers.contains) == true { return false }
        let fate = ticket.ipv6 != nil ? RelayAdmission.relay : RelayAdmission.decide(flow.remoteFlowEndpoint, ticket.tunnel, RelayTunnel.shared.paths)
        if fate == .leave { return false }
        let region = ticket.region(flow, flow.remoteFlowEndpoint)
        let (policy, paused, interface) = (ticket.policy, ticket.paused, ticket.interface)
        let signingIdentifier = ticket.owner ?? flow.metaData.sourceAppSigningIdentifier
        let descriptor = ExternalFlowDescriptor(
            sourceAppSigningIdentifier: signingIdentifier.isEmpty ? nil : signingIdentifier,
            remoteHostname: flow.remoteHostname,
            remoteEndpointHost: policy == nil ? nil : Self.hostString(flow.remoteFlowEndpoint))
        let evaluation = policy?.evaluateWithDiagnostics(descriptor)
        counters.record(.tcp, source: descriptor.sourceAppSigningIdentifier,
                        hasHostname: descriptor.remoteHostname != nil, evaluation: evaluation,
                        unverified: ticket.unverified, slot: ticket.slot, region: region, ipv6: ticket.ipv6 != nil)
        let match = evaluation?.decision ?? .systemDefault, usable = interface != nil
        switch region == nil ? ExternalFlowRelayGate.decide(match: match, paused: paused, hasInterface: usable)
            : ExternalFlowRelayGate.decide(paused: paused, hasInterface: usable) {
        case .passThrough:
            return false
        case .closedPaused:
            ticket.sample?.update { $0.path = .refused }
            counters.recordRelayRefusedPaused()
            Self.refuse(flow)
            return true
        case .refusedInterface:
            ticket.sample?.update { $0.path = .refused }
            counters.recordRelayRefusedInterface()
            if ticket.application { Self.refuse(flow); return true }
            return false
        case .relay:
            break
        }
        guard let interface else { return false }
        if ticket.application && fate == .refuse { Self.refuse(flow); return true }
        let id = UUID()
        ticket.sample?.update { $0.path = .checking }
        let box = FlowBox(flow: flow)
        Task { [self] in
            do {
                try await registry.withSlot {
                    await self.run(box.flow, interface: interface, id: id, counters: counters,
                                   ticket: ticket, region: region)
                }
            } catch {
                if ticket.check != nil { counters.webDecision(.unavailable) }
                ticket.sample?.update { $0.end = .limit }
                counters.recordRelayRefusedLimit()
                Self.refuse(box.flow)
            }
        }
        return true
    }

    /// UDP counterpart of the TCP decision (ADR-EX-FLOW-03). The flow has no
    /// remote endpoint yet, so `remoteEndpointHost` is nil and IP-CIDR rules
    /// cannot match; only APPLICATION/DOMAIN-class rules take UDP over.
    /// Gate, pause semantics and the shared concurrency registry are the same
    /// as for TCP.
    /// `first` is the endpoint that the application named when it opened the socket. It counts for
    /// regions and next to our own tunnel; nil keeps the decision to the application alone.
    func handle(_ flow: NEAppProxyUDPFlow, first: NWEndpoint? = nil, counters: ProbeCounters) -> Bool {
        guard !counters.stoppedForFailures else { return false }
        guard let ticket = admission(flow, first, counters: counters) else { return false }
        if ticket.refuse { ticket.sample?.update { $0.path = .refused }; Self.close(flow); return true }
        let fate = ticket.tunnel == nil ? .relay : RelayAdmission.decide(first, ticket.tunnel, RelayTunnel.shared.paths)
        if fate == .leave { return false }
        let region = ticket.region(flow, first)
        let (policy, paused, interface) = (ticket.policy, ticket.paused, ticket.interface)
        let signingIdentifier = ticket.owner ?? flow.metaData.sourceAppSigningIdentifier
        let descriptor = ExternalFlowDescriptor(
            sourceAppSigningIdentifier: signingIdentifier.isEmpty ? nil : signingIdentifier,
            remoteHostname: flow.remoteHostname,
            remoteEndpointHost: nil)
        let evaluation = policy?.evaluateWithDiagnostics(descriptor)
        counters.record(.udp, source: descriptor.sourceAppSigningIdentifier,
                        hasHostname: descriptor.remoteHostname != nil, evaluation: evaluation,
                        unverified: ticket.unverified, slot: ticket.slot, region: region, ipv6: ticket.ipv6 != nil)
        let match = evaluation?.decision ?? .systemDefault, usable = interface != nil
        switch region == nil ? ExternalFlowRelayGate.decide(match: match, paused: paused, hasInterface: usable)
            : ExternalFlowRelayGate.decide(paused: paused, hasInterface: usable) {
        case .passThrough:
            return false
        case .closedPaused:
            ticket.sample?.update { $0.path = .refused }
            counters.recordRelayRefusedPaused()
            Self.close(flow)
            return true
        case .refusedInterface:
            ticket.sample?.update { $0.path = .refused }
            counters.recordRelayRefusedInterface()
            if ticket.application { Self.close(flow); return true }
            return false
        case .relay:
            break
        }
        guard let interface else { return false }
        if fate == .refuse { Self.close(flow); return true }
        let id = UUID()
        ticket.sample?.update { $0.path = .relay }
        let box = UDPFlowBox(flow: flow)
        Task { [self] in
            do {
                try await registry.withSlot {
                    await self.runUDP(box.flow, interface: interface, id: id, counters: counters,
                                      ticket: ticket, region: region)
                }
            } catch {
                ticket.sample?.update { $0.end = .limit }
                counters.recordRelayUDPRefusedLimit()
                Self.close(box.flow)
            }
        }
        return true
    }

    private static func hostString(_ endpoint: NWEndpoint?) -> String? {
        guard let endpoint, case .hostPort(let host, _) = endpoint else { return nil }
        return "\(host)"
    }

    private func webSnapshot(_ ticket: Admission) -> WebCandidates? {
        state.withLock { s in
            guard s.generation == ticket.generation, s.valid, !s.paused else { return nil }
            if let ipv6 = ticket.ipv6, s.ipv6?.revision != ipv6.revision { return nil }
            return s.lease?.web
        }
    }

    private func run(_ flow: NEAppProxyTCPFlow, interface: NWInterface, id: UUID,
                     counters: ProbeCounters, ticket: Admission, region: Int?) async {
        counters.recordRelayStarted(id: id)
        let local = TCPFlowPipe(flow: flow, sample: ticket.sample)
        // This flow only acquires a route for this exact endpoint.
        let endpoint = flow.remoteFlowEndpoint
        var outcome = ExternalFlowRelayOutcome.failed
        var needsDecision = ticket.check != nil
        defer {
            if needsDecision {
                counters.webDecision(.unavailable)
                counters.aside(id)
            }
            ticket.routes?.finished(id, address: ApplicationRouteQueue.address(of: endpoint))
            ticket.sample?.update { $0.end = $0.end ?? .init(rawValue: outcome.rawValue) }
            counters.recordRelayEnded(outcome, id: id)
            settle(counters, ticket, interface)
            state.withLock {
                $0.checking.removeValue(forKey: id)
                $0.relays.removeValue(forKey: id)
                $0.flows6.remove(id)
            }
            local.shut()
        }
        do {
            let parameters = NWParameters(tls: nil, tcp: Self.tcpOptions())
            if let check = ticket.check {
                guard let original = ticket.original else { throw ApplicationFlowError.unavailable }
                // No remote socket or direct grant before the local preface.
                guard state.withLock({ s in
                    guard s.generation == ticket.generation, s.valid, !s.paused, s.checking.count < 64 else { return false }
                    s.checking[id] = local
                    return true
                }) else { throw ApplicationFlowError.unavailable }
                let name = try await local.readName(port: check.port)
                guard let snapshot = webSnapshot(ticket) else { throw ApplicationFlowError.expired }
                if let row = check.directRow(name, current: snapshot, now: WebCandidates.now, ipv6: ticket.ipv6) {
                    // Never retry a failed grant through an unbound socket.
                    if case .v4 = check.address { try await ticket.routes?.require(endpoint, flow: id) }
                    guard let latest = webSnapshot(ticket),
                          check.directRow(name, current: latest, now: WebCandidates.now, ipv6: ticket.ipv6) == row else {
                        throw ApplicationFlowError.expired
                    }
                    ticket.sample?.update {
                        $0.rule = row
                        $0.hostname = LiveMonitor.domain(name)
                    }
                    counters.matchedRow(row)
                    counters.webDecision(ticket.ipv6 == nil ? .confirmed : .confirmedIPv6)
                    parameters.requiredInterface = interface
                } else {
                    counters.aside(id)
                    counters.webDecision(.original)
                    parameters.requiredInterface = original
                }
                needsDecision = false
            } else {
                let direct = try await ticket.routes?.gives(endpoint, flow: id, region: region != nil) ?? true
                if direct { parameters.requiredInterface = interface } else { counters.aside(id) }
            }
            ticket.sample?.update {
                $0.path = parameters.requiredInterface == interface ? .direct : (parameters.requiredInterface == nil ? .relay : .tunnel)
            }
            let connection = NWConnection(to: endpoint, using: parameters)
            let relay = ExternalFlowRelay(
                local: local, remote: ConnectionPipe(connection: connection), limits: limits,
                underPressure: { [registry, routes = ticket.routes] in
                    if routes?.underPressure == true { return true }
                    return await registry.underPressure
                },
                onResponse: counters.responseHandler(slot: region ?? ticket.slot, id: id))
            guard state.withLock({ s in
                guard s.generation == ticket.generation, !s.paused, s.valid, !counters.stoppedForFailures else { return false }
                if let ipv6 = ticket.ipv6 {
                    guard s.ipv6?.revision == ipv6.revision else { return false }
                    s.flows6.insert(id)
                }
                s.checking.removeValue(forKey: id)
                s.relays[id] = relay
                return true
            }) else { await relay.cancel(); return }
            try await Self.established(connection)
            if ticket.check == nil {
                do { try await local.open() } catch {
                    // The upstream is ready, so the app has gone away meanwhile.
                    await relay.cancel()
                    outcome = .cancelled
                    return
                }
            } else if webSnapshot(ticket) == nil {
                await relay.cancel()
                outcome = .cancelled
                return
            }
            outcome = await relay.run()
        } catch is ApplicationRouteQueue.Busy {
            counters.recordRelayRefusedLimit()
            outcome = .cancelled
        } catch is ApplicationRouteQueue.Refused {
            outcome = .cancelled
        } catch {
            if let error = error as? ExternalFlowRelayEngineError { local.fail(error.flowError) }
            outcome = .failed
        }
    }

    /// Failures alone cannot tell an unreachable site from a lost network. Ask the
    /// path with the handshake that already guards every start: same address, same
    /// interface, nothing sent. Without an answer the session stops as before.
    private func settle(_ counters: ProbeCounters, _ ticket: Admission, _ interface: NWInterface) {
        guard counters.pathQuestion() else { return }
        // A stop would send these applications out on the open network without a word.
        guard ticket.tunnel != .through, ticket.ipv6 == nil else { counters.path(answers: true); return }
        Task {
            let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
            parameters.requiredInterface = interface
            let connection = NWConnection(to: .hostPort(host: "223.5.5.5", port: 443), using: parameters)
            let answers = (try? await Self.established(connection, within: 3)) != nil
            connection.cancel()
            counters.path(answers: answers)
            if counters.stoppedForFailures { ticket.routes?.wake() }
        }
    }

    /// Quiet connections have no time limit, so the transport has to notice a
    /// peer that is gone: after about two minutes without any answer.
    private static func tcpOptions() -> NWProtocolTCP.Options {
        let options = NWProtocolTCP.Options()
        options.enableKeepalive = true
        options.keepaliveIdle = 60
        options.keepaliveInterval = 15
        options.keepaliveCount = 4
        return options
    }

    private func runUDP(_ flow: NEAppProxyUDPFlow, interface: NWInterface, id: UUID,
                        counters: ProbeCounters, ticket: Admission, region: Int?) async {
        counters.recordRelayUDPStarted(id: id)
        var outcome = ExternalFlowRelayOutcome.failed
        defer {
            ticket.sample?.update { $0.end = $0.end ?? .init(rawValue: outcome.rawValue) }
            counters.recordRelayUDPEnded(outcome, id: id)
            settle(counters, ticket, interface)
            state.withLock { _ = $0.udpRelays.removeValue(forKey: id); $0.flows6.remove(id) }
            Self.close(flow)
        }
        do {
            try await Self.open(flow)
            let regions = region == nil ? nil : ticket.regions
            let source = UDPFlowSource(flow: flow, sample: ticket.sample) { [tunnel = ticket.tunnel, application = ticket.application] in
                !application || ticket.ordered != nil || ticket.ipv6 != nil || regions != nil || RelayAdmission.decide($0, tunnel, RelayTunnel.shared.paths) == .relay
            }
            // A socket that was taken over because of a region decides again for every endpoint.
            var path: (@Sendable (NWEndpoint) -> UDPLinkFactory.Path)?
            if let match = ticket.ordered {
                path = { [state] endpoint in
                    guard state.withLock({ $0.valid && !$0.paused && $0.generation == ticket.generation }) else { return .refused }
                    // Do not reuse a v4 queue or v6 permission across families.
                    switch (match.first, endpoint) {
                    case (.hostPort(.ipv4, _), .hostPort(.ipv4, _)), (.hostPort(.ipv6, _), .hostPort(.ipv6, _)): break
                    default: return .refused
                    }
                    let way = match.way(endpoint, paths: RelayTunnel.shared.paths, ipv6: ticket.ipv6)
                    if way == .system, ticket.tunnel != nil {
                        return Self.path(ticket.tunnel == .through ? .physical : .tunnel, state)
                    }
                    if way == .selected, ticket.ipv6 != nil { return .on(interface) }
                    return Self.path(way, state)
                }
            } else if ticket.ipv6 != nil {
                path = { [state] endpoint in
                    let current = state.withLock { s in
                        s.valid && !s.paused && s.generation == ticket.generation ? s.ipv6 : nil
                    }
                    guard let current else { return .refused }
                    return current.slot(endpoint, bound: false, own: false, source: ticket.source) != nil ? .on(interface) : .system
                }
            } else if let regions { path = { [state] in Self.path(regions.way($0, RelayTunnel.shared.paths), state) } }
            let busy = LockedBox(false), refused = LockedBox(false)
            let relay = ExternalFlowUDPRelay(
                source: source,
                factory: UDPLinkFactory(interface: interface, routes: ticket.routes, busy: busy, refused: refused, path: path),
                limits: ExternalFlowUDPRelayLimits(idleTimeout: limits.idleTimeout),
                onResponse: counters.responseHandler(slot: region ?? ticket.slot, id: id))
            guard state.withLock({ s in
                guard s.generation == ticket.generation, !s.paused, s.valid, !counters.stoppedForFailures else { return false }
                if let ipv6 = ticket.ipv6 {
                    guard s.ipv6?.revision == ipv6.revision else { return false }
                    s.flows6.insert(id)
                }
                s.udpRelays[id] = relay
                return true
            }) else { await relay.cancel(); return }
            outcome = await relay.run()
            if outcome == .failed && busy.withLock({ $0 }) {
                ticket.sample?.update { $0.end = .limit }
                counters.recordRelayUDPRefusedLimit()
                outcome = .cancelled
            } else if outcome == .failed && refused.withLock({ $0 }) { outcome = .cancelled }
        } catch {
            outcome = .failed
        }
    }

    private static func path(_ way: RegionRelay.Way, _ state: LockedBox<State>) -> UDPLinkFactory.Path {
        switch way {
        case .selected: .selected
        case .system: .system
        case .refuse: .refused
        case .tunnel: RelayTunnel.shared.paths?.tunnel.map(UDPLinkFactory.Path.on) ?? .refused
        case .physical: state.withLock { $0.under }.map(UDPLinkFactory.Path.on) ?? .refused
        }
    }

    private static func close(_ flow: NEAppProxyUDPFlow) {
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
    }

    private static func open(_ flow: NEAppProxyUDPFlow) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    /// Ends a TCP flow that was never opened. Without an error the app's
    /// pending connect() could return success for a connection that never was.
    /// macOS 27 turns every NEAppProxyFlowError into ENETDOWN, "no internet" in a
    /// browser. A POSIX code reaches the app unchanged.
    fileprivate static func refuse(_ flow: NEAppProxyTCPFlow, _ code: POSIXErrorCode = .EHOSTUNREACH) {
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue))
        flow.closeReadWithError(error)
        flow.closeWriteWithError(error)
    }

    fileprivate static func established(_ connection: NWConnection, within seconds: Double = 8) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let completed = LockedBox(false)
                let finish: @Sendable (ExternalFlowRelayEngineError?) -> Void = { error in
                    guard completed.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
                    connection.stateUpdateHandler = nil
                    if let error {
                        connection.cancel()
                        continuation.resume(throwing: error)
                    } else { continuation.resume() }
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(nil)
                    case .failed(.posix(.ECONNREFUSED)), .waiting(.posix(.ECONNREFUSED)): finish(.connectionRefused)
                    case .failed, .waiting: finish(.connectionFailed)
                    case .cancelled: finish(.connectionCancelled)
                    default: break
                    }
                }
                connection.start(queue: .global(qos: .userInitiated))
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { finish(.connectionTimedOut) }
            }
        } onCancel: { connection.cancel() }
    }
}

/// NEAppProxyTCPFlow side of the relay. `closeWrite` maps to
/// `closeWriteWithError(nil)` (best-effort half-close); `close` shuts both
/// directions so pending reads complete, or refuses a flow not yet opened.
private final class TCPFlowPipe: ExternalFlowPipe, @unchecked Sendable {
    private let flow: NEAppProxyTCPFlow
    private let opened = LockedBox(false)
    private let closed = LockedBox(false)
    private let replay = LockedBox(Data())
    private let failure = LockedBox(POSIXErrorCode.EHOSTUNREACH)
    private let sample: LiveSample?
    init(flow: NEAppProxyTCPFlow, sample: LiveSample?) { self.flow = flow; self.sample = sample }
    func fail(_ code: POSIXErrorCode) { failure.withLock { $0 = code } }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        opened.withLock { $0 = true }
    }

    func readName(port: UInt16) async throws -> String? {
        let waiting = LockedBox(true)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            if waiting.withLock({ active in defer { active = false }; return active }) { self?.shut() }
        }
        defer { waiting.withLock { $0 = false } }
        try await open()
        let result = try await WebPreface.capture(port: port) { try await self.readChunk(maxBytes: 65_536) }
        guard waiting.withLock({ active in defer { active = false }; return active }),
              !closed.withLock({ $0 }) else { throw ExternalFlowRelayEngineError.connectionTimedOut }
        replay.withLock { $0 = result.bytes }
        return result.name
    }

    func readChunk(maxBytes: Int) async throws -> Data? {
        if let first = replay.withLock({ bytes -> Data? in
            guard !bytes.isEmpty else { return nil }
            let result = bytes.prefix(maxBytes)
            bytes.removeFirst(result.count)
            return result
        }) { return first }
        return try await withCheckedThrowingContinuation { continuation in
            flow.readData { data, error in
                if let error { continuation.resume(throwing: error); return }
                guard let data, !data.isEmpty else { continuation.resume(returning: nil); return }
                continuation.resume(returning: data)
            }
        }
    }
    func writeChunk(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.write(data) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        sample?.received(data.count)
    }
    func closeWrite() async { flow.closeWriteWithError(nil) }
    func close() async { shut() }
    func shut() {
        guard closed.withLock({ old in defer { old = true }; return !old }) else { return }
        guard opened.withLock({ $0 }) else { return ExternalFlowRelayEngine.refuse(flow, failure.withLock { $0 }) }
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
    }
}

/// NWConnection side of the relay, bound by the engine to the physical
/// interface. `closeWrite` sends a final completion (TCP FIN); `close` cancels
/// the connection, which also completes any pending receive.
private final class ConnectionPipe: ExternalFlowPipe, @unchecked Sendable {
    private let connection: NWConnection
    init(connection: NWConnection) { self.connection = connection }

    func readChunk(maxBytes: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxBytes) { content, _, _, error in
                if let error { continuation.resume(throwing: error); return }
                guard let content, !content.isEmpty else { continuation.resume(returning: nil); return }
                continuation.resume(returning: content)
            }
        }
    }
    func writeChunk(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
    func closeWrite() async {
        connection.send(content: nil, contentContext: .defaultMessage, isComplete: true,
                        completion: .contentProcessed { _ in })
    }
    func close() async { connection.cancel() }
}

/// NEAppProxyUDPFlow side of a UDP relay. Nothing is logged or persisted, and
/// nothing is remembered per endpoint: the relay alone decides which endpoints
/// are in use.
private final class UDPFlowSource: ExternalFlowUDPDatagramSource, @unchecked Sendable {
    private let flow: NEAppProxyUDPFlow
    private let closed = LockedBox(false)

    private let takes: @Sendable (NWEndpoint) -> Bool
    private let sample: LiveSample?
    init(flow: NEAppProxyUDPFlow, sample: LiveSample?, takes: @escaping @Sendable (NWEndpoint) -> Bool) { self.flow = flow; self.sample = sample; self.takes = takes }

    func readDatagrams() async throws -> [ExternalFlowUDPDatagram]? {
        let (datagrams, error) = await flow.readDatagrams()
        if let error {
            if closed.withLock({ $0 }) { return nil }
            throw error
        }
        // No error and no datagram is how NE reports that the app closed its
        // socket. It completes every later read at once, so reading on would
        // spin and keep the flow, its slot and its addresses forever.
        guard let datagrams, !datagrams.isEmpty else { return nil }
        var result: [ExternalFlowUDPDatagram] = []
        result.reserveCapacity(datagrams.count)
        for (data, endpoint) in datagrams {
            guard takes(endpoint) else {
                throw ExternalFlowRelayEngineError.connectionFailed
            }
            guard let key = ExternalFlowUDPEndpoint(endpoint) else { continue }
            result.append(ExternalFlowUDPDatagram(endpoint: key, data: data))
        }
        return result
    }

    func writeDatagrams(_ datagrams: [ExternalFlowUDPDatagram]) async throws {
        guard !datagrams.isEmpty else { return }
        try await flow.writeDatagrams(datagrams.map { ($0.data, $0.endpoint.network) })
        sample?.received(datagrams.reduce(0) { $0 + $1.data.count })
    }

    func responseWriter(for endpoint: ExternalFlowUDPEndpoint) -> @Sendable (Data) async throws -> Void {
        let peer = endpoint.network
        return { [self] data in
            try await flow.writeDatagrams([(data, peer)])
            sample?.received(data.count)
        }
    }

    func close() async {
        closed.withLock { $0 = true }
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
    }
}

/// Use binary keys for plain IPs. Names, scoped addresses and IPv4-embedded
/// literals keep the original Network framework text round trip.
extension ExternalFlowUDPEndpoint {
    init?(_ endpoint: NWEndpoint) {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        switch host {
        case .ipv4(let ip) where ip.interface == nil:
            let raw = ip.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            self.init(address: .v4(raw), port: port.rawValue)
        case .ipv6(let ip) where ip.interface == nil && !ip.isIPv4Mapped:
            let raw = ip.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt128.self).bigEndian }
            self.init(address: Address.ipv6(raw) ?? .text(host.debugDescription), port: port.rawValue)
        case .name(let name, nil): self.init(host: name, port: port.rawValue)
        default: self.init(address: .text(host.debugDescription), port: port.rawValue)
        }
    }
    var network: NWEndpoint {
        let port = NWEndpoint.Port(integerLiteral: port)
        switch address {
        case .v4(let raw):
            let bytes = withUnsafeBytes(of: raw.bigEndian) { Data($0) }
            if let ip = Network.IPv4Address(bytes) { return .hostPort(host: .ipv4(ip), port: port) }
        case .v6(let high, let low):
            let raw = UInt128(high) << 64 | UInt128(low)
            let bytes = withUnsafeBytes(of: raw.bigEndian) { Data($0) }
            if let ip = Network.IPv6Address(bytes) { return .hostPort(host: .ipv6(ip), port: port) }
        case .text: break
        }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}

/// Builds one UDP NWConnection per remote endpoint, bound to the physical
/// interface, and waits for it to reach ready before the relay uses it. The
/// relay cancels the calling task on close, which also cancels the connection.
/// Each link holds its address under an identity of its own, so an endpoint that
/// is retired gives the address back while the flow goes on.
private struct UDPLinkFactory: ExternalFlowUDPLinkFactory {
    let interface: NWInterface
    let routes: ApplicationRouteQueue?
    /// Set when an endpoint got no address, so that a flow without any endpoint
    /// left counts as refused for lack of room and not as a path failure.
    let busy: LockedBox<Bool>
    /// Set when an endpoint can have no direct route.
    let refused: LockedBox<Bool>
    enum Path { case selected, on(NWInterface), system, refused }
    /// For a socket that was taken over because of a region. Nil: all of it goes the selected way.
    let path: (@Sendable (NWEndpoint) -> Path)?

    func makeLink(endpoint: ExternalFlowUDPEndpoint) async throws -> any ExternalFlowUDPLink {
        let remote = endpoint.network
        let id = UUID()
        let address = routes == nil ? nil : ApplicationRouteQueue.address(of: remote)
        do {
            let parameters = NWParameters.udp
            switch path?(remote) ?? .selected {
            case .selected:
                if try await routes?.gives(remote, flow: id, region: path != nil) ?? true { parameters.requiredInterface = interface }
            case .on(let other): parameters.requiredInterface = other
            case .system: break
            case .refused: throw ExternalFlowRelayEngineError.connectionFailed
            }
            try Task.checkCancellation()
            let connection = NWConnection(to: remote, using: parameters)
            try await ExternalFlowRelayEngine.established(connection)
            return UDPLink(connection: connection) { [routes] in routes?.finished(id, address: address) }
        } catch {
            routes?.finished(id, address: address)
            if error is ApplicationRouteQueue.Busy { busy.withLock { $0 = true } }
            if error is ApplicationRouteQueue.Refused { refused.withLock { $0 = true } }
            throw error
        }
    }
}

/// Per-endpoint upstream UDP connection. `receive` returns whole datagrams and
/// nil once the connection is cancelled; `close` cancels the connection, which
/// also completes any pending receive, and gives the address back.
private final class UDPLink: ExternalFlowUDPLink, @unchecked Sendable {
    private let connection: NWConnection
    private let release: @Sendable () -> Void
    init(connection: NWConnection, release: @escaping @Sendable () -> Void) {
        self.connection = connection
        self.release = release
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
    func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receiveMessage { content, _, _, error in
                if let error { continuation.resume(throwing: error); return }
                guard let content, !content.isEmpty else { continuation.resume(returning: nil); return }
                continuation.resume(returning: content)
            }
        }
    }
    func close() async {
        connection.cancel()
        release()
    }
}
#endif
