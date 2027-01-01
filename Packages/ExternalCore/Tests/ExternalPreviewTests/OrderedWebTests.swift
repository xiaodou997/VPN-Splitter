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
            query.answer(.init(ipv4: [.init(rawValue: 0x02030405)], ipv6: [try! IPv6Address("2400::203:405")]))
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

    func testSelectedDNSOriginalExceptionsFallbackAndPersistence() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        f.network.tunnelIndex = 42
        let split = f.make(), socket = WebSocketFixture()
        split.webServices = socket.services
        try await f.authorize(split)
        let group = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
        let exception = ExternalSavedRule(kind: .domain, target: "private.bilivideo.com", routing: .init(.vpn))
        let list = ApplicationFixture.saved([exception, group])
        let plan = try SelectedDNS(list.list, bases: ["bilivideo.com"])
        try split.chooseDNS(plan.bases, for: list.list)
        let local = ManagedSiteAddresses(ipv4: [.init(rawValue: 0x03040506)])
        let ordinary = ManagedSiteAddresses(ipv4: [.init(rawValue: 0x02030405)])
        split.directDNS = { q, _ in
            XCTAssertNotEqual(q.name, "private.bilivideo.com")
            return q.name == "offline.bilivideo.com" ? nil : q.answer(local)
        }
        split.start(list) { try ApplicationSelection(list) }
        try await f.wait(split, .running)
        XCTAssertEqual(split.savedDNS(for: list.list), plan.bases)
        XCTAssertEqual(f.network.asking?.names, ["bilivideo.com"])
        for name in ["video.bilivideo.com", "private.bilivideo.com", "offline.bilivideo.com"] {
            let query = try XCTUnwrap(NameQuery(ManagedDNSMessage.question(name, .ipv4, id: 12)))
            let result = await socket.ask(query)
            XCTAssertEqual(result, query.answer(name.hasPrefix("video.") ? local : ordinary))
        }
        for _ in 0..<100 where split.dnsCounts?.fallback != 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(split.dnsCounts, DNSCounts(local: 1, fallback: 1, original: 1))
        XCTAssertTrue(f.network.sites.isEmpty)
        split.stop()
        try await f.wait(split, .idle)
        XCTAssertNil(f.network.asking)
        XCTAssertNil(split.dnsCounts)
        XCTAssertFalse(socket.works)
        XCTAssertEqual(f.make().savedDNS(for: list.list), plan.bases)
        XCTAssertTrue(split.savedDNS(for: SplitList(rules: list.list.rules)).isEmpty)
        split.start(list) { try ApplicationSelection(list) }
        try await f.wait(split, .running)
        XCTAssertEqual(f.network.asking?.names, ["bilivideo.com"])
        XCTAssertNotNil(split.dnsCounts)
        split.stop()
        try await f.wait(split, .idle)
        XCTAssertTrue(f.routes.isClean)
        try split.chooseDNS([], for: list.list)
        XCTAssertTrue(f.make().savedDNS(for: list.list).isEmpty)
    }

    func testWaitingDNSGetsOneImmediateReceiptThenRearmsTheAddressQueue() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        f.network.tunnelIndex = 42
        f.network.needsService = true
        let split = f.make(), socket = WebSocketFixture()
        split.webServices = socket.services
        try await f.authorize(split)
        var holds = [UInt32?](), revisions = [UInt64?](), references = [Bool]()
        f.port.afterAccept = { request in
            holds.append(request.hold)
            revisions.append(request.webRevision)
            references.append(request.webReference != nil)
            if let hold = request.hold { try await Task.sleep(for: .milliseconds(hold)) }
        }
        let list = ApplicationFixture.saved([site, vpn])
        split.start(list) { try ApplicationSelection(list) }
        try await f.wait(split, .running)
        for _ in 0..<200 where holds.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(holds, [nil, 250])
        let q = try XCTUnwrap(NameQuery(ManagedDNSMessage.question("a.example.org", .ipv4, id: 1)))
        let answer = await socket.ask(q)
        XCTAssertEqual(answer, q.answer(.init(ipv4: [.init(rawValue: 0x02030405)])))
        for _ in 0..<200 where holds.count < 4 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Array(holds.prefix(4)), [nil, 250, nil, 250])
        XCTAssertEqual(Array(revisions.prefix(4)), [0, 0, 1, 1])
        XCTAssertEqual(Array(references.prefix(4)), [false, false, false, true])
        XCTAssertTrue(f.network.sites.isEmpty)
        split.stop()
        try await f.wait(split, .idle)
        XCTAssertTrue(f.routes.isClean)
    }

    func testConfirmedBindingsOnlyCoverTheExactLiveAnswerBeforeRefresh() throws {
        let selection = try ApplicationSelection(ApplicationFixture.saved([site, vpn]), dual: true)
        let web = try XCTUnwrap(OrderedWebSession(selection, tunnel: 42))
        let name = "a.example.org", a = try IPv4Address("2.3.4.5"), b = try IPv4Address("2.3.4.6")
        let six = try IPv6Address("2400::203:405")
        web.acknowledge(web.snapshot)
        XCTAssertNil(web.confirmedReference)
        XCTAssertFalse(web.remember(name, [a, b], now: 1))
        XCTAssertFalse(web.remember(name, [a, b], now: 2))
        web.acknowledge(web.snapshot)
        let confirmed = try XCTUnwrap(web.confirmedReference)
        XCTAssertTrue(web.remember(name, [b, a], now: 3))
        XCTAssertNil(web.confirmedReference) // The refreshed expiry has not been accepted yet.
        web.acknowledge(confirmed)
        XCTAssertNil(web.confirmedReference)
        XCTAssertFalse(web.remember(name, [a, b], now: 4))
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.remember(name, [a], now: 5))
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.remember("other.example.org", [a, b], now: 6))
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.rememberIPv6(name, [six], now: 7))
        web.acknowledge(web.snapshot)
        XCTAssertTrue(web.rememberIPv6(name, [six], now: 8))
        web.acknowledge(web.snapshot.reference, at: .now - .seconds(2))
        XCTAssertFalse(web.rememberIPv6(name, [six], now: 9))
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.rememberIPv6(name, [six], now: 59)) // Only ten seconds remain.
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.rememberIPv6(name, [six], now: 119))
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.rememberIPv6(name, [six, try IPv6Address("::1")], now: 120))
        let many = (1...9).map { IPv4Address(rawValue: 0x02030400 + UInt32($0)) }
        web.remember(name, many, now: 123)
        web.acknowledge(web.snapshot)
        XCTAssertFalse(web.remember(name, many, now: 124))
    }

    func testProviderWithoutReferenceSupportKeepsReceivingFullTables() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        f.network.tunnelIndex = 42
        f.port.supportsWebReferences = false
        let split = f.make(), socket = WebSocketFixture()
        split.webServices = socket.services
        try await f.authorize(split)
        var sent = 0
        f.port.afterAccept = { request in
            XCTAssertNil(request.webReference)
            if request.web?.entries.isEmpty == false { sent += 1 }
        }
        let list = ApplicationFixture.saved([site, vpn])
        split.start(list) { try ApplicationSelection(list) }
        try await f.wait(split, .running)
        let query = try XCTUnwrap(NameQuery(ManagedDNSMessage.question("legacy.example.org", .ipv4, id: 1)))
        let reply = await socket.ask(query)
        XCTAssertNotNil(reply)
        for _ in 0..<200 where sent < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThanOrEqual(sent, 2)
        split.stop()
        try await f.wait(split, .idle)
        XCTAssertTrue(f.routes.isClean)
    }

    func testReferenceInFlightCannotAcknowledgeANewerDNSAnswer() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let socket = WebSocketFixture()
        let selection = try ApplicationSelection(ApplicationFixture.saved([site, vpn]))
        let web = try XCTUnwrap(OrderedWebSession(selection, tunnel: 42, services: socket.services))
        web.acknowledge(web.snapshot)
        try await web.start(f.routes, baseline: ApplicationFixture.path())
        let ip = try IPv4Address("2.3.4.5")
        web.remember("first.example.org", [ip])
        web.acknowledge(web.snapshot)
        let sent = try XCTUnwrap(web.confirmedReference)
        let query = try XCTUnwrap(NameQuery(ManagedDNSMessage.question("second.example.org", .ipv4, id: 6)))
        let pending = Task { await socket.ask(query) }
        for _ in 0..<100 where !web.needsReceipt { try await Task.sleep(for: .milliseconds(2)) }
        web.acknowledge(sent)
        XCTAssertTrue(web.needsReceipt)
        XCTAssertNil(web.confirmedReference)
        web.acknowledge(web.snapshot)
        let answer = await pending.value
        XCTAssertEqual(answer, query.answer(.init(ipv4: [ip])))
        XCTAssertFalse(web.needsReceipt)
        XCTAssertEqual(web.confirmedReference, web.snapshot.reference)
        try await web.stop(f.routes)
        XCTAssertNil(web.confirmedReference)
        XCTAssertTrue(f.routes.isClean)
    }

    func testRepeatedDNSUsesKnownBindingWithoutAcknowledgingNewExpiry() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let socket = WebSocketFixture()
        let selection = try ApplicationSelection(ApplicationFixture.saved([site, vpn]))
        let web = try XCTUnwrap(OrderedWebSession(selection, tunnel: 42, services: socket.services))
        web.acknowledge(web.snapshot)
        try await web.start(f.routes, baseline: ApplicationFixture.path())
        let name = "known.example.org", ip = try IPv4Address("2.3.4.5")
        let now = WebCandidates.now
        web.remember(name, [ip], now: now - min(now, 5))
        web.acknowledge(web.snapshot)
        let previous = web.snapshot
        let q = try XCTUnwrap(NameQuery(ManagedDNSMessage.question(name, .ipv4, id: 7)))
        var answer: Data?
        let task = Task { answer = await socket.ask(q) }
        for _ in 0..<100 where answer == nil && !web.needsReceipt { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(answer, q.answer(.init(ipv4: [ip])))
        XCTAssertFalse(web.needsReceipt)
        XCTAssertGreaterThan(web.snapshot.revision, previous.revision)
        XCTAssertNil(web.confirmedReference)
        XCTAssertEqual(web.queries, 1)
        try await web.stop(f.routes)
        await task.value
    }

    func testOnlyTheRightWebRevisionWakesEachAnswerAndStopReleasesTheRest() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let socket = WebSocketFixture()
        let selection = try ApplicationSelection(ApplicationFixture.saved([site, vpn]))
        let web = try XCTUnwrap(OrderedWebSession(selection, tunnel: 42, services: socket.services))
        web.acknowledge(web.snapshot)
        try await web.start(f.routes, baseline: ApplicationFixture.path())
        func ask(_ label: String) async throws -> Task<Data?, Never> {
            let query = try XCTUnwrap(NameQuery(ManagedDNSMessage.question("\(label).example.org", .ipv4, id: 3)))
            let before = web.snapshot.revision
            let task = Task { await socket.ask(query) }
            for _ in 0..<100 where web.snapshot.revision == before { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertTrue(web.needsReceipt)
            return task
        }
        let first = try await ask("first"), old = web.snapshot
        let second = try await ask("second")
        web.acknowledge(old)
        let reply = await first.value
        XCTAssertNotNil(reply)
        XCTAssertTrue(web.needsReceipt)
        second.cancel()
        _ = await second.value
        XCTAssertFalse(web.needsReceipt)
        let last = try await ask("last")
        try await web.stop(f.routes)
        _ = await last.value
        web.acknowledge(old)
        XCTAssertFalse(web.needsReceipt)
        XCTAssertTrue(web.snapshot.entries.isEmpty)
        XCTAssertFalse(socket.works)
    }

    func testDNSAcknowledgementAndCleanupWithoutGlobalWebsiteRoutes() async throws {
        for scoped in [false, true] {
            let f = ApplicationFixture(); defer { f.cleanup() }
            f.network.tunnelIndex = 42
            f.network.needsService = scoped
            let split = f.make(), socket = WebSocketFixture()
            split.webServices = socket.services
            try await f.authorize(split)
            XCTAssertTrue(split.webRecognition)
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

    func testDualWebQuestionsShareOneLeaseWithoutGrantingAddressRoutes() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        house.base.network.tunnelIndex = 42
        let p = house.product, port = house.base.port, socket = WebSocketFixture()
        p.split.webServices = socket.services
        try p.editor.add([site, vpn])
        try await house.saved()
        p.tryIPv6 = true
        p.turn(.except)
        try await house.until { p.power.state == .on }
        XCTAssertEqual(port.web?.tunnel, 42)
        XCTAssertEqual(port.plan?.ipv6Tunnel, 42)
        XCTAssertEqual(p.split.webCounts?.confirmedIPv6, 0)
        p.webRecognition = false
        p.tryIPv6 = false
        XCTAssertTrue(p.webRecognition && p.tryIPv6)
        let host = "video.example.org"
        let four = try XCTUnwrap(NameQuery(ManagedDNSMessage.question(host, .ipv4, id: 6)))
        let six = try XCTUnwrap(NameQuery(ManagedDNSMessage.question(host, .ipv6, id: 7)))
        async let a = socket.ask(four)
        async let b = socket.ask(six)
        let results = await (a, b)
        let expected = try IPv6Address("2400::203:405")
        XCTAssertEqual(results.0, four.answer(.init(ipv4: [.init(rawValue: 0x02030405)])))
        XCTAssertEqual(results.1, six.answer(.init(ipv6: [expected])))
        let entries = try XCTUnwrap(port.web?.entries)
        XCTAssertEqual(Set(entries.map(\.address)), [.v4(0x02030405), .v6(expected.rawValue)])
        XCTAssertEqual(Set(entries.map(\.key)).count, 1)
        XCTAssertEqual(port.destinations?.blocks, [])
        XCTAssertTrue(house.base.network.sites.isEmpty)
        XCTAssertEqual(port.orderedStarts, 1)
        p.turn(.off)
        try await house.until { p.power.state == .off }
        XCTAssertFalse(socket.works)
        XCTAssertNil(p.split.webCounts)
        XCTAssertNil(house.base.network.asking)
        p.webRecognition = false
        p.turn(.except)
        try await house.until { p.power.state == .on }
        XCTAssertNil(port.web)
        XCTAssertTrue(p.ipv6Active)
        XCTAssertNil(house.base.network.asking)
        p.turn(.off)
        try await house.until { p.power.state == .off }
    }

    func testExactNameDualLookupKeepsBothFamiliesIsolated() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let name = ExternalSavedRule(kind: .domain, target: "video.example.org")
        let selected = try ApplicationSelection(ApplicationFixture.saved([name, vpn]), dual: true)
        let expected = try IPv6Address("2400::9")
        let web = try XCTUnwrap(OrderedWebSession(selected, tunnel: 42,
            resolve: { _ in [try IPv4Address("2.3.4.5")] }, resolve6: { _ in [expected] }))
        web.acknowledge(web.snapshot)
        try await web.start(f.routes, baseline: ApplicationFixture.path())
        for _ in 0..<80 where web.snapshot.entries.count != 2 {
            try await Task.sleep(for: .milliseconds(5))
            try await web.tick(f.routes)
        }
        XCTAssertEqual(Set(web.snapshot.entries.map(\.address)), [.v4(0x02030405), .v6(expected.rawValue)])
        XCTAssertFalse(web.ready)
        web.acknowledge(web.snapshot)
        XCTAssertTrue(web.ready)
        try await web.stop(f.routes)
        XCTAssertTrue(web.snapshot.entries.isEmpty)
    }

    func testOldExtensionCannotRegisterDNS() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        f.network.tunnelIndex = 42
        let split = f.make(), socket = WebSocketFixture()
        try await f.authorize(split)
        f.port.oldWebReply = true
        XCTAssertTrue(split.webRecognition)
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
        let dual = try XCTUnwrap(OrderedWebSession(selection([site, vpn], dual: true), tunnel: 42))
        dual.rememberIPv6("video.example.org", [try IPv6Address("::1"), try IPv6Address("2001:db8::1")])
        XCTAssertTrue(dual.snapshot.entries.isEmpty)
        XCTAssertThrowsError(try OrderedWebSession(selection([site, vpn]), tunnel: nil))
        let trial = try XCTUnwrap(OrderedWebSession(selection([site, vpn]), tunnel: 42))
        let ip = try IPv4Address("2.3.4.5")
        trial.rememberIPv6("video.example.org", [try IPv6Address("2400::1")], now: 1)
        trial.remember("unrelated.org", [ip], now: 1)
        trial.remember("private.example.org", [try IPv4Address("10.0.0.1")], now: 1)
        XCTAssertTrue(trial.snapshot.entries.isEmpty)
        for i in 1...300 { trial.remember("n\(i).example.org", [ip], now: 1) }
        XCTAssertEqual(trial.snapshot.entries.count, WebCandidates.limit)
        trial.remember("new.example.org", [ip], now: 61)
        XCTAssertEqual(trial.snapshot.entries.count, 1)
        XCTAssertEqual(trial.snapshot.entries.first?.until, 121)
    }

    func testFullCandidateTableSharesCapacityBetweenFamilies() throws {
        let selection = try ApplicationSelection(ApplicationFixture.saved([site, vpn]), dual: true)
        let web = try XCTUnwrap(OrderedWebSession(selection, tunnel: 42))
        let ip = try IPv4Address("2.3.4.5"), ip6 = try IPv6Address("2400::9")
        func counts() -> [Int] {
            let four = web.snapshot.entries.count { $0.address == .v4(ip.rawValue) }
            return [four, web.snapshot.entries.count - four]
        }
        for i in 0..<300 { web.remember("v\(i).example.org", [ip], now: 1) }
        XCTAssertEqual(counts(), [256, 0])
        web.rememberIPv6("video.example.org", [ip6], now: 2)
        XCTAssertEqual(counts(), [255, 1])
        for i in 0..<300 { web.rememberIPv6("v\(i).example.org", [ip6], now: 3) }
        XCTAssertEqual(counts(), [128, 128])
        for i in 0..<300 { web.remember("n\(i).example.org", [ip], now: 4) }
        XCTAssertEqual(counts(), [128, 128])
        web.remember("fresh.example.org", [ip], now: 63)
        XCTAssertEqual(counts(), [129, 0])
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
        XCTAssertTrue(p.webRecognition)
        XCTAssertEqual(p.status(vpn).text, "与默认走法相同")
        XCTAssertTrue(p.webApplies)
        p.tryIPv6 = true
        XCTAssertTrue(p.tryIPv6)
        XCTAssertTrue(p.webApplies)
        p.webRecognition = false
        XCTAssertFalse(p.webApplies)
        XCTAssertTrue(p.tryIPv6)
        XCTAssertFalse(house.base.make().webRecognition)
        p.webRecognition = true
        XCTAssertTrue(house.base.make().webRecognition)
        XCTAssertTrue(p.tryIPv6)
        XCTAssertEqual(p.rules, original)
        XCTAssertNil(p.current)
    }
}
#endif
