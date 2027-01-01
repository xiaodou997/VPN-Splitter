// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalFlowWire
import XCTest
@testable import ExternalPreview

final class LiveRatesTests: XCTestCase {
    func testProtocolAndFailureFiltersKeepOlderReportsUnknown() {
        let old = LiveConnection(source: "org.example", hostname: nil, region: nil,
                                 udp: true, ipv6: false, rule: nil, uncertain: true)
        XCTAssertTrue(LiveFilter.udp.includes(old))
        XCTAssertTrue(LiveFilter.ipv4.includes(old))
        XCTAssertTrue(LiveFilter.noName.includes(old))
        XCTAssertFalse(LiveFilter.udp443.includes(old))
        XCTAssertFalse(LiveFilter.issues.includes(old))
        var six = LiveConnection(source: "org.example", hostname: "example.org", region: nil,
                                 udp: true, ipv6: true, rule: 1, uncertain: false, udp443: true)
        XCTAssertTrue(LiveFilter.udp443.includes(six))
        XCTAssertTrue(LiveFilter.ipv6.includes(six))
        XCTAssertFalse(LiveFilter.tcp.includes(six))
        XCTAssertFalse(LiveFilter.noName.includes(six))
        six.ipv6PathUnavailable = true
        XCTAssertTrue(LiveFilter.issues.includes(six))
    }

    func testRealElapsedTimeAndMissingSamples() {
        var rates = LiveRates()
        var row = LiveConnection(source: "org.example.test", hostname: nil, region: nil, udp: false,
                                 ipv6: true, rule: nil, uncertain: true)
        let start = ContinuousClock.now
        rates.receive([row], at: start)
        XCTAssertNil(rates.rates[row.id])
        row.bytes = 1536
        rates.receive([row], at: start + .milliseconds(1500))
        XCTAssertEqual(rates.rates[row.id], 1024)
        rates.receive([], at: start + .seconds(2))
        XCTAssertTrue(rates.rates.isEmpty)
        rates.receive([row], at: start + .seconds(3))
        XCTAssertNil(rates.rates[row.id])
    }
}
#endif
