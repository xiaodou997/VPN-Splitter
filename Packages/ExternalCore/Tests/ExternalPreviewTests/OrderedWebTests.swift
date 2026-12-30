// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import Foundation
import PolicyCore
import ProviderConfiguration
import XCTest
@testable import ExternalPreview

private final class WebSocketFixture: NameListening, @unchecked Sendable {
    let port: UInt16 = 50222
    private let lock = NSLock()
    private var reply: NameServices.Reply?
    var works: Bool { lock.withLock { reply != nil } }
    func close() { lock.withLock { reply = nil } }
    var services: NameServices {
        .init(ask: { _, _ in .init() }, forward: { query, _ in
            query.answer(.init(ipv4: [.init(rawValue: 0x02030405)]))
        }, listen: { [self] send in
            lock.withLock { reply = send }
            return self
        })
    }
    func ask(_ question: NameQuery) async -> Data? {
        let send = lock.withLock { reply }
        return await send?(question)
    }
}

@MainActor final class OrderedWebTests: XCTestCase {
    private let site = ExternalSavedRule(kind: .domainSuffix, target: "example.org")
    private var vpn: ExternalSavedRule {
        var row = ApplicationFixture.rule
        row.routing = .init(.vpn)
        return row
    }

    func testDNSAcknowledgementAndCleanupWithoutGlobalWebsiteRoutes() async throws {
        for scoped in [false, true] {
            let f = ApplicationFixture(); defer { f.cleanup() }
            f.network.tunnelIndex = 42
            f.network.needsService = scoped
            let split = f.make(), socket = WebSocketFixture()
            split.webServices = socket.services
            try await f.authorize(split)
            split.webTrial = true
            let list = ApplicationFixture.saved([site, vpn])
            split.start(list) { try ApplicationSelection(list) }
            try await f.wait(split, .running)
            XCTAssertEqual(f.network.asking?.names, [site.target])
            XCTAssertEqual(f.port.web?.revision, 0)
            let outside = try XCTUnwrap(NameQuery(ManagedDNSMessage.question("unrelated.org", .ipv4, id: 4)))
            let refused = await socket.ask(outside)
            XCTAssertEqual(refused, outside.refusal)
            for host in ["video.example.org", "shared.example.org"] {
                let q = try XCTUnwrap(NameQuery(ManagedDNSMessage.question(host, .ipv4, id: 5)))
                let answer = await socket.ask(q)
                XCTAssertEqual(answer, q.answer(.init(ipv4: [.init(rawValue: 0x02030405)])))
                let snapshot = try XCTUnwrap(f.port.web)
                XCTAssertTrue(snapshot.entries.contains { $0.key == OrderedRules.names(host)?.first })
                XCTAssertFalse(String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains(host))
            }
            XCTAssertEqual(f.port.web?.entries.count, 2)
            XCTAssertEqual(split.webQueries, 2)
            XCTAssertTrue(f.network.sites.isEmpty)
            XCTAssertFalse(f.network.messages.contains("sites"))
            split.stop()
            try await f.wait(split, .idle)
            XCTAssertFalse(socket.works)
            XCTAssertNil(f.network.asking)
            XCTAssertNil(split.webCounts)
            XCTAssertTrue(f.routes.isClean)
        }
    }

    func testExactNameUsesResolverAndWaitsForSecondReplyWithoutRegisteringDNS() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let exact = ExternalSavedRule(kind: .domain, target: "video.example.org")
        let selected = try ApplicationSelection(ApplicationFixture.saved([exact, vpn]))
        let trial = try XCTUnwrap(OrderedWebSession(selected, tunnel: 42, resolve: { name in
            guard name == "video.example.org" else { throw ApplicationSplitFailure.web }
            return [try IPv4Address("2.3.4.5")]
        }))
        trial.acknowledge(trial.snapshot)
        try await trial.start(f.routes, baseline: ApplicationFixture.path())
        for _ in 0..<80 where trial.snapshot.entries.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
            try await trial.tick(f.routes)
        }
        XCTAssertEqual(trial.snapshot.entries.first?.key, OrderedRules.names(exact.target)?.first)
        XCTAssertFalse(trial.ready)
        trial.acknowledge(trial.snapshot)
        XCTAssertTrue(trial.ready)
        XCTAssertTrue(f.network.messages.isEmpty)
        try await trial.stop(f.routes)
        XCTAssertTrue(trial.snapshot.entries.isEmpty)
    }

    func testOldExtensionCannotRegisterDNS() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        f.network.tunnelIndex = 42
        let split = f.make(), socket = WebSocketFixture()
        try await f.authorize(split)
        f.port.oldWebReply = true
        split.webTrial = true
        split.webServices = socket.services
        let list = ApplicationFixture.saved([site, vpn])
        split.start(list) { try ApplicationSelection(list) }
        try await f.wait(split, .idle)
        XCTAssertTrue(split.failed)
        XCTAssertNil(f.port.owner)
        XCTAssertFalse(socket.works)
        XCTAssertFalse(f.network.messages.contains("names"))
    }

    func testLimitExpiryAndOptInScope() throws {
        func selection(_ rows: [ExternalSavedRule], dual: Bool = false) throws -> ApplicationSelection {
            try ApplicationSelection(ApplicationFixture.saved(rows), dual: dual)
        }
        XCTAssertNil(try OrderedWebSession(selection([site, ApplicationFixture.rule]), tunnel: 42))
        XCTAssertThrowsError(try OrderedWebSession(selection([site, vpn], dual: true), tunnel: 42))
        XCTAssertThrowsError(try OrderedWebSession(selection([site, vpn]), tunnel: nil))
        let trial = try XCTUnwrap(OrderedWebSession(selection([site, vpn]), tunnel: 42))
        let ip = try IPv4Address("2.3.4.5")
        trial.remember("unrelated.org", [ip], now: 1)
        trial.remember("private.example.org", [try IPv4Address("10.0.0.1")], now: 1)
        XCTAssertTrue(trial.snapshot.entries.isEmpty)
        for i in 1...300 { trial.remember("n\(i).example.org", [ip], now: 1) }
        XCTAssertEqual(trial.snapshot.entries.count, WebCandidates.limit)
        trial.remember("new.example.org", [ip], now: 61)
        XCTAssertEqual(trial.snapshot.entries.count, 1)
        XCTAssertEqual(trial.snapshot.entries.first?.until, 121)
    }

    func testReviewNeverChangesOrderOrRecommendsRemovingAnException() async throws {
        XCTAssertTrue([site, vpn].canReviewDefaultApp(vpn))
        XCTAssertFalse([vpn, site].canReviewDefaultApp(vpn))
        XCTAssertFalse([vpn, ApplicationFixture.region].canReviewDefaultApp(vpn))
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add([site, vpn])
        try await house.saved()
        let original = p.rules
        XCTAssertFalse(p.tryWeb)
        XCTAssertEqual(p.status(vpn).text, "与默认走法相同")
        p.tryWeb = true
        p.tryIPv6 = true
        XCTAssertFalse(p.tryIPv6)
        XCTAssertTrue(p.webApplies)
        p.tryWeb = false
        p.tryIPv6 = true
        p.tryWeb = true
        XCTAssertFalse(p.tryWeb)
        XCTAssertEqual(p.rules, original)
        XCTAssertNil(p.current)
    }
}
#endif
