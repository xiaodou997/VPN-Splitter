// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Network
import NetworkExtension
import ExternalFlowCore
import ExternalFlowWire

/// Avoid tearing down a healthy session when a few unreachable destinations
/// retry together. Data that keeps arriving on an open connection is as good a
/// sign as a new response. No success is inferred from a relayed flow's TCP ready.
/// Only when nothing answers and failures repeat is the path itself asked once,
/// because one unreachable site looks the same as a lost network (ADR-EX-FLOW-15).
struct ApplicationRelayHealth {
    private var lastResponse: ContinuousClock.Instant?
    private var failures = 0
    private var asked = false
    private(set) var stopped = false
    /// True until `take` hands the question out.
    private var question = false

    mutating func response(at now: ContinuousClock.Instant) {
        guard !stopped else { return }
        lastResponse = now
        failures = 0
    }

    /// True once per series of failures. The caller answers with `path`.
    mutating func take() -> Bool {
        defer { question = false }
        return question
    }

    mutating func path(answers: Bool, at now: ContinuousClock.Instant) {
        asked = false
        // Any response since the question has already settled it.
        guard !stopped, failures == ApplicationFlowReply.failureLimit else { return }
        if answers { response(at: now) } else { stopped = true }
    }

    mutating func finish(_ outcome: ExternalFlowRelayOutcome, delivered: Bool, at now: ContinuousClock.Instant) {
        guard !stopped else { return }
        switch outcome {
        case .completed: failures = 0
        case .cancelled: break
        case .failed:
            guard !delivered else { failures = 0; return }
            failures = min(ApplicationFlowReply.failureLimit, failures + 1)
            guard failures == ApplicationFlowReply.failureLimit else { return }
            if let lastResponse, now - lastResponse < .seconds(30) { return }
            guard !asked else { return }
            asked = true
            question = true
        }
    }
}

final class ProbeCounters: @unchecked Sendable {
    private var ipv6Unavailable = false
    func missedIPv6() { lock.withLock { ipv6Unavailable = true } }
    private let lock = NSLock()
    private var report = ExternalFlowProbeReport()
    private var unverifiedSources = 0
    private var sourceHits: [Int] = []
    private var orderedHits: [Int]?
    private var orderedTotal = 0
    private var web = WebCounts()
    func webCandidate() { lock.withLock { web.candidates = min(10_000_000, web.candidates + 1) } }
    enum WebResult { case confirmed, confirmedIPv6, original, unavailable }
    func webDecision(_ result: WebResult) {
        lock.withLock {
            guard web.confirmed + web.original + web.unavailable < web.candidates else { return }
            switch result {
            case .confirmed: web.confirmed += 1
            case .confirmedIPv6:
                web.confirmed += 1
                web.confirmedIPv6 = (web.confirmedIPv6 ?? 0) + 1
            case .original: web.original += 1
            case .unavailable: web.unavailable += 1
            }
        }
    }

    func matchedRow(_ index: Int) {
        lock.withLock {
            guard orderedTotal < 10_000_000, orderedHits?.indices.contains(index) == true else { return }
            orderedHits?[index] += 1
            orderedTotal += 1
        }
    }
    private var ipv6ApplicationHits: [Int]?
    private var respondingFlows: [Int] = []

    // Only application sessions have source slots. All state belongs to the
    // same Runtime as the counters, including callbacks arriving after stop.
    private var responsesByActiveFlow: [UUID: Bool] = [:]
    private var health = ApplicationRelayHealth()
    var stoppedForFailures: Bool { lock.withLock { health.stopped } }
    func pathQuestion() -> Bool { lock.withLock { health.take() } }
    func path(answers: Bool, at now: ContinuousClock.Instant = .now) { lock.withLock { health.path(answers: answers, at: now) } }

    private func finished(_ outcome: ExternalFlowRelayOutcome, id: UUID?, at now: ContinuousClock.Instant) {
        guard let id, let delivered = responsesByActiveFlow.removeValue(forKey: id) else { return }
        health.finish(outcome, delivered: delivered, at: now)
    }

