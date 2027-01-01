// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Darwin
import OSLog
import SystemConfiguration
import ExternalControl
import ExternalCore
import ExternalExecution
import CExternalRoute
import PolicyCore

private func consoleUser(_ uid: uid_t) -> Bool {
    var current: uid_t = 0
    var group: gid_t = 0
    return uid != 0 && SCDynamicStoreCopyConsoleUser(nil, &current, &group) != nil && current == uid
}

/// Sends the system's questions for some domains to a port on this Mac. A temporary value: the
/// system drops it by itself as soon as this process or this object is gone (ADR-RULE-WILD-01).
/// Nothing here reads a question or an answer.
private final class NameClaim {
    private var key: CFString { ExternalSystemSnapshotReader.ownNamesKey as CFString }
    private var store: SCDynamicStore?

    func hold(_ names: [String], port: UInt16) throws {
        release()
        let value: [String: Any] = [
            kSCPropNetDNSServerAddresses as String: ["127.0.0.1"], kSCPropNetDNSServerPort as String: Int(port),
            kSCPropNetDNSSupplementalMatchDomains as String: names, "SupplementalMatchDomainsNoSearch": 1,
            // Before another entry for exactly the same domain.
            kSCPropNetDNSSupplementalMatchOrders as String: names.map { _ in 1 }
        ]
        guard let store = SCDynamicStoreCreate(nil, "VPN-Splitter names" as CFString, nil, nil),
              SCDynamicStoreAddTemporaryValue(store, key, value as CFDictionary) else { throw RouteServiceError.changed }
        self.store = store
    }
    func release() {
        if let store { SCDynamicStoreRemoveValue(store, key) }
        store = nil
    }
    /// Another program with administrator rights may have taken it away.
    var held: Bool { store.map { SCDynamicStoreCopyValue($0, key) != nil } ?? true }
}

