// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import PolicyCore
import ProviderConfiguration
import XCTest
@testable import ExternalPreview

/// The network side of a split with wildcards, without any network.
private final class FakeNames: @unchecked Sendable {
    final class Listener: NameListening, @unchecked Sendable {
        let port: UInt16 = 50_000
        private let lock = NSLock()
        private var open = true
        var works: Bool { lock.withLock { open } }
        func close() { lock.withLock { open = false } }
    }
    private let lock = NSLock()
    private var table: [String: [String]] = [:]
    private var reply: NameServices.Reply?
    private var servers: Set<NameServer> = []
    private var refuses = false
    let listener = Listener()
    func set(_ name: String, _ addresses: [String]) { lock.withLock { table[name] = addresses } }
    func refuse() { lock.withLock { refuses = true } }
    var own: Set<NameServer> { lock.withLock { servers } }

    var services: NameServices {
        .init(ask: { [self] name, own in
            lock.withLock {
                servers.insert(own)
                guard let found = table[name] else { return .init() }
                return .init(ipv4: Set(found.compactMap { try? IPv4Address($0) }), ipv6: Set(found.compactMap { try? IPv6Address($0) }))
            }
        }, forward: { _, _ in nil }, listen: { [self] reply in
            try lock.withLock { if refuses { throw ApplicationSplitFailure.names }; self.reply = reply; return listener }
        })
    }
    /// What a program gets, as text. Nil: it may try again.
    func ask(_ name: String, _ family: ManagedDNSMessage.Family = .ipv4) async -> [String]? {
        guard let reply = lock.withLock({ self.reply }), let query = NameQuery(ManagedDNSMessage.question(name, family, id: 7)) else { return nil }
        guard case .addresses(let found) = ManagedDNSMessage.reply(await reply(query), to: name, family, id: 7) else { return nil }
        return found.ipv4.sorted().map(\.description) + found.ipv6.sorted().map(\.description)
    }
}

final class WildcardSplitTests: XCTestCase {
    @MainActor private final class Fixture {
        let network = FakeNetwork(), names = FakeNames(), resolver = FakeResolver()
        lazy var routes = RouteSession(network.environment)
        lazy var sites = SiteSplit(routes: routes, changes: nil, pace: .milliseconds(5), clock: { 1 }, names: names.services,
                                   resolve: { [resolver] in try resolver.answer($0) })
        func start(_ rules: [ExternalSavedRule] = [WildcardSplitTests.wild]) {
            let document = ApplicationFixture.saved(rules)
            sites.start(document) { try SiteSelection(document) }
        }
        func wait(_ phase: SiteSplit.Phase) async throws {
            for _ in 0..<900 where sites.phase != phase { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(sites.phase, phase, sites.feedback ?? "")
        }
    }
    static let wild = ExternalSavedRule(kind: .domainSuffix, target: "example.com")

    @MainActor func testDualStackWildcardWaitsForTheGenerationAndCleansBothFamilies() async throws {
        let f = Fixture()
        let table = f.routes.ipv6
        table.enabled = true
        try table.begin([Self.wild])
        let generation = try XCTUnwrap(table.generation)
        f.names.set("www.example.com", ["9.9.9.9", "2400:1::2", "fe80::5"])
        f.start()
        try await f.wait(.running)
        let query = Task { await f.names.ask("www.example.com", .ipv6) }
        for _ in 0..<200 where table.snapshot.blocks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(table.snapshot.blocks, ["2400:1::2/128"])
        XCTAssertTrue(f.network.sites.isEmpty)
        XCTAssertFalse(table.ready)
        table.acknowledge(table.snapshot, generation: generation)
        let delivered = await query.value
        XCTAssertEqual(delivered, ["2400:1::2"])
        XCTAssertEqual(f.network.sites.map(\.shortText), ["9.9.9.9"])
        let four = await f.names.ask("www.example.com")
        XCTAssertEqual(four, ["9.9.9.9"])
        f.sites.stop()
        try await f.wait(.idle)
        table.clear()
        XCTAssertFalse(f.network.marker)
        XCTAssertFalse(f.names.listener.works)
        XCTAssertNil(f.network.asking)
        XCTAssertTrue(table.snapshot.blocks.isEmpty)
    }

    @MainActor func testTheRouteComesBeforeTheAnswer() async throws {
        let f = Fixture()
        f.names.set("www.example.com", ["9.9.9.9", "2001:db8::1"])
        f.start(); try await f.wait(.running)
        XCTAssertEqual(f.network.asking?.names, ["example.com"]); XCTAssertEqual(f.network.asking?.port, 50_000)
        XCTAssertTrue(f.network.sites.isEmpty); XCTAssertFalse(f.network.marker)
        let given = await f.names.ask("www.example.com"), six = await f.names.ask("www.example.com", .ipv6)
        XCTAssertEqual(given, ["9.9.9.9"]); XCTAssertEqual(six, []) // Otherwise it could go around the list.
        XCTAssertEqual(f.network.sites.map(\.shortText), ["9.9.9.9"]); XCTAssertEqual(f.sites.choice.wildNames, ["example.com": 1])
        XCTAssertEqual(f.names.own, [.init("127.0.0.1", port: 50_000)])
        // The same again changes nothing. A name nobody knows may be asked for again.
        let count = f.network.messages.filter { $0 == "sites" }.count
        let again = await f.names.ask("www.example.com"), unknown = await f.names.ask("new.example.com"), other = await f.names.ask("example.org")
        XCTAssertEqual(again, ["9.9.9.9"]); XCTAssertNil(unknown); XCTAssertNil(other)
        XCTAssertEqual(f.network.messages.filter { $0 == "sites" }.count, count)
        f.sites.stop(); try await f.wait(.idle)
        XCTAssertFalse(f.names.listener.works); XCTAssertNil(f.network.asking); XCTAssertFalse(f.network.marker); XCTAssertFalse(f.sites.failed)
    }