    /// Called again while a flow keeps receiving. Each call refreshes the path
    /// health; only the first one of a flow counts as a responding flow.
    func responseHandler(slot: Int?, id: UUID) -> (@Sendable (ContinuousClock.Instant) -> Void)? {
        guard let slot else { return nil }
        return { [weak self] now in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard let answered = self.responsesByActiveFlow[id] else { return }
            self.health.response(at: now)
            guard !answered, self.respondingFlows.indices.contains(slot),
                  self.respondingFlows[slot] < self.sourceHits[slot] else { return }
            self.responsesByActiveFlow[id] = true
            self.respondingFlows[slot] += 1
        }
    }

    func reply(_ request: ApplicationFlowRequest, requested: ApplicationRouteQueue.Update = .init()) -> ApplicationFlowReply {
        lock.lock(); defer { lock.unlock() }
        return .init(request: request, report: report, sourceHits: sourceHits,
                     respondingFlows: respondingFlows, unverifiedSources: unverifiedSources,
                     stoppedForFailures: health.stopped, requested: requested.requested, released: requested.released,
                     ipv6Unavailable: ipv6Unavailable, ipv6ApplicationHits: ipv6ApplicationHits, orderedHits: orderedHits,
                     webCounts: request.webRevision == nil ? nil : web, supportsWebReferences: true)
    }
    /// `region`: the slot of the country or region that takes this flow. A part of an application
    /// that is only observed has one of its own beside it.
    func record(_ transport: FlowTransport, source: String?, hasHostname: Bool,
                evaluation: ExternalFlowEvaluation? = nil, unverified: Bool = false, slot: Int? = nil, region: Int? = nil,
                ipv6: Bool = false) {
        let category = FlowSourceCategory.classify(source)
        lock.lock(); defer { lock.unlock() }
        guard report.total < 10_000_000 else { return }
        if unverified { unverifiedSources += 1 }
        if ipv6, evaluation?.matchedApplication == true, let slot, ipv6ApplicationHits?.indices.contains(slot) == true {
            ipv6ApplicationHits?[slot] += 1
        }
        for slot in [slot, region].compactMap({ $0 }) where sourceHits.indices.contains(slot) { sourceHits[slot] += 1 }
        report.record(transport: transport, category: category, hasSource: source?.isEmpty == false,
                      hasHostname: hasHostname, applicationMatched: evaluation?.matchedApplication == true,
                      skippedDomain: evaluation?.skippedDomain == true)
    }
    /// This flow goes the way it would go without us, so it says nothing about ours.
    func aside(_ id: UUID) { lock.withLock { _ = responsesByActiveFlow.removeValue(forKey: id) } }
    /// `slots`: the parts of the applications, then the regions.
    func recordRulesLoaded(_ count: Int, slots: Int = 0, dualSources: Int? = nil, orderedRows: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        web = WebCounts()
        if dualSources != nil { web.confirmedIPv6 = 0 }
        orderedHits = orderedRows.map { Array(repeating: 0, count: $0) }
        orderedTotal = 0
        sourceHits = Array(repeating: 0, count: slots)
        ipv6ApplicationHits = dualSources.map { Array(repeating: 0, count: $0) }
        respondingFlows = sourceHits
        report.rulesLoaded = count
        report.rulesRejected = 0
    }
    func recordRulesRejected() {
        lock.lock(); defer { lock.unlock() }
        report.rulesLoaded = 0
        orderedHits = nil
        ipv6ApplicationHits = nil
        report.rulesRejected += 1
    }
    func recordRelayRefusedInterface() { lock.lock(); report.relayRefusedInterface += 1; lock.unlock() }
    func recordRelayRefusedLimit() { lock.lock(); report.relayRefusedLimit += 1; lock.unlock() }
    func recordRelayRefusedPaused() { lock.lock(); report.relayRefusedPaused += 1; lock.unlock() }
    func recordRelayUDPRefusedLimit() { lock.lock(); report.relayUDPRefusedLimit += 1; lock.unlock() }
    func recordRelayStarted(id: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let id, !sourceHits.isEmpty { responsesByActiveFlow[id] = false }
        report.relayStarted += 1
        report.relayActive += 1
    }
    func recordRelayEnded(_ outcome: ExternalFlowRelayOutcome, id: UUID? = nil, at now: ContinuousClock.Instant = .now) {
        lock.lock(); defer { lock.unlock() }
        finished(outcome, id: id, at: now)
        report.relayActive = max(0, report.relayActive - 1)
        switch outcome {
        case .completed: report.relayCompleted += 1
        case .failed: report.relayFailed += 1
        case .cancelled: report.relayCancelled += 1
        }
    }
    func recordRelayUDPStarted(id: UUID? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let id, !sourceHits.isEmpty { responsesByActiveFlow[id] = false }
        report.relayUDPStarted += 1
        report.relayUDPActive += 1
    }
    func recordRelayUDPEnded(_ outcome: ExternalFlowRelayOutcome, id: UUID? = nil, at now: ContinuousClock.Instant = .now) {
        lock.lock(); defer { lock.unlock() }
        // An app may give up on a silent path by closing its socket. Without a
        // response that end must not clear the failures of other flows.
        let unanswered = id.map { responsesByActiveFlow[$0] == false } ?? false
        finished(outcome == .completed && unanswered ? .cancelled : outcome, id: id, at: now)
        report.relayUDPActive = max(0, report.relayUDPActive - 1)
        switch outcome {
        case .completed: report.relayUDPCompleted += 1
        case .failed: report.relayUDPFailed += 1
        case .cancelled: report.relayUDPCancelled += 1
        }
    }
    func snapshot() -> ExternalFlowProbeReport { lock.lock(); defer { lock.unlock() }; return report }
}

