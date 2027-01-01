// SPDX-License-Identifier: MIT
// PERF-16. One offline pipeline, assembled with the existing in-memory driver
// and short-pipe fixture. Never start a provider or use the native route driver.
import ExternalControl
import ExternalFlowCore
import ExternalFlowWire
import Network

private enum InvalidSample: Error { case unexpected }

private struct Measurement: Encodable {
    let firstNS, lastNS, transferNS, cleanupNS: UInt64
    let bytes, batches, reads, selections: Int
}

private final class Replay {
    let queue = ApplicationRouteQueue()
    let sessionID = UUID()
    let driver: Driver
    let transaction: ExternalLeaseTransaction
    let order: OrderedRelay
    let plan: ApplicationFlowPlan
    let web: WebCandidates?
    var lease: ApplicationFlowLease
    var report = ExternalFlowProbeReport()
    var hits = [Int](repeating: 0, count: 64)
    var message: UInt64 = 0
    var serviceSequence: UInt64 = 2
    var bytes = 0, batches = 0, selections = 0
    var supportsReferences = false
    let encoder = JSONEncoder(), decoder = JSONDecoder()

    init(candidates: Int, directory: URL?) throws {
        driver = try Driver()
        driver.applicationScope = true
        driver.scopedTrial = true
        driver.capturedAt = 101
        let routePlan = try ExternalLeasePlan.session(observation: snapshot(), uptime: 101, clock: 10)
        let journal: any ExternalLeaseJournaling
        if let directory {
            journal = try ExternalLeaseFileJournal(directory: directory, owner: getuid(), trial: true)
        } else { journal = Journal() }
        transaction = ExternalLeaseTransaction(plan: routePlan, driver: driver, journal: journal,
                                                now: { 11 }, uptime: { 101 })
        transaction.start(consent: true)
        try transaction.hold(hosts: [ExternalLeaseTransaction.anchor], sites: [])
        guard transaction.state == .active, transaction.ownedCount == 1 else { throw InvalidSample.unexpected }

        var rules = (0..<62).map { ExternalSavedRule(target: "9.9.0.\($0)/32", routing: .init(.vpn)) }
        rules.append(.init(kind: .domainSuffix, target: "example.org", routing: .init(.direct)))
        rules.append(.init(target: "8.8.0.0/16", routing: .init(.vpn)))
        let data = try OrderedRules.encode(rules, way: .except, owners: [])
        plan = ApplicationFlowPlan(applications: [], interfaceIndex: 2, scoped: true, order: data)
        guard let relay = try OrderedRelay(plan, table: { throw InvalidSample.unexpected }) else {
            throw InvalidSample.unexpected
        }
        order = relay
        lease = ApplicationFlowLease(session: sessionID, now: .now)
        let until = WebCandidates.now + WebCandidates.lifetime
        let entries = try (0..<candidates).map { i -> WebCandidates.Entry in
            guard let key = OrderedRules.names("h\(i / 8).example.org")?.first else { throw InvalidSample.unexpected }
            return .init(0x08080001 + UInt32(i), key: key, until: until)
        }
        web = candidates == 0 ? nil : .init(tunnel: 7, revision: 1, entries: entries)
        // Confirm a fresh session and the full table before timing steady-state requests.
        _ = try exchange(grants: [])
        if web != nil { _ = try exchange(grants: []) }
        bytes = 0
    }

