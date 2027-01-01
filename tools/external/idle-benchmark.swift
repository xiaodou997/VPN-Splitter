// SPDX-License-Identifier: MIT
// EX-PERF-15. No XPC service, Network Extension, sockets or system settings.
// Build with the listener fixture or with ExternalFlowCore (see evidence).
import Darwin
import Foundation

private struct Sample {
    let time = ContinuousClock.now
    let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    private var usage = rusage_info_v4()

    init() {
        let result = withUnsafeMutablePointer(to: &usage) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(result == 0)
    }

    func report(from start: Sample, name: String) {
        print(name, "elapsed=\(time - start.time)", "cpu_ns=\(cpu - start.cpu)",
              "interrupt=\(usage.ri_interrupt_wkups - start.usage.ri_interrupt_wkups)",
              "package_idle=\(usage.ri_pkg_idle_wkups - start.usage.ri_pkg_idle_wkups)",
              "instructions=\(usage.ri_instructions - start.usage.ri_instructions)",
              "footprint=\(usage.ri_phys_footprint)", "peak=\(usage.ri_lifetime_max_phys_footprint)")
    }
}

#if !SERVICE
import ExternalFlowCore
import Synchronization

// As with a system pipe, closing the source must unblock a pending read.
private actor IdlePipe: ExternalFlowPipe, ExternalFlowUDPDatagramSource, ExternalFlowUDPLinkFactory {
    private var waiter: CheckedContinuation<Void, Never>?
    private var closed = false
    private func park() async {
        guard !closed else { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func readChunk(maxBytes: Int) async -> Data? { await park(); return nil }
    func readDatagrams() async -> [ExternalFlowUDPDatagram]? { await park(); return nil }
    func writeChunk(_ data: Data) { preconditionFailure() }
    func writeDatagrams(_ data: [ExternalFlowUDPDatagram]) { preconditionFailure() }
    func makeLink(endpoint: ExternalFlowUDPEndpoint) -> any ExternalFlowUDPLink { preconditionFailure() }
    func closeWrite() {}
    func close() {
        closed = true
        waiter?.resume()
        waiter = nil
    }
}
#endif

@main private enum IdleBenchmark {
    static func main() async throws {
        let seconds = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 300
        precondition((1...300).contains(seconds))
        #if SERVICE
        let delegate = RouteListener(requirement: "unused")
        // BASE_WATCHDOG
        defer { withExtendedLifetime(delegate) {} }
        #else
        let pressureChecks = Mutex(0)
        let expiries = Mutex<[Duration]>([])
        var runs = [Task<Void, Never>]()
        let start = ContinuousClock.now
        #if UDP_ONLY
        let arrivals = stride(from: 1, to: 256, by: 2)
        #else
        let arrivals = 0..<256
        #endif
        for i in arrivals {
            // Spread arrivals over two seconds. Simultaneous timers can coalesce.
            try await Task.sleep(until: start + .milliseconds(i * 8), clock: .continuous)
            let pipe = IdlePipe()
            if i.isMultiple(of: 2) {
                let relay = ExternalFlowRelay(local: pipe, remote: IdlePipe(), underPressure: {
                    pressureChecks.withLock { $0 += 1 }
                    return false
                })
                runs.append(Task {
                    let result = await relay.run()
                    precondition(result == .cancelled)
                })
            } else {
                let created = ContinuousClock.now
                let relay = ExternalFlowUDPRelay(source: pipe, factory: pipe)
                runs.append(Task {
                    let result = await relay.run()
                    if result == .completed { expiries.withLock { $0.append(ContinuousClock.now - created) } }
                    else { precondition(result == .cancelled) }
                })
            }
        }
        #endif
        try await Task.sleep(for: .milliseconds(100))
        let first = Sample()
        first.report(from: first, name: "start")
        var previous = first
        for end in Set([60, 85, seconds]).filter({ $0 <= seconds }).sorted() {
            try await Task.sleep(until: first.time + .seconds(end), tolerance: .zero, clock: .continuous)
            let sample = Sample()
            sample.report(from: previous, name: "to_\(end)")
            previous = sample
        }
        previous.report(from: first, name: "total")
        #if SERVICE
        await delegate.shutdown()
        #else
        let ages = expiries.withLock { $0.sorted() }
        print("pressure=\(pressureChecks.withLock { $0 })", "udp_expired=\(ages.count)")
        if seconds < 70 { precondition(ages.isEmpty) }
        if seconds >= 85 {
            precondition(ages.count == 128 && ages[0] >= .seconds(75))
            print("udp_first=\(ages[0]) udp_p95=\(ages[121]) udp_last=\(ages[127])")
        }
        let closing = ContinuousClock.now
        for run in runs { run.cancel() }
        for run in runs { await run.value }
        print("stop=\(ContinuousClock.now - closing)")
        #endif
    }
}
