// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowCore
import ExternalFlowWire
@testable import ExternalFlowProvider
import Network
import NetworkExtension
import PolicyCore
import XCTest

/// EX-IP6-01 / EX-INCLUDE-01. Experiments on fixtures and in-memory SDK objects only.
/// Nothing here can install settings, choose a real interface or open a connection.
final class ExternalCompatibilityTests: XCTestCase {
    func testUDPKeysPreserveThePreviousNetworkRoundTripAndSize() throws {
        let hosts: [NWEndpoint.Host] = [
            "192.0.2.1", "203.0.113.250", "2001:db8:1::42", "2001:db8:2::42",
            "2400:abc:1:2:3:4:5:6789", "::1", "example.org", .name("EXAMPLE.org", nil),
            .name("192.0.2.123", nil), .name("2001:db8::12", nil), .name("3.example.test", nil),
            .ipv4(try XCTUnwrap(Network.IPv4Address("192.0.2.1%lo0"))),
            .ipv6(try XCTUnwrap(Network.IPv6Address("::ffff:192.0.2.1"))),
            .name("::ffff:c000:201", nil),
            .ipv6(try XCTUnwrap(Network.IPv6Address("::192.0.2.1"))),
            .ipv6(try XCTUnwrap(Network.IPv6Address("fe80::1%lo0"))),
            .ipv6(try XCTUnwrap(Network.IPv6Address("fe80::1")))
        ]
        var keys = Set<ExternalFlowUDPEndpoint>()
        for host in hosts {
            for port: NWEndpoint.Port in [443, 65535] {
                let endpoint = NWEndpoint.hostPort(host: host, port: port)
                let key = try XCTUnwrap(ExternalFlowUDPEndpoint(endpoint))
                let text = "\(host)"
                XCTAssertEqual(key.host, text)
                XCTAssertEqual(key, .init(host: text, port: port.rawValue))
                XCTAssertEqual(key.network, .hostPort(host: NWEndpoint.Host(text), port: port))
                XCTAssertTrue(keys.insert(key).inserted)
            }
        }
        XCTAssertNil(ExternalFlowUDPEndpoint(.unix(path: "/unused")))
        XCTAssertLessThanOrEqual(MemoryLayout<ExternalFlowUDPEndpoint>.stride, MemoryLayout<(String, UInt16)>.stride)
        XCTAssertLessThanOrEqual(MemoryLayout<ExternalFlowUDPDatagram>.stride, MemoryLayout<(String, UInt16, Data)>.stride)
    }