    func exchange(grants: [UInt32], now: ContinuousClock.Instant = .now,
                  acknowledged: () -> Void = {}) throws -> ApplicationRouteQueue.Update {
        let table = message == 0 && web != nil ? WebCandidates(tunnel: 7, revision: 0, entries: []) : web
        let request: ApplicationFlowRequest
        #if !BASELINE
        if message > 1, supportsReferences, let web {
            request = .init(session: sessionID, sequence: message, granted: grants,
                            hold: 250, webReference: web.reference)
        } else {
            request = fullRequest(table, grants)
        }
        #else
        request = fullRequest(table, grants)
        #endif
        let body = try encoder.encode(request)
        let decoded = try ApplicationFlowRequest.read(body)
        try lease.accept(decoded, now: .now)
        if let current = lease.web {
            guard current.tunnel == 7, current.entries.allSatisfy({ entry in
                guard case .v4(let raw) = entry.address else { return false }
                return ExternalPlanner.publicApplicationHost(.init(rawValue: raw))
            }) else { throw InvalidSample.unexpected }
        }
        let update = try queue.advance(granted: decoded.granted, now: now)
        if !grants.isEmpty { acknowledged() }
        #if BASELINE
        let reply = ApplicationFlowReply(request: decoded, report: report, sourceHits: [report.total],
            respondingFlows: [0], requested: update.requested, released: update.released,
            orderedHits: hits, webCounts: web == nil ? nil : WebCounts())
        #else
        let reply = ApplicationFlowReply(request: decoded, report: report, sourceHits: [report.total],
            respondingFlows: [0], requested: update.requested, released: update.released,
            orderedHits: hits, webCounts: web == nil ? nil : WebCounts(), supportsWebReferences: true)
        #endif
        let response = try encoder.encode(reply)
        let received = try decoder.decode(ApplicationFlowReply.self, from: response)
        _ = try received.verified(for: request, plan: plan)
        #if !BASELINE
        if message == 0 { supportsReferences = received.supportsWebReferences == true }
        #endif
        guard received.requested == update.requested, received.released == update.released,
              lease.web == table else { throw InvalidSample.unexpected }
        bytes += body.count + response.count
        message += 1
        return update
    }

    private func fullRequest(_ table: WebCandidates?, _ grants: [UInt32]) -> ApplicationFlowRequest {
        .init(session: sessionID, sequence: message, plan: message == 0 ? plan : nil, granted: grants,
              hold: message == 0 ? nil : web == nil ? 1000 : 250, web: table)
    }

    func apply(_ update: ApplicationRouteQueue.Update) throws {
        let request = RouteRequest(.update, session: sessionID, sequence: serviceSequence,
                                   index: 2, add: update.requested, release: update.released)
        let body = try encoder.encode(request)
        let decoded = try decoder.decode(RouteRequest.self, from: body)
        try decoded.validate()
        guard body.count <= RouteRequest.maximumBytes, decoded.session == sessionID,
              decoded.sequence == serviceSequence, transaction.hosts.isSuperset(of: decoded.release),
              decoded.add.allSatisfy({ ExternalPlanner.publicApplicationHost(.init(rawValue: $0)) })
        else { throw InvalidSample.unexpected }
        let wanted = transaction.hosts.subtracting(decoded.release).union(decoded.add)
        let refused = try transaction.hold(hosts: wanted, sites: [])
        try transaction.confirmPaths { _, index in
            selections += 1
            return index == nil ? 0x0a080002 : 0xc0000205
        }
        let ack = try encoder.encode(RouteResponse(decoded.id, refused: Array(refused)))
        let response = try decoder.decode(RouteResponse.self, from: ack)
        guard response.id == request.id, response.error == nil, try response.refusals(of: request).isEmpty,
              transaction.hosts == wanted else { throw InvalidSample.unexpected }
        serviceSequence += 1
        bytes += body.count + ack.count
        batches += 1
    }

    func check(_ endpoint: NWEndpoint, hostname: String?, direct: Bool) throws {
        guard let flow = order.flow(endpoint, hostname: hostname, source: .unselected, bound: false,
                                    own: false, identified: true) else { throw InvalidSample.unexpected }
        var row: Int?
        let way = flow.way(endpoint, paths: nil, ipv6: nil, matched: { row = $0 })
        guard way == (direct ? .selected : .system) else { throw InvalidSample.unexpected }
        if direct {
            guard row == 62 else { throw InvalidSample.unexpected }
            hits[62] += 1
            report.record(transport: .tcp, category: .browser, hasSource: true, hasHostname: true)
        }
    }

