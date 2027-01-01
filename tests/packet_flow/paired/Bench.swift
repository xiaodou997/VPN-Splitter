// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import WireGuardKit

#if SYSTEM_TRACE
import os

// Bracket the actual signpost, not the print. The intersection of all
// brackets bounds clock conversion without charging setup to a packet.
private let clockMarks = OSSignposter(subsystem: "local.vpnsplitter.paired", category: "Clock")
private func calibrate() {
    for _ in 0..<8 {
        let before = DispatchTime.now().uptimeNanoseconds
        clockMarks.emitEvent("Clock")
        let after = DispatchTime.now().uptimeNanoseconds
        print("clock", getpid(), before, after)
    }
}
#endif

private final class Stats: @unchecked Sendable {
    let lock = NSLock()
    var sent = 0, received = 0
    func live() -> Bool { lock.withLock { true } }
    func count(_ s: Int, _ r: Int) { lock.withLock { sent += s; received += r } }
}

@main struct Bench {
    static func main() throws {
        let provider = NEPacketTunnelProvider(), flow = provider.packetFlow
        // Only for the Swift model double. The devices generate their own ephemeral keys.
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        var interface = InterfaceConfiguration(privateKey: PrivateKey(base64Key: key)!)
        interface.addresses = [IPAddressRange(from: "10.0.0.1/24")!]
        var peer = PeerConfiguration(publicKey: PublicKey(base64Key: key)!)
        peer.endpoint = Endpoint(from: "198.51.100.1:51820")
        peer.allowedIPs = [IPAddressRange(from: "10.0.0.2/32")!]
        let config = TunnelConfiguration(name: nil, interface: interface, peers: [peer])
        let stats = Stats()
        let engine = try SplitterPacketFlowBackend.start(provider: provider, configuration: config, mtu: 1420,
            isCurrent: { stats.live() }, refuse: { _ in nil }, count: { stats.count($0, $1) }, failure: { _ in fatalError("engine") })
        let tail = CommandLine.arguments.contains("--tail")
        let rounds = tail ? 16_384 : 320, total = 4096
        var bytes = 0
        for size in (tail ? [1420] : [64, 1420]) {
            let pattern = (0..<32).map { i -> Data in
                var d = Data(repeating: UInt8(i), count: size)
                d.replaceSubrange(0..<20, with: [0x45, 0, UInt8(size >> 8), UInt8(size & 255), 0, 1, 0, 0, 64, 253, 0, 0, 10, 0, 0, 1, 10, 0, 0, 2])
                return d
            }
            let reply = pattern.map { $0.prefix(12) + $0[16..<20] + $0[12..<16] + $0[20...] }
            for width in (tail ? [8] : [1, 8, 32]) {
                let groups = stride(from: 0, to: 32, by: width).map { Array(pattern[$0..<($0 + width)]) }
                let protocols = Array(repeating: NSNumber(value: AF_INET), count: width)
                var ready = [Int](), echo = [Int](), starts = [UInt64]()
                for i in 0..<(rounds + 32) {
#if SYSTEM_TRACE
                    if i == 32 { calibrate() }
#endif
                    let (r, e, _, start) = flow.measure(groups, protocols, reply, total: width)
                    if i >= 32 {
                        ready.append(r)
                        echo.append(e)
                        if tail { starts.append(start) }
                    }
                    bytes += width * size
                }
                if tail {
#if SYSTEM_TRACE
                    calibrate()
#endif
                    print(size, width, ready, echo, starts)
#if SYSTEM_TRACE
                    fflush(nil)
#endif
                    continue
                }
                var stream = [Double]()
                for _ in 0..<4 {
                    stream.append(Double(flow.measure(groups, protocols, reply, total: total).2) / Double(total))
                    bytes += total * size
                }
                print(size, width, ready, echo, stream)
            }
        }
        let until = Date().addingTimeInterval(2)
        while !stats.lock.withLock({ stats.sent == bytes && stats.received == bytes }) {
            precondition(Date() < until)
            Thread.sleep(forTimeInterval: 0.001)
        }
        engine.stop()
        print("verified", bytes)
    }
}