/// The system's completion handler, called exactly once and possibly from another
/// queue when the message was held.
private struct ReplyBox: @unchecked Sendable {
    let send: ((Data?) -> Void)?
}

/// Transparent proxy provider. Without a valid DIRECT rules entry in
/// providerConfiguration it stays a pure pass-through probe (FLOW-01): it
/// counts metadata and returns false for every flow. With valid rules, TCP
/// flows matching a DIRECT rule are relayed by ExternalFlowRelayEngine over a
/// provider-owned connection bound to the physical interface (FLOW-02), and
/// UDP flows matching an APPLICATION/DOMAIN-class rule are relayed as an
/// endpoint-keyed bounded NAT (FLOW-03); unmatched flows still return false.
/// While paused via provider message (ADR-EX-INT-08), matched flows are closed
/// instead of relayed.
public final class ExternalTransparentProbeProvider: NETransparentProxyProvider, NEAppProxyUDPFlowHandling, @unchecked Sendable {
    private let applicationHost = Bundle.main.object(forInfoDictionaryKey: "VPNApplicationSplit") as? String
    // Late writes from a stopping relay must stay with its own counters.
    private struct Runtime {
        let counters = ProbeCounters()
        let engine = ExternalFlowRelayEngine()
    }
    private let lock = NSLock()
    private var runtime = Runtime()
    private var current: Runtime { lock.withLock { runtime } }
    /// This session belongs to our own tunnel, which runs in this process (ADR-MG-APP-01).
    private var besideTunnel = false
    private var beside: Bool { lock.withLock { besideTunnel } }

