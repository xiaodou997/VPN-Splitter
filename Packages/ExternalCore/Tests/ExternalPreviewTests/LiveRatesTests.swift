// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalFlowWire
import XCTest
@testable import ExternalPreview

final class LiveRatesTests: XCTestCase {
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
