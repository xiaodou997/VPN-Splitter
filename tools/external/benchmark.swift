// SPDX-License-Identifier: MIT
// EX-INT-12. Synthetic by default. --snapshot explicitly opts into local,
// read-only system observation. No XPC listener, driver, journal or resolver.
import Foundation
import PolicyCore
import ExternalCore
import ExternalFlowWire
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
    try applicationHosts()
    #if os(macOS)
    try webRenewals()
    #endif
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

// Include both usable and protected addresses. Consume every result and
// check the count outside the timer so a faster failure cannot win.
private func applicationHosts() throws {
    let ips = (0..<8192).map { IPv4Address(rawValue: UInt32($0) &* 2_654_435_761) }
    var samples = Samples(), total = 0
    for i in 0..<110 {
        let start = DispatchTime.now().uptimeNanoseconds
        for j in 0..<512 where ExternalPlanner.publicApplicationHost(ips[(i * 512 + j) % ips.count]) {
            total += 1
        }
        samples.record(since: start, iteration: i, batch: 512)
    }
    guard total == 48_562 else { throw BenchmarkError.unexpectedResult }
    samples.report("application_host batch=512")
}

#if os(macOS)
// Request side only, including the IPv4 eligibility pass made by the extension.
// No NE message, path probe or real destination.
private func webRenewals() throws {
    for count in [8, WebCandidates.limit] {
        try webRenewal(count: count, grants: [])
        try webRenewal(count: count, grants: (1...8).map { UInt32(0x02030400 + $0) })
    }
}

private func webRenewal(count: Int, grants: [UInt32]) throws {
    let session = UUID()
    let order = try OrderedRules.encode([
        .init(kind: .domainSuffix, target: "example.org", routing: .init(.direct)),
        .init(target: "11.22.33.44/32", routing: .init(.vpn))
    ], way: .except, owners: [])
    let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 4, scoped: true, order: order)
    let until = WebCandidates.now + WebCandidates.lifetime
    let entries = try (0..<count).map { i -> WebCandidates.Entry in
        guard let key = OrderedRules.names("h\(i / 8).example.org")?.first else { throw BenchmarkError.unexpectedResult }
        return .init(UInt32(0x08080000 + i), key: key, until: until)
    }
    var lease = ApplicationFlowLease(session: session, now: .now)
    try lease.accept(.init(session: session, sequence: 0, plan: plan,
                           web: .init(tunnel: 7, revision: 0, entries: [])), now: .now)
    let web = WebCandidates(tunnel: 7, revision: 1, entries: entries)
    try lease.accept(.init(session: session, sequence: 1, web: web), now: .now)
    var full = Samples(), reference = Samples()
    var bytes = [Int: Int]()
    // ABBA pairs use the same sequence widths. Only the unchanged table is elided.
    for i in 0..<220 {
        let reuse = i % 4 == 1 || i % 4 == 2
        let request = ApplicationFlowRequest(session: session, sequence: UInt64(i + 2), granted: grants, hold: 250,
                                             web: reuse ? nil : web, webReference: reuse ? web.reference : nil)
        let start = DispatchTime.now().uptimeNanoseconds
        let data = try JSONEncoder().encode(request)
        let decoded = try ApplicationFlowRequest.read(data)
        try lease.accept(decoded, now: .now)
        guard let current = lease.web, current.entries.allSatisfy({ entry in
            guard case .v4(let raw) = entry.address else { return false }
            return ExternalPlanner.publicApplicationHost(.init(rawValue: raw))
        }) else { throw BenchmarkError.unexpectedResult }
        if reuse { reference.record(since: start, iteration: i / 2) }
        else { full.record(since: start, iteration: i / 2) }
        bytes[reuse ? 1 : 0] = data.count
        guard current == web else { throw BenchmarkError.unexpectedResult }
    }
    let label = "web_renewal_v4_\(entries.count) grants=\(grants.count)"
    full.report("\(label) full bytes=\(bytes[0] ?? 0)")
    reference.report("\(label) reference bytes=\(bytes[1] ?? 0)")
}

private func observe() throws {
    var capture = Samples()
    let reader = ExternalSystemSnapshotReader()
    for i in 0..<110 {
        let start = DispatchTime.now().uptimeNanoseconds
        _ = try reader.capture()
        capture.record(since: start, iteration: i)
    }
    capture.report("read_only_snapshot")
}
#endif

@main private enum Benchmark {
    static func main() async {
        do {
            switch Array(CommandLine.arguments.dropFirst()) {
            case []: try synthetic()
            #if os(macOS)
            case ["--web"]: try webRenewals()
            case ["--snapshot"]: try await Task.detached { try observe() }.value
            #endif
            default: throw BenchmarkError.arguments
            }
        } catch {
            print("benchmark_failed; check arguments or observation environment")
            exit(1)
        }
    }
}
