// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import XCTest
@testable import ExternalCore
import PolicyCore

final class IPv6DiagnosisTests: XCTestCase {
    typealias Probe = ExternalIPv6PathProbe

    func testFullAddressAndUniqueInterfaceAreRequired() throws {
        for text in ["2001:db8:1::42", "2001:db8:2::42", "fd11:2233::55"] {
            var raw = in6_addr()
            XCTAssertEqual(inet_pton(AF_INET6, text, &raw), 1)
            XCTAssertEqual(Probe.address(raw), try IPv6Address(text))
        }
        let a = Probe.Owner(index: 7, way: .direct("en0"))
        let b = Probe.Owner(index: 11, way: .tunnel("utun4"))
        XCTAssertEqual(Probe.way([], scope: 0), .unknown)
        XCTAssertEqual(Probe.way([a], scope: 0), .direct("en0"))
        XCTAssertEqual(Probe.way([a, b], scope: 0), .unknown)
        XCTAssertEqual(Probe.way([a, b], scope: 11), .tunnel("utun4"))
        XCTAssertEqual(Probe.way([a], scope: 11), .unknown)
        XCTAssertEqual(Probe.way([.init(index: 0, way: .direct("en0"))], scope: 0), .unknown)
    }

    func testInvalidDestinationsDoNotProduceAUsableWay() throws {
        let excluded = try ["::", "::ffff:192.0.2.1", "fe80::1", "febf::1", "ff02::1"].map(IPv6Address.init)
        XCTAssertTrue(excluded.allSatisfy { !Probe.canQuery($0) })
        XCTAssertEqual(Probe.ways(excluded), Array(repeating: .unknown, count: excluded.count))
        XCTAssertTrue(Probe.ways([]).isEmpty)
    }

    func testOnlyTheActiveTunnelAndItsVerifiedPhysicalNetworkCanBeCompared() throws {
        let link = ExternalInterface(name: "en0", isUp: true, isTunnelCandidate: false, addresses: [], linkIndex: 7)
        let vpn = ExternalInterface(name: "utun4", isUp: true, isTunnelCandidate: true, addresses: [], linkIndex: 11)
        let pair = try XCTUnwrap(Probe.Pair(link, vpn))
        XCTAssertNil(Probe.Pair(vpn, link))
        XCTAssertNil(Probe.Pair(link, .init(name: "utun4", isUp: true, isTunnelCandidate: true, addresses: [], linkIndex: 7)))
        let ip = try IPv6Address("2001:db8::3")
        XCTAssertTrue(Probe.comparable([ip], [.tunnel("utun4")], pair))
        for way in [Probe.Way.tunnel("utun7"), .direct("en0"), .unknown, .none] {
            XCTAssertFalse(Probe.comparable([ip, ip], [.tunnel("utun4"), way], pair))
        }
        for address in ["::1", "fd00::1", "64:ff9b::1"] {
            XCTAssertFalse(try Probe.comparable([IPv6Address(address)], [.tunnel("utun4")], pair))
        }
        XCTAssertEqual(Probe.comparison([.direct("en0")], pair), .hasSource)
        XCTAssertEqual(Probe.comparison([.none], pair), .noPath)
        XCTAssertEqual(Probe.comparison([.direct("en1")], pair), .uncertain)
        XCTAssertEqual(Probe.comparison([.direct("en0"), .none], pair), .uncertain)
        XCTAssertEqual(Probe.comparison([.tunnel("utun4")], pair), .uncertain)
    }

    /// Local numeric literals exercise the actual Darwin conversions without external DNS.
    func testSystemSelectionOfLoopbackWithoutTraffic() throws {
        let six = try IPv6Address("::1")
        XCTAssertEqual(try ExternalSystemResolver.siteIPv6("::1"), [six])
        XCTAssertEqual(try ExternalSystemResolver.siteIPv4("127.0.0.1"), [try IPv4Address("127.0.0.1")])
        XCTAssertEqual(Probe.ways([six]), [.direct("lo0")])
    }
}
#endif