/// One connection and one lease. Keep every routing socket call on this actor.
private actor RouteOwner {
    private var lease: ExternalLeaseTransaction?
    private var session: UUID?
    private var index: UInt32 = 0
    private var expected: UInt64 = 0
    private var deadline: ContinuousClock.Instant = .now + .seconds(10)
    private var stopped = false
    private let names = NameClaim()
    private let log = Logger(subsystem: "io.github.xiaodou997.VPNSplitter", category: "service")
    private let changes = ExternalNetworkChanges()
    private var reviews = ExternalReviewSchedule(interval: .milliseconds(400))

    func handle(_ message: RouteRequest, peer: RoutePeer) -> RouteResponse {
        do {
            try message.validate()
            guard !stopped, !peer.cancellation.isCancelled, consoleUser(peer.uid), ContinuousClock.now < deadline,
                  message.sequence == expected else { throw RouteServiceError.rejected }
            if expected == 0 {
                guard message.action == .hello else { throw RouteServiceError.rejected }
                session = message.session
                index = message.index
            } else {
                guard session == message.session, message.index == index else { throw RouteServiceError.rejected }
                switch message.action {
                case .hello: throw RouteServiceError.rejected
                case .audit, .quiesce:
                    guard expected == 1, lease == nil, index == 0 else { throw RouteServiceError.rejected }
                    let journal = try ExternalLeaseFileJournal.scopeTrialHost()
                    let routes = try journal.auditCandidates()
                    if !routes.isEmpty {
                        guard message.action == .audit, routes.allSatisfy({ (24...32).contains($0.destination.prefixLength) }) else {
                            throw RouteServiceError.cleanup
                        }
                        try clear(routes, journal)
                    }
                    stopped = true
                case .open:
                    guard expected == 1, lease == nil else { throw RouteServiceError.rejected }
                    let journal = try ExternalLeaseFileJournal.scopeTrialHost()
                    guard try journal.auditCandidates().isEmpty else { throw RouteServiceError.cleanup }
                    changes.start()
                    let observation = try ExternalSystemSnapshotReader().capture()
                    let plan = try ExternalLeasePlan.session(observation: observation,
                        uptime: ProcessInfo.processInfo.systemUptime, clock: er_continuous_seconds())
                    let topology = plan.preview.topology
                    guard observation.interfaces.first(where: { $0.name == topology.physical.interface })?.linkIndex == index else {
                        throw RouteServiceError.changed
                    }
                    let driver = try NativeExternalRouteDriver(applicationTunnel: topology.tunnelInterface)
                    let transaction = ExternalLeaseTransaction(plan: plan, driver: driver, journal: journal,
                        now: { er_continuous_seconds() }, cancelled: { peer.cancellation.isCancelled || !consoleUser(peer.uid) })
                    lease = transaction
                    transaction.start(consent: true)
                    guard transaction.state == .active else { throw transaction.failure ?? .invalidState }
                case .update:
                    guard let lease, lease.state == .active else { throw RouteServiceError.changed }
                    let sites = try message.sites.map { list in
                        try Set(list.map { try IPv4CIDR(address: IPv4Address(rawValue: $0.address), prefixLength: Int($0.prefix)) })
                    } ?? lease.sites
                    guard lease.hosts.isSuperset(of: message.release) else { throw RouteServiceError.rejected }
                    let refused = try hold(lease, hosts: lease.hosts.subtracting(message.release).union(message.add), sites: sites)
                    if !refused.isEmpty {
                        expected += 1
                        deadline = .now + .seconds(10)
                        return .init(message.id, refused: message.add.filter(refused.contains))
                    }
                case .names:
                    guard let lease, lease.state == .active else { throw RouteServiceError.changed }
                    if let list = message.names, let port = message.port { try names.hold(list, port: port) } else { names.release() }
                case .leave:
                    guard let lease, lease.state == .active else { throw RouteServiceError.changed }
                    try hold(lease, hosts: [], sites: lease.sites)
                case .stop:
                    guard lease != nil else { throw RouteServiceError.rejected }
                    guard stop() else { throw RouteServiceError.cleanup }
                }
            }
            expected += 1
            deadline = .now + .seconds(10)
            return .init(message.id)
        } catch ExternalLeaseFailure.siteRejected where lease?.state == .active {
            // Refused before the first change: the session and its other rows stay.
            expected += 1
            deadline = .now + .seconds(10)
            return .init(message.id, error: .sites)
        } catch {
            report(message.action.rawValue, error)
            let reason: RouteServiceError
            if !stop() { reason = .cleanup }
            else if let code = error as? RouteServiceError { reason = code }
            else if let failure = error as? ExternalLeaseFailure {
                switch failure {
                case .limit: reason = .capacity
                case .journalFailed, .recoveryRequired: reason = .cleanup
                default: reason = .changed
                }
            } else { reason = .changed }
            return .init(message.id, error: reason)
        }
    }

    @discardableResult
    private func hold(_ lease: ExternalLeaseTransaction, hosts: Set<UInt32>, sites: Set<IPv4CIDR>) throws -> Set<UInt32> {
        guard hosts != lease.hosts || sites != lease.sites else { return [] }
        // Interface-scoped hosts are only for a system that refuses bound connections.
        if lease.hosts.isEmpty, !hosts.isEmpty, !ExternalIPv4PathProbe.needsScopedHosts(index, sites: sites) {
            throw RouteServiceError.changed
        }
        let refused = try lease.hold(hosts: hosts, sites: sites)
        try lease.confirmPaths()
        return refused
    }

    func tick(_ peer: RoutePeer) -> Bool {
        guard !stopped, !peer.cancellation.isCancelled, consoleUser(peer.uid), ContinuousClock.now < deadline else {
            stop()
            return false
        }
        let now = ContinuousClock.now, count = changes.count
        if reviews.due(at: now, count: count) {
            lease?.poll()
            reviews.reviewed(at: now, count: count)
            if !names.held {
                report("names", nil)
                stop()
                return false
            }
        } else { lease?.watch() }
        // Not bound: `stop` needs the lease to go away.
        if let state = lease?.state, state != .active {
            report("review", lease?.failure)
            stop()
            return false
        }
        return true
    }

    /// The app only learns that something changed. The log also says which check
    /// failed, in fixed words, counts and row shapes. No address or interface name.
    private func report(_ step: String, _ error: (any Error)?) {
        let word = (error as? any RawRepresentable)?.rawValue as? String ?? "other"
        let detail = [lease?.observationErrorCode, lease?.snapshotChangeSummary, lease?.snapshotRouteChangeShapes]
            .compactMap { $0 }.joined(separator: " ")
        log.notice("session_ended step=\(step, privacy: .public) reason=\(word, privacy: .public) \(detail, privacy: .public)")
    }

    @discardableResult func stop() -> Bool {
        stopped = true
        changes.stop()
        names.release() // First: until the routes are gone, answers still fit them.
        guard lease != nil else { return true }
        // From here on the marker is free: nothing else holds the lease or its journal.
        guard let lost = end() else { return true }
        guard lost else { return false }
        do {
            let journal = try ExternalLeaseFileJournal.scopeTrialHost()
            let routes = try journal.auditCandidates()
            if !routes.isEmpty { try clear(routes, journal) }
            return true
        } catch {
            report("clear", error)
            return false
        }
    }

    /// Nil when everything is undone, otherwise whether the notices were lost.
    private func end() -> Bool? {
        guard let lease else { return nil }
        self.lease = nil
        lease.stop()
        guard lease.state != .closed || lease.ownedCount > 0 else { return nil }
        let lost = lease.noticesLost
        log.notice("""
            session_left rows=\(lease.ownedCount, privacy: .public) notices_lost=\(lost, privacy: .public) \
            \(lease.cleanupDiagnostic ?? "", privacy: .public) \(lease.routeDiagnostic, privacy: .public)
            """)
        return lost
    }

    /// Removes the rows that are still exactly what the marker names, then the marker,
    /// if a new reading shows that none of them is left (ADR-EX-INT-20).
    private func clear(_ routes: [ExternalLeaseRoute], _ journal: ExternalLeaseFileJournal) throws {
        let driver = try NativeExternalRouteDriver(applicationTunnel: "") // It adds nothing, so it needs no tunnel.
        let removed = try ExternalLeaseResidue.remove(routes, driver: driver)
        log.notice("residue named=\(routes.count, privacy: .public) removed=\(removed, privacy: .public) \(driver.diagnosticSummary, privacy: .public)")
        try journal.clearAuditedAbsence(routes: routes, observation: ExternalSystemSnapshotReader().capture(),
                                        uptime: ProcessInfo.processInfo.systemUptime, marked: true)
    }
}