    @MainActor func testManyNamesAtOnceShareTheChanges() async throws {
        let f = Fixture()
        for n in 0..<40 { f.names.set("n\(n).example.com", ["9.9.8.\(n)"]) }
        f.start(); try await f.wait(.running)
        let names = f.names
        let answers = await withTaskGroup(of: [String]?.self) { group in
            for n in 0..<40 { group.addTask { await names.ask("n\(n).example.com") } }
            var all: [[String]?] = []
            for await answer in group { all.append(answer) }
            return all
        }
        XCTAssertEqual(Set(answers.compactMap { $0?.first }).count, 40); XCTAssertEqual(f.network.sites.count, 40)
        XCTAssertLessThan(f.network.messages.filter { $0 == "sites" }.count, 20)
        XCTAssertEqual(f.sites.phase, .running)
        f.sites.stop(); try await f.wait(.idle)
    }

    @MainActor func testWhatCannotLeaveDirectlyStillWorksOnTheVPN() async throws {
        let f = Fixture()
        for (name, address) in [("fake", "198.18.0.4"), ("lan", "192.168.50.7"), ("six", "2001:db8::1")] { f.names.set(name + ".example.com", [address]) }
        f.start(); try await f.wait(.running)
        let fake = await f.names.ask("fake.example.com")
        XCTAssertEqual(fake, ["198.18.0.4"]); XCTAssertEqual(f.sites.blocked, ["example.com"])
        let six = await f.names.ask("six.example.com", .ipv6), lan = await f.names.ask("lan.example.com")
        XCTAssertEqual(six, ["2001:db8::1"]); XCTAssertEqual(lan, ["192.168.50.7"]); XCTAssertTrue(f.network.sites.isEmpty)
        // The service refuses the list: told as it is, and the session goes on.
        f.names.set("www.example.com", ["9.9.9.9"]); f.network.refusesSites = true
        let refused = await f.names.ask("www.example.com")
        XCTAssertEqual(refused, ["9.9.9.9"]); XCTAssertEqual(f.sites.phase, .running); XCTAssertEqual(f.sites.blocked, ["example.com"])
        f.network.refusesSites = false
        let works = await f.names.ask("www.example.com")
        XCTAssertEqual(works, ["9.9.9.9"]); XCTAssertEqual(f.network.sites.map(\.shortText), ["9.9.9.9"]); XCTAssertEqual(f.sites.blocked, [])
        f.sites.stop(); try await f.wait(.idle)
        XCTAssertEqual(f.sites.blocked, [])
    }

    @MainActor func testWithoutAnAnsweringPortTheSplitEnds() async throws {
        let f = Fixture()
        f.start(); try await f.wait(.running)
        f.names.listener.close(); try await f.wait(.idle)
        XCTAssertTrue(f.sites.failed); XCTAssertNil(f.network.asking); XCTAssertTrue(SplitSwitch.passing(try XCTUnwrap(f.sites.reason)))
        let g = Fixture()
        g.names.refuse(); g.start(); try await g.wait(.idle)
        XCTAssertTrue(g.sites.failed); XCTAssertFalse(g.network.messages.contains("names")); XCTAssertFalse(g.network.marker)
        // Without wildcards nobody is asked to listen.
        let h = Fixture()
        h.names.refuse(); h.start([.init(target: "8.8.8.0/24")]); try await h.wait(.running)
        XCTAssertNil(h.network.asking)
        h.sites.stop(); try await h.wait(.idle)
    }

    @MainActor func testTheOtherPartGoesOnWithoutTheNames() async throws {
        let f = Fixture()
        f.names.set("www.example.com", ["9.9.9.9"])
        try await f.routes.join(.applications)
        try await f.routes.change(add: [RouteSession.anchor], release: [])
        f.start(); try await f.wait(.running)
        _ = await f.names.ask("www.example.com")
        f.sites.stop(); try await f.wait(.idle)
        XCTAssertNil(f.network.asking); XCTAssertTrue(f.network.sites.isEmpty); XCTAssertEqual(f.network.hosts, [RouteSession.anchor])
        XCTAssertEqual(f.network.messages.suffix(2), ["names", "sites"]) // Answers fit the routes until the end.
        try await f.routes.leave(.applications)
        XCTAssertFalse(f.network.marker)
    }

    /// Real sockets on 127.0.0.1, with the lookup of the app as the program that asks.
    func testTheRealPort() async throws {
        let address = IPv4Address(rawValue: 0xC6336401)
        let listener = try NameListener { query in
            if query.name == "slow.example.com" { try? await Task.sleep(for: .milliseconds(200)) }
            return query.name == "bad.example.com" ? query.failure : query.answer(.init(ipv4: [address]))
        }
        XCTAssertGreaterThanOrEqual(listener.port, 1024); XCTAssertTrue(listener.works)
        let lookup = NameLookup([.init("127.0.0.1", port: listener.port)])
        await withTaskGroup(of: ManagedSiteAddresses?.self) { group in
            for n in 0..<50 { group.addTask { await lookup.addresses(n % 10 == 0 ? "slow.example.com" : "n\(n).example.com", .ipv4) } }
            for await found in group { XCTAssertEqual(found, .init(ipv4: [address])) }
        }
        let bad = await lookup.addresses("bad.example.com", .ipv4)
        XCTAssertNil(bad)
        listener.close(); XCTAssertFalse(listener.works)
        try await Task.sleep(for: .milliseconds(50))
        let gone = await lookup.addresses("n1.example.com", .ipv4)
        XCTAssertNil(gone)
    }
}
#endif
