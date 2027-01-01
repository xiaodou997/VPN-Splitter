// SPDX-License-Identifier: MIT
// EX-PERF-14. Compile in the relay engine's file (see docs/evidence/ex-perf-14.md).
// No provider, DNS, route changes or external traffic.
import ExternalFlowCore
import Foundation
import Network
import Synchronization

private func report(_ name: String, _ samples: [UInt64]) {
    let sorted = samples.sorted()
    precondition(!sorted.isEmpty && sorted.count % 100 == 0)
    print(name, "n=\(sorted.count)", "p50_ns=\(sorted[sorted.count / 2 - 1])",
          "p95_ns=\(sorted[sorted.count * 95 / 100 - 1])", "p99_ns=\(sorted[sorted.count * 99 / 100 - 1])")
}

private final class Probe: Sendable {
    private final class Weak {
        weak var value: NWConnection?
        init(_ value: NWConnection) { self.value = value }
    }
    private let weakRef: Mutex<Weak>
    init(_ connection: NWConnection) { weakRef = Mutex(Weak(connection)) }
    var reference: NWConnection? { weakRef.withLock { $0.value } }
}

private func listen() async throws -> NWListener {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    parameters.requiredInterfaceType = .loopback
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { peer in
        peer.start(queue: .global())
        peer.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in peer.cancel() }
    }
    return try await withCheckedThrowingContinuation { continuation in
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                listener.stateUpdateHandler = nil
                continuation.resume(returning: listener)
            case .failed(let error), .waiting(let error):
                listener.stateUpdateHandler = nil
                listener.cancel()
                continuation.resume(throwing: error)
            default: break
            }
        }
        listener.start(queue: DispatchQueue(label: "relay.benchmark.listener"))
    }
}

private func dial(_ endpoint: NWEndpoint, tcp: Bool) async throws -> (Probe, UInt64) {
    let connection = NWConnection(to: endpoint, using: tcp ? .tcp : .udp)
    defer { connection.cancel() }
    let start = DispatchTime.now().uptimeNanoseconds
    try await ExternalFlowRelayEngine.established(connection)
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    return (Probe(connection), elapsed)
}

private func loopback(tcp: Bool) async throws {
    let listener = try await listen()
    defer { listener.cancel() }
    guard let port = listener.port else { throw SampleError.missingPort }
    let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
    var probes = [Probe](), times = [UInt64]()
    for i in 0..<1050 {
        let (probe, time) = try await dial(endpoint, tcp: tcp)
        if i >= 50 { probes.append(probe); times.append(time) }
    }
    report(tcp ? "tcp" : "udp", times)
    try await checkLifetime(probes)
}

private func checkLifetime(_ probes: [Probe]) async throws {
    try await Task.sleep(for: .milliseconds(100))
    print("alive_100ms=\(probes.count { $0.reference != nil })")
    if CommandLine.arguments.contains("--expiry") {
        try await Task.sleep(for: .seconds(10.9))
        print("alive_11000ms=\(probes.count { $0.reference != nil })")
    }
}

private func cycle(_ registry: ExternalFlowRelayRegistry,
                   body: @Sendable () async -> Void = {}) async throws {
    #if BASELINE
    try await registry.admit()
    await body()
    Task { await registry.release() }
    #else
    try await registry.withSlot(body)
    #endif
}

private enum SampleError: Error { case dialFailed, missingPort }

private func mixed() async throws {
    let listener = try await listen()
    defer { listener.cancel() }
    guard let port = listener.port else { throw SampleError.missingPort }
    let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
    let registry = ExternalFlowRelayRegistry()
    let probes = Mutex<[Probe]>([])
    let failed = Mutex(false)
    var times = [UInt64]()
    for batch in 0..<210 {
        let start = DispatchTime.now().uptimeNanoseconds
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<16 {
                group.addTask {
                    try await cycle(registry) {
                        do {
                            let (probe, _) = try await dial(endpoint, tcp: i.isMultiple(of: 2))
                            if batch >= 10 { probes.withLock { $0.append(probe) } }
                        } catch { failed.withLock { $0 = true } }
                    }
                }
            }
            try await group.waitForAll()
        }
        if failed.withLock({ $0 }) { throw SampleError.dialFailed }
        if batch >= 10 { times.append(DispatchTime.now().uptimeNanoseconds - start) }
    }
    while await registry.activeCount != 0 { await Task.yield() }
    let all = probes.withLock { $0 }
    precondition(all.count == 3200)
    report("mixed16", times)
    try await checkLifetime(all)
}