/// The app at the other end. A new connection is another one, and what was revoked stays revoked.
private struct RoutePeer: Sendable {
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var revoked = false
        func cancel() { lock.withLock { revoked = true } }
        var isCancelled: Bool { lock.withLock { revoked } }
    }
    let uid: uid_t
    let cancellation = Cancellation()
}

private final class RouteEndpoint: NSObject, ExternalHelperXPC, @unchecked Sendable {
    let owner = RouteOwner()
    let peer: RoutePeer
    private let lock = NSLock()
    private var active = false
    init(uid: uid_t) { peer = RoutePeer(uid: uid) }

    func request(_ data: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard data.count <= RouteRequest.maximumBytes, let message = try? JSONDecoder().decode(RouteRequest.self, from: data),
              lock.withLock({ if active { return false }; active = true; return true }) else {
            peer.cancellation.cancel()
            reply(Data())
            return
        }
        Task {
            let result = await owner.handle(message, peer: peer)
            lock.withLock { active = false }
            reply((try? JSONEncoder().encode(result)) ?? Data())
        }
    }
}

private final class RouteListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let requirement: String
    private let lock = NSLock()
    private typealias Client = (channel: NSXPCConnection, endpoint: RouteEndpoint, watchdog: Task<Void, Never>)
    private var current: Client?
    private var exiting = false
    init(requirement: String) { self.requirement = requirement }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection channel: NSXPCConnection) -> Bool {
        let uid = channel.effectiveUserIdentifier
        guard consoleUser(uid) else { return false }
        let endpoint = RouteEndpoint(uid: uid)
        lock.lock()
        defer { lock.unlock() }
        guard !exiting, current == nil else { return false }
        // Even a peer that never sends hello must expire. Keep checking this
        // endpoint alone until disconnect finishes the owner's cleanup.
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard await endpoint.owner.tick(endpoint.peer) else {
                    await self?.disconnect(endpoint)
                    return
                }
            }
        }
        current = (channel, endpoint, watchdog)
        channel.setCodeSigningRequirement(requirement)
        channel.exportedInterface = NSXPCInterface(with: ExternalHelperXPC.self)
        channel.exportedObject = endpoint
        let end: @Sendable () -> Void = { [weak self, weak endpoint] in
            guard let endpoint else { return }
            endpoint.peer.cancellation.cancel()
            Task { await self?.disconnect(endpoint) }
        }
        channel.interruptionHandler = end
        channel.invalidationHandler = end
        channel.resume()
        return true
    }

    func disconnect(_ endpoint: RouteEndpoint) async {
        endpoint.peer.cancellation.cancel()
        await endpoint.owner.stop()
        let previous = lock.withLock { () -> Client? in
            guard current?.endpoint === endpoint else { return nil }
            defer { current = nil }
            return current
        }
        previous?.watchdog.cancel()
        previous?.channel.invalidate()
    }
    func shutdown() async {
        let endpoint = lock.withLock { exiting = true; return current?.endpoint }
        if let endpoint { await disconnect(endpoint) }
    }
}

@main struct RouteServiceMain {
    static func main() {
        guard CommandLine.arguments.count == 1,
              let team = try? RouteServiceIdentity.team(service: true),
              let rule = try? RouteServiceIdentity.requirement(team, service: false) else { exit(77) }
        let delegate = RouteListener(requirement: rule)
        let listener = NSXPCListener(machServiceName: RouteServiceIdentity.label)
        listener.setConnectionCodeSigningRequirement(rule)
        listener.delegate = delegate
        listener.resume()
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        // Not bound to the main actor, which `main` is: the signal arrives on another queue.
        let stop: @Sendable () -> Void = {
            Task { await delegate.shutdown(); exit(0) }
        }
        termination.setEventHandler(handler: stop)
        termination.resume()
        withExtendedLifetime((listener, delegate, termination)) { dispatchMain() }
    }
}
#else
@main struct RouteServiceMain { static func main() {} }
#endif
