// SPDX-License-Identifier: MIT
import XCTest
import ExternalCore
@testable import GuardPrototype
#if os(macOS)
import Network
#endif

final class GuardPrototypeTests: XCTestCase {
    private func compile(_ list: SplitList) throws -> DisconnectedFilter {
        try DisconnectedFilter(DisconnectedFilter.compile(list, way: .only, masterEnabled: true))
    }
    func testEarlierExceptionsAndDisabledRules() throws {
        let host = ExternalSavedRule(target: "203.0.113.7/32", routing: .init(.direct))
        let subnet = ExternalSavedRule(target: "203.0.113.0/24")
        var list = SplitList(rules: [host, subnet, .init(kind: .domain, target: "example.org")])
        try list.setLocked(true, ruleID: subnet.id, way: .only)
        let filter = try compile(list)
        XCTAssertFalse(filter.blocks(.ipv4(0xcb007107)))
        XCTAssertTrue(filter.blocks(.ipv4(0xcb007108)))
        XCTAssertFalse(filter.blocks(.ipv4(0xcb007208)))
        list.rules[0].routing = .init(.vpn)
        XCTAssertFalse(try compile(list).blocks(.ipv4(0xcb007107)))
        list.rules[0].enabled = false
        XCTAssertTrue(try compile(list).blocks(.ipv4(0xcb007107)))
        list.rules[0].enabled = true
        list.rules.swapAt(0, 1)
        XCTAssertTrue(try compile(list).blocks(.ipv4(0xcb007107)))
        list.rules.swapAt(0, 2)
        XCTAssertThrowsError(try compile(list))
    }

    func testNoImplicitActivationOrUnsupportedApp() throws {
        let app = ExternalSavedRule(kind: .application, target: "Chat", applicationIdentifier: "org.example.chat")
        var list = SplitList(rules: [app])
        XCTAssertThrowsError(try compile(list))
        try list.setLocked(true, ruleID: app.id, way: .only)
        XCTAssertThrowsError(try compile(list))
        XCTAssertThrowsError(try DisconnectedFilter.compile(list, way: .only, masterEnabled: false))
        XCTAssertThrowsError(try DisconnectedFilter(Data(repeating: 1, count: 32769)))
        XCTAssertThrowsError(try DisconnectedFilter(Data(#"{"version":1,"entries":[]}"#.utf8)))
    }

    #if os(macOS)
    func testSocketEndpoints() throws {
        var list = SplitList(rules: [.init(target: "203.0.113.7/32")])
        try list.setLocked(true, ruleID: list.rules[0].id, way: .only)
        let filter = try compile(list)
        for value in ["203.0.113.7", "::ffff:203.0.113.7", "example.org"] {
            XCTAssertTrue(filter.blocks(.init(endpoint: .hostPort(host: .init(value), port: 443))))
        }
        XCTAssertTrue(filter.blocks(.init(endpoint: nil)))
        for value in ["203.0.113.8", "::ffff:203.0.113.8", "2001:db8::1"] {
            XCTAssertFalse(filter.blocks(.init(endpoint: .hostPort(host: .init(value), port: 443))))
        }
    }
    #endif
}

extension GuardPrototypeTests {
    func testSignedFamilyAndOrderedExceptions() throws {
        typealias ID = DisconnectedFilter.Identity
        let main = ID(identifier: "org.example.chat", codeHash: Data(repeating: 1, count: 20))
        let helper = ID(identifier: "org.example.helper", codeHash: Data(repeating: 2, count: 20))
        let other = ID(identifier: "org.example.other", codeHash: main.codeHash)
        let changed = ID(identifier: main.identifier, codeHash: helper.codeHash)
        let app = ExternalSavedRule(kind: .application, target: "Chat", applicationIdentifier: main.identifier)
        let ip = ExternalSavedRule(target: "203.0.113.0/24", routing: .init(.direct))
        var list = SplitList(rules: [ip, app])
        try list.setLocked(true, ruleID: app.id, way: .only)
        func snapshot(_ family: [ID]) throws -> DisconnectedFilter {
            try DisconnectedFilter(DisconnectedFilter.compile(list, way: .only, masterEnabled: true,
                                                              verifiedFamilies: [app.id: family]))
        }
        XCTAssertThrowsError(try snapshot([helper]))
        let filter = try snapshot([main, helper])
        XCTAssertTrue(filter.needsSource)
        XCTAssertTrue(filter.blocks(.ipv6, source: helper))
        XCTAssertTrue(filter.blocks(.ipv6, source: main))
        XCTAssertTrue(filter.blocks(.ipv6, source: nil))
        XCTAssertTrue(filter.blocks(.ipv6, source: changed))
        XCTAssertFalse(filter.blocks(.ipv6, source: other))
        XCTAssertFalse(filter.blocks(.ipv4(0xcb007107), source: main))
        list.rules.swapAt(0, 1)
        XCTAssertTrue(try snapshot([main, helper]).blocks(.ipv4(0xcb007107), source: main))
        list.rules[0].routing = .init(.direct)
        list.rules[1].routing = .init(.vpn)
        try list.setLocked(true, ruleID: ip.id, way: .only)
        let inverse = try snapshot([main, helper])
        XCTAssertFalse(inverse.blocks(.ipv4(0xcb007107), source: main))
        XCTAssertTrue(inverse.blocks(.ipv4(0xcb007107), source: changed))
        XCTAssertTrue(inverse.blocks(.ipv4(0xcb007107), source: other))
    }
    #if os(macOS)
    func testInvalidAuditTokensAreNeverIdentities() {
        XCTAssertNil(DisconnectedFilter.Identity.verified(nil))
        XCTAssertNil(DisconnectedFilter.Identity.verified(Data([1])))
    }
    #endif
}