private func slots() async throws {
    let registry = ExternalFlowRelayRegistry()
    var times = [UInt64](), pending = 0
    for i in 0..<550 {
        let start = DispatchTime.now().uptimeNanoseconds
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<128 { group.addTask { try await cycle(registry) } }
            try await group.waitForAll()
        }
        let count = await registry.activeCount
        #if BASELINE
        if count != 0 { while await registry.activeCount != 0 { await Task.yield() } }
        #else
        precondition(count == 0)
        #endif
        if i >= 50 {
            times.append(DispatchTime.now().uptimeNanoseconds - start)
            pending += count
        }
    }
    report("slots128", times)
    print("pending_total=\(pending)")

    // Keep all but one slot occupied. Try a second admission immediately
    // after the first user of the last slot has finished, then reset.
    let held = ExternalFlowRelayLimits.default.maxConcurrent - 1
    for _ in 0..<held { try await registry.admit() }
    var refused = 0
    for _ in 0..<1000 {
        try await cycle(registry)
        do {
            try await registry.admit()
            await registry.release()
        } catch ExternalFlowRelayRegistry.AdmitError.limitReached { refused += 1 }
        while await registry.activeCount > held { await Task.yield() }
    }
    for _ in 0..<held { await registry.release() }
    let remaining = await registry.activeCount
    precondition(remaining == 0)
    print("refused_1000=\(refused)")
}

// Exercise the actual two-direction copy and watchdog with in-memory pipes.
// Each side sends one distinct chunk, half-closes and receives the other one.
private actor ShortPipe: ExternalFlowPipe {
    private var outgoing: Data?
    private var received: Data?
    private var halfClosed = false
    private var closed = false

    init(_ data: Data) { outgoing = data }
    func readChunk(maxBytes: Int) -> Data? {
        defer { outgoing = nil }
        return outgoing
    }
    func writeChunk(_ data: Data) {
        precondition(received == nil && !halfClosed && !closed)
        received = data
    }
    func closeWrite() { halfClosed = true }
    func close() { closed = true }
    func check(_ data: Data) {
        precondition(outgoing == nil && received == data && halfClosed && closed)
    }
}

private func shortRelays() async throws {
    let registry = ExternalFlowRelayRegistry()
    let request = Data(repeating: 17, count: 512), reply = Data(repeating: 23, count: 1024)
    var times = [UInt64]()
    for batch in 0..<220 {
        let start = DispatchTime.now().uptimeNanoseconds
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask {
                    try await cycle(registry) {
                        let a = ShortPipe(request), b = ShortPipe(reply)
                        let result = await ExternalFlowRelay(local: a, remote: b).run()
                        precondition(result == .completed)
                        await a.check(reply)
                        await b.check(request)
                    }
                }
            }
            try await group.waitForAll()
        }
        while await registry.activeCount != 0 { await Task.yield() }
        if batch >= 20 { times.append(DispatchTime.now().uptimeNanoseconds - start) }
    }
    report("relays32", times)
}

@main
private enum RelayBenchmark {
    static func main() async {
        do { try await run() }
        catch {
            print("Invalid sample. Check loopback availability and wait for local ports to be recycled.")
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "tcp": try await loopback(tcp: true)
        case "udp": try await loopback(tcp: false)
        case "mixed": try await mixed()
        case "short": try await shortRelays()
        case "slots": try await slots()
        default:
            print("Expected tcp, udp, mixed, short or slots")
            exit(EXIT_FAILURE)
        }
    }
}