    func testBinaryUDPAddressesAgreeWithCanonicalTextAcrossBothFamilies() throws {
        for i in 1...512 {
            let four = PolicyCore.IPv4Address(rawValue: UInt32(i) &* 2_654_435_761)
            let six = PolicyCore.IPv6Address(rawValue: UInt128(0x2400) << 112 | UInt128(i) << 72 | UInt128(four.rawValue))
            for text in [four.description, six.description] {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(text), port: 443)
                let key = try XCTUnwrap(ExternalFlowUDPEndpoint(endpoint))
                XCTAssertEqual(key.host, text)
                XCTAssertEqual(key.network, endpoint)
                XCTAssertEqual(key, .init(host: text, port: 443))
            }
        }
    }

    func testIPv6ProxyRulesCanBeDescribedWithoutApplyingThem() throws {
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let network = try XCTUnwrap(ApplicationFlowPlan.ipv6Networks.first)
        let endpoint = NWEndpoint.hostPort(host: .init(network.first), port: .any)
        let protocols: [NENetworkRule.`Protocol`] = [.TCP, .UDP]
        settings.includedNetworkRules = protocols.map {
            NENetworkRule(remoteNetworkEndpoint: endpoint, remotePrefix: network.prefix,
                          localNetworkEndpoint: nil, localPrefix: 0, protocol: $0, direction: .outbound)
        }
        let rules = try XCTUnwrap(settings.includedNetworkRules)
        XCTAssertEqual(rules.map(\.matchProtocol), protocols)
        for rule in rules {
            XCTAssertEqual(rule.matchRemoteHostOrNetworkEndpoint, endpoint)
            XCTAssertEqual(rule.matchRemotePrefix, 3)
            XCTAssertEqual(rule.matchDirection, .outbound)
            XCTAssertNil(rule.matchLocalNetworkEndpoint)
        }
    }

    func testIPv6NeedsItsOwnHostIdentityAndAdmission() throws {
        let first = try PolicyCore.IPv6Address("2001:db8:1::42")
        let second = try PolicyCore.IPv6Address("2001:db8:2::42")
        XCTAssertEqual(UInt32(truncatingIfNeeded: first.rawValue), UInt32(truncatingIfNeeded: second.rawValue))
        let host = try IPv6CIDR(address: first, prefixLength: 128)
        XCTAssertTrue(host.contains(first))
        XCTAssertFalse(host.contains(second))
        XCTAssertThrowsError(try ExternalSites([.init(kind: .ipCIDR, target: host.description)]))
        for address in [first, second] {
            let endpoint = NWEndpoint.hostPort(host: .init(address.description), port: 443)
            XCTAssertNil(ApplicationRouteQueue.address(of: endpoint))
            XCTAssertEqual(RelayAdmission.decide(endpoint, nil, nil), .refuse)
            XCTAssertEqual(RelayAdmission.decide(endpoint, .around, nil), .relay)
        }
    }

    /// On a dual-stack network the routes for the two families can have different owners.
    /// Classify only the supplied IPv6 routes. A tie across interfaces is inconclusive.
    func testIPv6MoreSpecificRoutesAndTiesChangeTheAnswerPerAddress() throws {
        enum Path: Hashable { case physical, vpn }
        var routes: [(IPv6CIDR, Path)] = [(try IPv6CIDR("::/0"), .vpn)]
        func path(_ text: String) throws -> Path? {
            let address = try PolicyCore.IPv6Address(text)
            let matches = routes.filter { $0.0.contains(address) }
            guard let length = matches.map({ $0.0.prefixLength }).max() else { return nil }
            let owners = Set(matches.filter { $0.0.prefixLength == length }.map { $0.1 })
            return owners.count == 1 ? owners.first : nil
        }
        let a = "2001:db8:1::42", b = "2001:db8:2::42"
        XCTAssertEqual(try path(a), .vpn)
        routes.append((try IPv6CIDR("2001:db8:1::/64"), .physical))
        XCTAssertEqual(try path(a), .physical)
        XCTAssertEqual(try path(b), .vpn)
        routes.append((try IPv6CIDR("2001:db8:1::/64"), .vpn))
        XCTAssertNil(try path(a))
        routes.removeAll()
        XCTAssertNil(try path(b))
    }

    /// Inverting the existing list cannot distinguish a normal unlisted app from
    /// the VPN transport, a new helper of a listed app, or an unidentified flow.
    func testAnUnselectedSourceIsNotPermissionToSendItDirectly() throws {
        let code = Data(repeating: 1, count: 20)
        let plan = ApplicationFlowPlan(applications: [.init(identifier: "example.Browser", code: code)], interfaceIndex: 7)
        let index = try plan.sourceIndex()
        XCTAssertEqual(index.match(identifier: "example.Browser", code: code).owner, "example.Browser")
        XCTAssertEqual(index.match(identifier: "example.Browser", code: Data(repeating: 2, count: 20)), .unverified)
        for identifier in ["example.Music", "example.VPN.transport", "example.Browser.NewHelper", ""] {
            XCTAssertEqual(index.match(identifier: identifier, code: code), .unselected)
        }
    }

    /// A single destination route cannot send two applications to different exits.
    func testDefaultDirectCannotBeExpressedByAnInvertedSiteList() throws {
        let listed = try ExternalSites([.init(kind: .ipCIDR, target: "192.0.2.0/24")])
        let code = Data(repeating: 1, count: 20)
        let index = try ApplicationFlowPlan(applications: [.init(identifier: "example.Browser", code: code)],
                                            interfaceIndex: 7).sourceIndex()
        func wantsVPN(_ host: String) throws -> [Bool] {
            let destination = try PolicyCore.IPv4Address(host)
            let byAddress = listed.blocks.contains { $0.contains(destination) }
            return ["example.Browser", "example.Music"].map {
                index.match(identifier: $0, code: code).owner != nil || byAddress
            }
        }
        XCTAssertEqual(try wantsVPN("192.0.2.42"), [true, true])
        XCTAssertEqual(try wantsVPN("198.51.100.42"), [true, false])
    }
}
#endif
