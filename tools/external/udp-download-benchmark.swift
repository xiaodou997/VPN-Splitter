// SPDX-License-Identifier: MIT
// Compiled by udp-download-benchmark.sh. No sockets, route writes or live observation.
import Foundation
import Network
import ExternalFlowCore

private struct Sample: Sendable { func received(_ n: Int) {} }
private let packets = 2048

private final class Sink: @unchecked Sendable {
    let peers: [NWEndpoint]
    private let lock = NSLock()
    private var received: [Int]
    private var start: UInt64 = 0
    private var total = 0
    private var elapsed: UInt64?
    init(_ peers: [NWEndpoint]) {
        self.peers = peers
        received = Array(repeating: 0, count: peers.count)
    }
    var time: UInt64? { lock.withLock { elapsed } }

    @inline(never) func writeDatagrams(_ batch: [(Data, NWEndpoint)]) async throws {
        precondition(batch.count == 1)
        let (data, endpoint) = batch[0]
        let index = Int(data[0])
        precondition(data.count == 1200 && endpoint == peers[index])
        lock.withLock {
            if total == 0 { start = DispatchTime.now().uptimeNanoseconds }
            received[index] += 1
            total += 1
            if total == packets {
                elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(received.allSatisfy { $0 == packets / peers.count })
            }
        }
    }
}

private actor Link: ExternalFlowUDPLink {
    let data: Data
    var left: Int
    init(_ index: Int, _ count: Int) {
        left = count
        data = Data(repeating: UInt8(index), count: 1200)
    }
    func send(_ data: Data) {}
    func receive() -> Data? {
        guard left > 0 else { return nil }
        left -= 1
        return data
    }
    func close() {}
}

private final class Source: ExternalFlowUDPDatagramSource, ExternalFlowUDPLinkFactory, @unchecked Sendable {
    let flow: Sink
    let sample: Sample? = nil
    private let lock = NSLock()
    private var initial = true
    init(_ peers: [NWEndpoint]) { flow = Sink(peers) }
    func makeLink(endpoint: ExternalFlowUDPEndpoint) async throws -> any ExternalFlowUDPLink {
        Link(flow.peers.firstIndex(of: endpoint.network)!, packets / flow.peers.count)
    }
    func readDatagrams() async throws -> [ExternalFlowUDPDatagram]? {
        if lock.withLock({ defer { initial = false }; return initial }) {
            return flow.peers.map { .init(endpoint: ExternalFlowUDPEndpoint($0)!, data: Data([1])) }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while flow.time == nil {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }
    // PROVIDER_WRITE
    func close() async {}
}

@main struct DownloadReplay {
    static func main() async {
        for family in [4, 6] {
            for count in [1, 8] {
                let peers: [NWEndpoint] = (1...count).map { i in
                    .hostPort(host: NWEndpoint.Host(family == 4 ? "192.0.2.\(i)" : "2001:db8::\(i)"), port: 443)
                }
                var times = [Double]()
                for iteration in 0..<55 {
                    let source = Source(peers)
                    let outcome = await ExternalFlowUDPRelay(source: source, factory: source).run()
                    precondition(outcome == .completed)
                    if iteration >= 5 { times.append(Double(source.flow.time!) / 1000) }
                }
                times.sort()
                print("v\(family)-\(count)", times[24], times[47])
            }
        }
    }
}