    func stop() throws {
        queue.stop()
        transaction.stop()
        guard transaction.state == .closed, driver.live.isEmpty,
              driver.adds.count == driver.removes.count, driver.rows == (try snapshot()).routes
        else { throw InvalidSample.unexpected }
    }
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func burst(flows: Int, shared: Bool, candidates: Int, directory: URL?) async throws -> Measurement {
    let replay = try Replay(candidates: candidates, directory: directory)
    let registry = ExternalFlowRelayRegistry()
    let count = shared ? 1 : flows
    let endpoints: [NWEndpoint] = (1...count).map { .hostPort(host: .init("8.8.0.\($0)"), port: 443) }
    let addresses = endpoints.map { ApplicationRouteQueue.address(of: $0)! }
    let owners = (0..<flows).map { _ in UUID() }
    try replay.check(endpoints[0], hostname: "other.invalid", direct: false)
    try replay.check(endpoints[0], hostname: nil, direct: false)
    try replay.check(.hostPort(host: "9.9.0.2", port: 443), hostname: "h0.example.org", direct: false)
    let reads = replay.driver.observeCount
    var offset = 0, first: UInt64 = 0, last: UInt64 = 0
    let start = now()
    // A single wave never exceeds 128 pending addresses.
    for wave in stride(from: 0, to: flows, by: ApplicationRouteQueue.waitingLimit) {
        for i in wave..<min(wave + ApplicationRouteQueue.waitingLimit, flows) {
            let j = i % count
            try replay.check(endpoints[j], hostname: "h\(j / 8).example.org", direct: true)
            guard try !replay.queue.submit(addresses[j], flow: owners[i]) else { throw InvalidSample.unexpected }
        }
        var update = try replay.exchange(grants: [])
        while !update.isEmpty {
            let grants = update.requested
            guard update.released.isEmpty, !grants.isEmpty, grants.count <= 8,
                  grants.elementsEqual(addresses.dropFirst(offset).prefix(8)) else { throw InvalidSample.unexpected }
            try replay.apply(update)
            offset += grants.count
            update = try replay.exchange(grants: grants) {
                last = now()
                if first == 0 { first = last }
            }
        }
    }
    guard offset == count, replay.transaction.ownedCount == count + 1, replay.report.total == flows,
          replay.batches == (count + 7) / 8 else { throw InvalidSample.unexpected }
    let controls = (replay.bytes, replay.batches, replay.driver.observeCount - reads, replay.selections)

    // Barrier for reproducibility: exercise the data plane after the last grant.
    let queue = replay.queue
    try await withThrowingTaskGroup(of: Void.self) { group in
        for i in owners.indices {
            group.addTask {
                let address = addresses[i % count], id = owners[i]
                guard try queue.submit(address, flow: id) else { throw InvalidSample.unexpected }
                try await cycle(registry) {
                    let request = Data(repeating: UInt8(i), count: 512)
                    let reply = Data(repeating: UInt8(i), count: 1024)
                    let a = ShortPipe(request), b = ShortPipe(reply)
                    let outcome = await ExternalFlowRelay(local: a, remote: b).run()
                    precondition(outcome == .completed)
                    await a.check(reply)
                    await b.check(request)
                    #if BASELINE
                    queue.finished(id)
                    #else
                    queue.finished(id, address: address)
                    #endif
                }
            }
        }
        try await group.waitForAll()
    }
    while await registry.activeCount != 0 { await Task.yield() }
    let transferred = now()
    // Advance only the queue's retirement clock. Never extend a lease.
    let future = ContinuousClock.now + .seconds(16)
    var retired = Set<UInt32>()
    for _ in 0...controls.1 {
        let update = try replay.exchange(grants: [], now: future)
        if update.isEmpty { break }
        guard update.requested.isEmpty, retired.isDisjoint(with: update.released) else { throw InvalidSample.unexpected }
        try replay.apply(update)
        retired.formUnion(update.released)
    }
    guard retired == Set(addresses), replay.transaction.ownedCount == 1 else { throw InvalidSample.unexpected }
    try replay.stop()
    return .init(firstNS: first - start, lastNS: last - start, transferNS: transferred - last,
                 cleanupNS: now() - transferred, bytes: controls.0, batches: controls.1,
                 reads: controls.2, selections: controls.3)
}

private func limits() async throws {
    let r = try Replay(candidates: 256, directory: nil)
    let owners = (0...191).map { _ in UUID() }
    let addresses = owners.indices.map { UInt32(0x08080001 + $0) }
    for wave in [0..<128, 128..<191] {
        for i in wave { _ = try r.queue.submit(addresses[i], flow: owners[i]) }
        if wave.lowerBound == 0 {
            do {
                _ = try r.queue.submit(addresses[128], flow: owners[128])
                throw InvalidSample.unexpected
            } catch is ApplicationRouteQueue.Busy {}
        }
        var next = try r.exchange(grants: [])
        while !next.isEmpty {
            try r.apply(next)
            next = try r.exchange(grants: next.requested)
        }
    }
    guard r.transaction.ownedCount == 192 else { throw InvalidSample.unexpected }
    let shared = UUID()
    guard try r.queue.submit(addresses[0], flow: shared),
          try !r.queue.submit(addresses[191], flow: owners[191]) else { throw InvalidSample.unexpected }
    r.queue.finished(owners[0])
    guard try r.exchange(grants: []).isEmpty else { throw InvalidSample.unexpected }
    r.queue.finished(shared)
    let swap = try r.exchange(grants: [])
    guard swap.released == [addresses[0]], swap.requested == [addresses[191]] else { throw InvalidSample.unexpected }
    try r.apply(swap)
    do {
        _ = try r.queue.advance(granted: [addresses[0]])
        throw InvalidSample.unexpected
    } catch ApplicationFlowError.wrongOrder {}
    guard try r.exchange(grants: swap.requested).isEmpty, r.transaction.ownedCount == 192 else {
        throw InvalidSample.unexpected
    }
    try r.stop()
    do {
        _ = try r.queue.submit(addresses[0])
        throw InvalidSample.unexpected
    } catch ApplicationFlowError.expired {}

    // Keep both reads suspended for every admitted relay. No sockets or extra
    // file descriptors: this tests the shared gate, not a kernel capacity.
    let registry = ExternalFlowRelayRegistry(), gate = ReadGate()
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<512 {
            group.addTask {
                try await cycle(registry) {
                    let result = await ExternalFlowRelay(local: gate, remote: gate).run()
                    precondition(result == .completed)
                }
            }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while await gate.pending < 1024 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        let full = await gate.pending == 1024
        var refused = false
        do { try await cycle(registry) {} }
        catch ExternalFlowRelayRegistry.AdmitError.limitReached { refused = true }
        await gate.finish()
        try await group.waitForAll()
        guard full && refused else { throw InvalidSample.unexpected }
    }
    while await registry.activeCount != 0 { await Task.yield() }
    try await cycle(registry) {}
    while await registry.activeCount != 0 { await Task.yield() }
}

private actor ReadGate: ExternalFlowPipe {
    private var waiters = [CheckedContinuation<Data?, Never>]()
    private var done = false
    var pending: Int { waiters.count }
    func readChunk(maxBytes: Int) async -> Data? {
        if done { return nil }
        return await withCheckedContinuation { waiters.append($0) }
    }
    func writeChunk(_ data: Data) { preconditionFailure("unexpected write") }
    func closeWrite() {}
    func close() { finish() }
    func finish() {
        done = true
        for waiter in waiters { waiter.resume(returning: nil) }
        waiters.removeAll()
    }
}

@main private enum CapacityBenchmark {
    static func main() async throws {
        if CommandLine.arguments.contains("--limits") {
            try await limits()
            print("pending=128 hosts=191 active=512 overflow_reuse=PASS cleanup=PASS")
            return
        }
        let disk = CommandLine.arguments.contains("--file")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = disk ? directory.appendingPathComponent("journal") : nil
        var output = [String: [Measurement]]()
        for (flows, shared, candidates) in [(1, false, 0), (8, false, 0), (24, false, 0), (125, false, 0),
                                           (125, false, 8), (125, false, 256), (125, true, 256), (191, false, 0)] {
            let name = "\(flows)-\(shared ? "shared" : "unique")-\(candidates)"
            for i in -2..<(disk ? 10 : 20) {
                let sample = try await burst(flows: flows, shared: shared, candidates: candidates, directory: journal)
                if i >= 0 { output[name, default: []].append(sample) }
            }
        }
        print(String(decoding: try JSONEncoder().encode(output), as: UTF8.self))
    }
}
