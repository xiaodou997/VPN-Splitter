// SPDX-License-Identifier: MIT
import XCTest
@testable import PolicyCore

final class OrderedPolicyTests: XCTestCase {
    func testFirstMatchIsNotLongestPrefixAndScopesAreConjunctions() throws {
        let broad = OrderedPolicy.Entry(application: "A", target: .any, action: .direct)
        let exception = OrderedPolicy.Entry(application: "A", target: .site("example.org", descendants: true), action: .vpn)
        let exact = OrderedPolicy.Entry(application: nil, target: .site("example.org", descendants: false), action: .direct)
        let input = OrderedPolicy.Input(application: "A", names: ["api.example.org", "example.org"])
        XCTAssertEqual(OrderedPolicy([exception, broad], fallback: .vpn).decide(input).action, .vpn)
        XCTAssertEqual(OrderedPolicy([broad, exception], fallback: .vpn).decide(input).action, .direct)
        let policy = OrderedPolicy([exception, broad, exact], fallback: .vpn)
        XCTAssertEqual(policy.matches(input), [true, true, false])
        XCTAssertEqual(policy.decide(input).certainIndex, 0)
        XCTAssertEqual(policy.matches(.init(application: "A")), [nil, true, nil])
        let sameWay = OrderedPolicy([exact, broad], fallback: .vpn).decide(.init(application: "A"))
        XCTAssertFalse(sameWay.uncertain)
        XCTAssertNil(sameWay.certainIndex)
        XCTAssertNil(policy.decide(.init(application: "B", names: input.names)).index)
        XCTAssertEqual(policy.decide(.init(application: "B", names: ["example.org"])).index, 2)
        XCTAssertTrue(policy.decide(.init(application: "A")).uncertain)
        XCTAssertTrue(policy.decide(.init(application: nil, names: ["other.org"])).uncertain)
        let rows = [OrderedPolicy.Entry(application: nil, target: .ipv4(try IPv4CIDR("9.9.9.0/24")), action: .direct),
                    .init(application: nil, target: .ipv4(try IPv4CIDR("9.9.9.9/32")), action: .vpn),
                    .init(application: nil, target: .ipv6(try IPv6CIDR("2400::/64")), action: .vpn),
                    .init(application: nil, target: .region("CN"), action: .direct)]
        let lookup = OrderedPolicy(rows, fallback: .vpn)
        XCTAssertEqual(lookup.decide(.init(ipv4: try IPv4Address("9.9.9.9"))).index, 0)
        XCTAssertEqual(lookup.decide(.init(ipv6: try IPv6Address("2400::1"), region: "CN")).index, 2)
        XCTAssertEqual(lookup.decide(.init(ipv6: try IPv6Address("2600::1"), region: "CN")).index, 3)
        XCTAssertTrue(lookup.decide(.init()).uncertain)
    }
}