    public override func startProxy(options: [String : Any]? = nil,
                                    completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        let next = Runtime()
        let previous = lock.withLock { let previous = runtime; runtime = next; return previous }
        previous.engine.stop()
        let (engine, counters) = (next.engine, next.counters)
        lock.withLock { besideTunnel = false }
        var dualStack = false
        if let marker = applicationHost {
            guard marker == "Product1",
                  let config = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration,
                  config.count == 1, let entry = config.first, let id = entry.value as? String,
                  ([ApplicationFlowRequest.preference, ApplicationFlowRequest.tunnelPreference, ApplicationFlowRequest.ipv6Preference]
                    + ApplicationFlowRequest.orderedPreferences).contains(entry.key),
                  let session = UUID(uuidString: id) else {
                completionHandler(ApplicationFlowError.invalid)
                return
            }
            let beside = entry.key == ApplicationFlowRequest.tunnelPreference || entry.key == ApplicationFlowRequest.orderedTunnelPreference
            dualStack = entry.key == ApplicationFlowRequest.ipv6Preference || entry.key == ApplicationFlowRequest.orderedDualPreference
            guard !beside || RelayTunnel.shared.paths != nil else { completionHandler(ApplicationFlowError.unavailable); return }
            lock.withLock { besideTunnel = beside }
            engine.start(policy: nil, session: session, beside: beside, dualStack: dualStack,
                         ordered: ApplicationFlowRequest.orderedPreferences.contains(entry.key)) { [weak self, weak engine] in
                guard let self, let engine, self.current.engine === engine else { return }
                self.cancelProxyWithError(ApplicationFlowError.expired)
            }
        } else {
            engine.start(policy: Self.loadPolicy(from: protocolConfiguration, counters: counters))
        }
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        // An address wildcard with an any-port wildcard is not a valid
        // transparent proxy endpoint. Use explicit nonzero IPv4 prefixes so
        // loopback UDP stays outside. IPv6 needs an explicitly negotiated plan.
        var networks: [(NWEndpoint?, Int)]
        if applicationHost != nil {
            networks = ApplicationFlowPlan.ipv4Networks.map { first, prefix in
                (.hostPort(host: .init("\(first).0.0.0"), port: .any), prefix)
            }
            if beside || dualStack { networks += ApplicationFlowPlan.ipv6Networks.map { (.hostPort(host: .init($0.first), port: .any), $0.prefix) } }
        } else {
            networks = [(nil, 0)]
        }
        settings.includedNetworkRules = networks.flatMap { endpoint, prefix in
            [NENetworkRule(remoteNetworkEndpoint: endpoint, remotePrefix: prefix,
                           localNetworkEndpoint: nil, localPrefix: 0,
                           protocol: .TCP, direction: .outbound),
             NENetworkRule(remoteNetworkEndpoint: endpoint, remotePrefix: prefix,
                           localNetworkEndpoint: nil, localPrefix: 0,
                           protocol: .UDP, direction: .outbound)]
        }
        // DNS never enters the proxy (ADR-EX-FLOW-03 decision 6). A DNS flow's
        // remoteHostname is the queried name, so DOMAIN rules would match it,
        // and NEAppProxyUDPFlow exposes no remote endpoint before take-over, so
        // port 53 cannot be excluded in handleNewFlow. Excluding it here keeps
        // VPN fake-ip resolvers (e.g. 198.18.0.0/16) reachable only via the VPN
        // from being dialed on the physical interface, which has no route.
        let dnsEndpoint = NWEndpoint.hostPort(host: "0.0.0.0", port: 53)
        settings.excludedNetworkRules = [
            NENetworkRule(remoteNetworkEndpoint: dnsEndpoint, remotePrefix: 0,
                          localNetworkEndpoint: nil, localPrefix: 0,
                          protocol: .UDP, direction: .outbound),
            NENetworkRule(remoteNetworkEndpoint: dnsEndpoint, remotePrefix: 0,
                          localNetworkEndpoint: nil, localPrefix: 0,
                          protocol: .TCP, direction: .outbound)
        ]
        if dualStack {
            let dns6 = NWEndpoint.hostPort(host: "::", port: 53)
            settings.excludedNetworkRules = (settings.excludedNetworkRules ?? []) + [
                NENetworkRule(remoteNetworkEndpoint: dns6, remotePrefix: 0, localNetworkEndpoint: nil, localPrefix: 0, protocol: .UDP, direction: .outbound),
                NENetworkRule(remoteNetworkEndpoint: dns6, remotePrefix: 0, localNetworkEndpoint: nil, localPrefix: 0, protocol: .TCP, direction: .outbound)
            ]
        }
        setTunnelNetworkSettings(settings) { [engine] error in
            if error != nil { engine.stop() }
            completionHandler(error)
        }
    }

