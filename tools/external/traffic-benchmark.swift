// SPDX-License-Identifier: MIT
// EX-PERF-02. Compile alongside the provider sources. Only in-memory
// endpoints and synthetic data, no provider start, sockets or route driver.
import ExternalFlowCore
import Foundation
import Network

private func report(_ name: String, _ samples: [Double]) {
    let values = samples.sorted()
    precondition(values.count == 100)
    print(name, String(format: "p50_us=%.3f p95_us=%.3f", values[49], values[94]))
}

private func burst(_ count: Int) throws {
    let owners = (0..<count).map { _ in UUID() }
    let addresses = (0..<count).map { 0x08080000 + UInt32($0) }
    var times = [Double]()
    for i in 0..<110 {
        let queue = ApplicationRouteQueue()
        let start = DispatchTime.now().uptimeNanoseconds
        for j in addresses.indices { _ = try queue.submit(addresses[j], flow: owners[j]) }
        var granted = [UInt32](), offset = 0
        repeat {
            let update = try queue.advance(granted: granted)
            granted = update.requested
            precondition(update.released.isEmpty && granted.count <= 8 &&
                         granted.elementsEqual(addresses.dropFirst(offset).prefix(8)))
            offset += granted.count
        } while !granted.isEmpty
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(offset == count)
        if i >= 10 { times.append(Double(elapsed) / 1_000) }
        queue.stop()
    }
    report("route_queue_\(count)", times)
}

// The first datagram establishes each link. Only measure subsequent batches
// after all eight response loops have started, so no waiting queue can overflow.
private actor Traffic: ExternalFlowUDPDatagramSource, ExternalFlowUDPLinkFactory {
    private let peers: [NWEndpoint]
    private let block = Data(repeating: 42, count: 1_200)
    private var links = [Link]()
    private var ready = 0
    private var batch = 0
    private var start: UInt64 = 0
    private var times = [Double]()

    init(ipv6: Bool) {
        peers = (1...8).map { i in
            .hostPort(host: NWEndpoint.Host(ipv6 ? "2001:db8::\(i)" : "192.0.2.\(i)"), port: 443)
        }
    }

    private actor Link: ExternalFlowUDPLink {
        private weak var traffic: Traffic?
        private(set) var sent = 0
        init(_ traffic: Traffic) { self.traffic = traffic }
        func send(_ data: Data) { precondition(data.count == 1_200); sent += 1 }
        func receive() async -> Data? { await traffic?.started(); return nil }
        func close() {}
    }
    private func started() { ready += 1 }
    func makeLink(endpoint: ExternalFlowUDPEndpoint) -> any ExternalFlowUDPLink {
        precondition(peers.contains(endpoint.network))
        let link = Link(self)
        links.append(link)
        return link
    }
    func readDatagrams() async throws -> [ExternalFlowUDPDatagram]? {
        if batch == 0 {
            batch = 1
            return peers.map { .init(endpoint: ExternalFlowUDPEndpoint($0)!, data: block) }
        }
        if batch == 1 {
            let deadline = ContinuousClock.now + .seconds(2)
            while ready < peers.count {
                precondition(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        if batch > 11 {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            times.append(Double(elapsed) / 1_000)
        }
        guard batch <= 110 else { return nil }
        batch += 1
        start = DispatchTime.now().uptimeNanoseconds
        return (0..<256).map { i in
            .init(endpoint: ExternalFlowUDPEndpoint(peers[i % peers.count])!, data: block)
        }
    }
    func writeDatagrams(_ datagrams: [ExternalFlowUDPDatagram]) { preconditionFailure("No replies") }
    func close() {}
    func check(_ name: String) async {
        precondition(links.count == peers.count)
        for link in links {
            let count = await link.sent
            precondition(count == 1 + 110 * 32)
        }
        report(name, times)
    }
}

@main private enum TrafficBenchmark {
    static func main() async throws {
        for count in [8, 24, 125] { try burst(count) }
        for six in [false, true] {
            let traffic = Traffic(ipv6: six)
            let outcome = await ExternalFlowUDPRelay(source: traffic, factory: traffic).run()
            precondition(outcome == .completed)
            await traffic.check(six ? "udp6_out_256" : "udp4_out_256")
        }
    }
}
