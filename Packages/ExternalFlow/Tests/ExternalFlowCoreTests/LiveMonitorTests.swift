// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalFlowWire
@testable import ExternalFlowProvider

final class LiveMonitorTests: XCTestCase {
    private func row(_ index: Int) -> LiveConnection {
        .init(source: "org.example.app", hostname: "cdn.example.org", region: "CN",
              udp: false, ipv6: false, rule: index, uncertain: false)
    }

    func testBoundedNewestFirstNoUpdatesAfterCloseOrExpiry() throws {
        let start = ContinuousClock.now
        let monitor = LiveMonitor(UUID(), now: start)
        let evicted = monitor.add(row(0))
        for i in 1...63 { _ = monitor.add(row(i)) }
        let sample = monitor.add(row(64))
        evicted.received(512)
        sample.received(1024)
        sample.update { $0.path = .direct }
        let rows = try XCTUnwrap(monitor.poll(at: start + .seconds(1)))
        XCTAssertEqual(rows.count, 64)
        XCTAssertEqual(rows.first?.rule, 64)
        XCTAssertEqual(rows.last?.rule, 1)
        XCTAssertEqual(rows.first?.bytes, 1024)
        XCTAssertEqual(rows.first?.path, .direct)
        XCTAssertNil(monitor.poll(at: start + .seconds(5)))
        monitor.close()
        sample.received(64)
        XCTAssertNil(monitor.poll(at: start))
        let next = LiveMonitor(UUID())
        XCTAssertEqual(next.poll(), [])
    }

    func testDisplayMetadataOnly() {
        XCTAssertNil(LiveMonitor.domain("https://example.org/path?secret=1"))
        XCTAssertNil(LiveMonitor.domain("1.2.3.4"))
        XCTAssertNil(LiveMonitor.domain("::1"))
        XCTAssertNil(LiveMonitor.domain(nil))
        XCTAssertEqual(LiveMonitor.domain("CDN.Example.org."), "cdn.example.org")
        XCTAssertNil(LiveConnection(source: "app\nother", hostname: nil, region: nil, udp: true,
                                    ipv6: true, rule: nil, uncertain: true).source)
    }
}
#endif