    public override func stopProxy(with reason: NEProviderStopReason,
                                   completionHandler: @escaping () -> Void) {
        current.engine.stop()
        completionHandler()
    }

    public override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        let context = current
        let (engine, counters) = (context.engine, context.counters)
        if let tcp = flow as? NEAppProxyTCPFlow { return engine.handle(tcp, counters: counters) }
        if let udp = flow as? NEAppProxyUDPFlow { return engine.handle(udp, counters: counters) }
        counters.record(.other, source: flow.metaData.sourceAppSigningIdentifier, hasHostname: flow.remoteHostname != nil)
        return false
    }

    /// The first endpoint decides about countries and regions, and next to our own tunnel also
    /// about local and IPv6 addresses.
    public func handleNewUDPFlow(_ flow: NEAppProxyUDPFlow, initialRemoteFlowEndpoint remoteEndpoint: NWEndpoint) -> Bool {
        let context = current
        return context.engine.handle(flow, first: remoteEndpoint, counters: context.counters)
    }

    /// The application target accepts only generation-bound submissions and renewals.
    /// Legacy probe surface (ADR-EX-INT-08): a read-only counters report
    /// plus two parameterless relay pause/resume verbs. Pause is runtime-only
    /// and never persists; unknown messages get no response.
    public override func handleAppMessage(_ messageData: Data,
                                          completionHandler: ((Data?) -> Void)? = nil) {
        let context = current
        let (engine, counters) = (context.engine, context.counters)
        if applicationHost != nil {
            if messageData.starts(with: LiveQuery.prefix) {
                completionHandler?((try? LiveQuery.read(messageData)).flatMap { engine.live($0) })
                return
            }
            do {
                let request = try ApplicationFlowRequest.read(messageData)
                let update = try engine.accept(request, counters: counters)
                let reply = ReplyBox(send: completionHandler)
                engine.answer(request, update, counters: counters) { update in
                    reply.send?(update.flatMap { try? JSONEncoder().encode(counters.reply(request, requested: $0)) })
                }
            } catch {
                // Never continue to authorize stale IPv6 destinations on a rejected renewal.
                if engine.stopLostDualStack(), current.engine === engine { cancelProxyWithError(ApplicationFlowError.unavailable) }
                completionHandler?(nil)
            }
            return
        }
        switch messageData {
        case Data("probe-report-v1".utf8):
            completionHandler?(try? JSONEncoder().encode(currentReport(context).legacyReport()))
        case Data("probe-report-v2".utf8):
            completionHandler?(try? JSONEncoder().encode(currentReport(context)))
        case Data("relay-pause-v1".utf8):
            engine.setPaused(true)
            completionHandler?(try? JSONEncoder().encode(currentReport(context).legacyReport()))
        case Data("relay-resume-v1".utf8):
            engine.setPaused(false)
            completionHandler?(try? JSONEncoder().encode(currentReport(context).legacyReport()))
        default:
            completionHandler?(nil)
        }
    }

    private func currentReport(_ context: Runtime) -> ExternalFlowProbeReport {
        var report = context.counters.snapshot()
        report.relayPaused = context.engine.isPaused
        return report
    }

    private static func loadPolicy(from configuration: NEVPNProtocol?,
                                   counters: ProbeCounters) -> ExternalFlowPolicy? {
        guard let data = (configuration as? NETunnelProviderProtocol)?
            .providerConfiguration?["VPNSplitterFlowRules"] as? Data, !data.isEmpty else { return nil }
        do {
            let wire = try JSONDecoder().decode(ExternalFlowRulesWire.self, from: data)
            let policy = try ExternalFlowPolicy(rulesWire: wire)
            counters.recordRulesLoaded(wire.rules.count)
            return policy
        } catch {
            counters.recordRulesRejected()
            return nil
        }
    }
}
#else
public enum ExternalTransparentProbeProviderUnavailable {}
#endif
