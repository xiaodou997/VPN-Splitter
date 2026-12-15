// SPDX-License-Identifier: MIT
// EX-INT-12. Synthetic by default. --snapshot explicitly opts into local,
// read-only system observation. No XPC listener, driver, journal or resolver.
import Foundation
import PolicyCore
import ExternalCore
import ExternalControl
import ExternalFlowCore

private enum BenchmarkError: Error { case arguments, unexpectedResult }

private struct Samples {
    var times: [Double] = []

    mutating func record(since start: UInt64, iteration: Int, batch: Int = 1) {
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if iteration >= 10 { times.append(Double(elapsed) / Double(batch) / 1_000_000) }
    }

    func report(_ name: String) {
        let sorted = times.sorted()
        precondition(sorted.count == 100)
        print(name, String(format: "p50_ms=%.6f p95_ms=%.6f max_ms=%.6f", sorted[49], sorted[94], sorted[99]))
    }
}

private func synthetic() throws {
    for kind: ExternalSavedRuleKind in [.application, .ipCIDR, .domain, .domainSuffix, .domainKeyword] {
        let rules = (0..<64).map { index in
            ExternalSavedRule(kind: kind, target: kind == .ipCIDR ? "10.0.1.\(index)/32" : "h\(index).example.org",
                              applicationIdentifier: kind == .application ? "org.example.\(index)" : nil)
        }
        let policy = try ExternalFlowPolicy(profile: .init(name: "bench", rules: rules))
        let miss = ExternalFlowDescriptor(sourceAppSigningIdentifier: "org.example.99",
                                          remoteHostname: "H99.Example.ORG.", destinationIPv4: try IPv4Address("10.0.1.99"))
        var samples = Samples()
        for i in 0..<110 {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<200 {
                guard policy.evaluate(miss) == .systemDefault else { throw BenchmarkError.unexpectedResult }
            }
            samples.record(since: start, iteration: i, batch: 200)
        }
        samples.report("flow_miss_64_\(kind.rawValue) batch=200")
    }

    let context = PlanContext(sessionID: "benchmark", backendID: "wireguard", generation: 1, networkEpoch: 1)
    func host(_ raw: UInt32) throws -> IPv4CIDR {
        try IPv4CIDR(address: .init(rawValue: raw), prefixLength: 32)
    }
    let rules = try (0..<512).map { i in
        try PolicyRule(id: "r\(i)", match: .ipv4(host(UInt32(i) &* 2_654_435_761)), action: .vpn)
    }
    let policy = IPv4Policy(defaultAction: .vpn, rules: rules)
    let ranges = try [IPv4CIDR("0.0.0.0/0")] + (1..<2048).map { try host(0x0a000000 + UInt32($0)) }
    let requirements = try (0..<256).map { i in
        try InfrastructureRequirement(id: "l\(i)", role: .localAddress, cidr: host(0xc0000200 + UInt32(i)))
    }
    let input = IPv4ConstraintInput(context: context, infrastructure: requirements,
                                    wireGuardPeers: [.init(id: "p1", allowedIPs: ranges)])
    func compile() throws -> ConstrainedIPv4PolicyPlan {
        try IPv4ConstrainedPolicyCompiler.compile(policy, capabilities: .wireGuard, context: context, constraints: input)
    }
    let reference = try compile()
    guard reference.routes.count == 25, reference.effectiveRegions.count == 12_499 else {
        throw BenchmarkError.unexpectedResult
    }
    var samples = Samples()
    for i in 0..<110 {
        let start = DispatchTime.now().uptimeNanoseconds
        let plan = try compile()
        samples.record(since: start, iteration: i)
        guard plan == reference else { throw BenchmarkError.unexpectedResult }
    }
    samples.report("wireguard_plan_512_rules_2048_prefixes_256_requirements")
}

private final class ObservationOnlyLease: ExternalControlledLease {
    var result = ExternalControlResult(.prepared)
    let proposals = [ExternalControlProposal(destination: "198.51.100.7/32", gateway: "192.0.2.1",
                                            interface: "en7", disposition: "wouldAdd")]
    func start() { result = .init(.active, owned: 1) } // In-memory test state only.
    func stop() { result = .init(.closed) }
    func poll() {
        do { _ = try ExternalSystemSnapshotReader().capture() }
        catch { result = .init(.closed) }
    }
}

private func observe() async throws {
    var capture = Samples(), status = Samples()
    let reader = ExternalSystemSnapshotReader()
    for i in 0..<110 {
        let start = DispatchTime.now().uptimeNanoseconds
        _ = try reader.capture()
        capture.record(since: start, iteration: i)
    }
    capture.report("read_only_snapshot")

    let peer = ExternalControlPeer(uid: 501)
    let service = ExternalControlService(allowApply: true, sustained: true,
        now: { ProcessInfo.processInfo.systemUptime }, authorize: { $0 == 501 }, factory: { _, _ in ObservationOnlyLease() })
    var hello = ExternalControlRequest(.hello)
    hello.sequence = 1
    _ = await service.handle(hello, peer: peer)
    var prepare = ExternalControlRequest(.prepare, instance: service.instance, profile: UUID(), revision: UUID(),
                                         rules: "198.51.100.7/32")
    prepare.sequence = 2
    let prepared = await service.handle(prepare, peer: peer)
    var activate = ExternalControlRequest(.apply, instance: service.instance, profile: prepare.profile,
                                         revision: prepare.revision, ticket: prepared.ticket)
    activate.sequence = 3
    let active = await service.handle(activate, peer: peer)
    guard active.result.state == .active else { throw BenchmarkError.unexpectedResult }
    for i in 0..<110 {
        var request = ExternalControlRequest(.status, instance: service.instance)
        request.sequence = UInt64(i + 4)
        let start = DispatchTime.now().uptimeNanoseconds
        let reply = await service.handle(request, peer: peer)
        status.record(since: start, iteration: i)
        guard reply.result.state == .active else { throw BenchmarkError.unexpectedResult }
    }
    await service.shutdown()
    status.report("in_process_status_synthetic_lease_real_read_only_snapshot")
}

@main private enum Benchmark {
    static func main() async {
        do {
            switch Array(CommandLine.arguments.dropFirst()) {
            case []: try synthetic()
            case ["--snapshot"]: try await Task.detached { try await observe() }.value
            default: throw BenchmarkError.arguments
            }
        } catch {
            print("benchmark_failed; check arguments or observation environment")
            exit(1)
        }
    }
}
