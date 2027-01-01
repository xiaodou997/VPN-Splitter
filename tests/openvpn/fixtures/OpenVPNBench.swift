// SPDX-License-Identifier: MIT
// PERF-16. Real client and server, synthetic packets through the paired flow double.
import Foundation
import NetworkExtension
import ProviderConfiguration
import Synchronization

private final class Counters: Sendable {
    let assigned = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    let epoch = Mutex<UInt64?>(nil)
    let bytes = Mutex((sent: 0, received: 0))

    func count(_ sent: Int, _ received: Int) {
        bytes.withLock { $0.sent += sent; $0.received += received }
    }

    func signal(_ number: Int, _ event: OpenVPNSignal) {
        if case .assigned(let id, _) = event {
            epoch.withLock { $0 = id }
            assigned.signal()
        }
    }
}

@main private enum OpenVPNBench {
    static func main() throws {
        let provider = NEPacketTunnelProvider(), counters = Counters()
        let engine = OpenVPNEngine(provider: provider, takes: { _ in false },
                                   count: counters.count, signal: counters.signal)
        let args = CommandLine.arguments
        let profile = try String(contentsOfFile: args[1], encoding: .utf8)
        engine.start(1, .init(profile: profile, username: args[2], password: args[3],
                              keyPassword: "", allowsCBC: false))
        precondition(counters.assigned.wait(timeout: .now() + 15) == .success)
        engine.open(counters.epoch.withLock { $0! }, ManagedIPv6Gate([]))

        var bytes = 0
        for size in [64, 1420] {
            let packets = (0..<32).map { n -> Data in
                var data = Data(repeating: UInt8(n), count: size)
                data.replaceSubrange(0..<20, with: [0x45, 0, UInt8(size >> 8), UInt8(size & 255),
                    0, 1, 0, 0, 64, 253, 0, 0, 10, 8, 0, 2, 198, 51, 100, 7])
                return data
            }
            let reply = packets.map { $0.prefix(12) + $0[16..<20] + $0[12..<16] + $0[20...] }
            for width in [1, 8, 32] {
                let groups = stride(from: 0, to: 32, by: width).map { Array(packets[$0..<($0 + width)]) }
                let protocols = Array(repeating: NSNumber(value: AF_INET), count: width)
                var ready = [Int](), echo = [Int](), stream = [Double]()
                for i in 0..<352 {
                    let (r, e, _, _) = provider.packetFlow.measure(groups, protocols, reply, total: width)
                    if i >= 32 { ready.append(r); echo.append(e) }
                    bytes += width * size
                }
                for _ in 0..<4 {
                    let elapsed = provider.packetFlow.measure(groups, protocols, reply, total: 4096).2
                    stream.append(Double(elapsed) / 4096)
                    bytes += 4096 * size
                }
                print(size, width, ready, echo, stream)
            }
        }
        engine.stop { counters.stopped.signal() }
        precondition(counters.stopped.wait(timeout: .now() + 5) == .success)
        precondition(counters.bytes.withLock { $0.sent == bytes && $0.received == bytes })
        print("verified", bytes)
    }
}
