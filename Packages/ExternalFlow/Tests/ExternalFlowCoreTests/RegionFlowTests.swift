// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalFlowCore
import ExternalCore
@testable import ExternalFlowProvider
import ExternalFlowWire
import Foundation
import Network
import PolicyCore
import XCTest

/// Countries and regions in the proxy (ADR-RULE-GEO-01). In the small table 1.x is CN, 2.x is JP
/// and everything else belongs to US; IPv6 2400::/8 is CN.
final class RegionFlowTests: XCTestCase {
    private let id = UUID()
    private func table() throws -> RegionTable {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data("VSREGN01".utf8)
        for number in [UInt32(202_612), 3, 4, 3] { data += le(number) }
        data += Data("CNJPUS".utf8)
        for start in [UInt64(0), 0x2400_0000_0000_0000, 0x2500_0000_0000_0000] { data += le(start) }
        for start in [UInt32(0), 0x0100_0000, 0x0200_0000, 0x0300_0000] { data += le(start) }
        return try RegionTable(data + Data([2, 0, 2, 2, 0, 1, 2]))
    }
    private var app: ApplicationFlowPlan.Identity { .init(identifier: "example.Browser", code: Data(repeating: 2, count: 20)) }
    private func to(_ host: String, _ port: NWEndpoint.Port = 443) -> NWEndpoint { .hostPort(host: .init(host), port: port) }

    func testGeoSiteOnForeignCDNAndSameIPKeepsOneIndex() throws {
        let group = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
        let deny = ExternalSavedRule(kind: .domain, target: "private.bilibili.com", routing: .init(.vpn))
        let order = try OrderedRules.encode([deny, group], way: .except, owners: [])
        let plan = ApplicationFlowPlan(applications: [], regions: [], interfaceIndex: 7, order: order)
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        let address = to("2.3.4.5")
        var hits: [Int] = []
        func way(_ name: String?) throws -> RegionRelay.Way {
            let flow = try XCTUnwrap(relay.flow(address, hostname: name, source: .unselected,
                                                bound: false, own: false, identified: true))
            return flow.way(address, paths: nil, ipv6: nil, matched: { hits.append($0) })
        }
        XCTAssertEqual(try way("private.bilibili.com"), .system)
        XCTAssertEqual(try way("www.bilibili.com"), .selected)
        XCTAssertEqual(try way("upos-sz-mirrorcosov.bilivideo.com"), .selected)
        XCTAssertEqual(try way("upos-hz-mirrorakam.akamaized.net"), .selected)
        XCTAssertEqual(try way("other.akamaized.net"), .system)
        XCTAssertEqual(try way("other.upos-hz-mirrorakam.akamaized.net"), .system)
        XCTAssertEqual(try way("notbilivideo.com"), .system)
        XCTAssertEqual(try way(nil), .system)
        XCTAssertEqual(hits, [0, 1, 1, 1])
    }

    func testDirectWildcardInMixedPlanNeedsAHostnameWhenIPDoesNotDecide() throws {
        let site = ExternalSavedRule(kind: .domainSuffix, target: "example.com")
        let region = ExternalSavedRule(kind: .region, target: "CN")
        let viaVPN = ExternalSavedRule(kind: .application, target: "Browser", applicationIdentifier: app.identifier,
                                       routing: .init(.vpn))
        let order = try OrderedRules.encode([site, region, viaVPN], way: .except, owners: [app.identifier])
        let plan = ApplicationFlowPlan(applications: [app], regions: ["CN"], interfaceIndex: 7, order: order)
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        var hits: [Int] = []
        var observations: [(String?, Int?, Bool)] = []
        func way(_ name: String?, _ host: String = "2.3.4.5") throws -> RegionRelay.Way {
            let dest = to(host)
            let flow = try XCTUnwrap(relay.flow(dest, hostname: name, source: .unselected,
                                                bound: false, own: false, identified: true))
            return flow.way(dest, paths: nil, ipv6: nil, matched: { hits.append($0) },
                            observe: { observations.append(($0, $1, $2)) })
        }
        XCTAssertEqual(try way("video.example.com"), .selected)
        XCTAssertEqual(try way(nil), .system)
        XCTAssertEqual(try way(""), .system)
        XCTAssertEqual(try way("2.3.4.5"), .system)
        XCTAssertEqual(try way("video.badexample.com"), .system)
        // Both possible matches agree on DIRECT, but the winning row is unknown.
        XCTAssertEqual(try way(nil, "1.2.3.4"), .selected)
        XCTAssertEqual(hits, [0])
        XCTAssertEqual(observations.map { $0.0 }, ["JP", "JP", "JP", "JP", "JP", "CN"])
        XCTAssertEqual(observations.map { $0.1 }, [0, nil, nil, nil, nil, nil])
        XCTAssertEqual(observations.map { $0.2 }, [false, true, true, true, false, true])
    }

    func testFirstTargetCountsBothPathsOnlyWhenRankIsKnown() throws {
        let domain = ExternalSavedRule(kind: .domainSuffix, target: "example.com", routing: .init(.vpn))
        let appRow = RuleApplication(name: "Browser", identifier: app.identifier).rule(UUID())
        let data = try OrderedRules.encode([domain, appRow], way: .except, owners: [app.identifier])
        let plan = ApplicationFlowPlan(applications: [app], interfaceIndex: 7, order: data)
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        let dest = to("1.2.3.4")
        let source = try plan.sourceIndex().match(identifier: app.identifier, code: app.sources[0].code)
        let counts = ProbeCounters()
        counts.recordRulesLoaded(1, slots: plan.slotCount, orderedRows: 2)
        for name: String? in ["www.example.com", "elsewhere.com", nil] {
            let flow = try XCTUnwrap(relay.flow(dest, hostname: name, source: source, bound: false, own: false, identified: true))
            _ = flow.way(dest, paths: nil, ipv6: nil, matched: counts.matchedRow)
            _ = flow.way(to("1.2.3.5"), paths: nil, ipv6: nil)
        }
        counts.matchedRow(2)
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        let reply = try JSONDecoder().decode(ApplicationFlowReply.self, from: JSONEncoder().encode(counts.reply(request)))
        XCTAssertEqual(reply.orderedHits, [1, 1])
        XCTAssertNoThrow(try reply.verified(for: request, plan: plan))
        for bad in [[-1], [], [10_000_000, 1], Array(repeating: 0, count: 257)] {
            let wrong = ApplicationFlowReply(request: request, report: reply.report, sourceHits: reply.sourceHits,
                                             respondingFlows: reply.respondingFlows, orderedHits: bad)
            XCTAssertThrowsError(try wrong.verified(for: request, plan: plan))
        }
    }

    func testTheFirstMatchingRowWinsAcrossAllTypesInTheProvider() throws {
        let application = ExternalSavedRule(kind: .application, target: "Browser", applicationIdentifier: app.identifier)
        let domain = ExternalSavedRule(kind: .domainSuffix, target: "example.com", routing: .init(.vpn))
        let ip = ExternalSavedRule(target: "1.2.3.4/32", routing: .init(.vpn))
        let region = ExternalSavedRule(kind: .region, target: "CN")
        let dest = to("1.2.3.4")
        func selected(_ rows: [ExternalSavedRule], identified: Bool = true) throws -> RegionRelay.Way {
            let order = try OrderedRules.encode(rows, way: .except, owners: [app.identifier])
            let plan = ApplicationFlowPlan(applications: [app], regions: ["CN"], interfaceIndex: 7, order: order)
            let source = try plan.sourceIndex().match(identifier: identified ? app.identifier : "other.app", code: app.sources[0].code)
            let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
            let flow = try XCTUnwrap(relay.flow(dest, hostname: "api.example.com", source: source, bound: false, own: false, identified: true))
            return flow.way(dest, paths: nil, ipv6: nil)
        }
        XCTAssertEqual(try selected([domain, application, region, ip]), .system)
        XCTAssertEqual(try selected([application, domain, ip, region]), .selected)
        XCTAssertEqual(try selected([application, domain, ip, region], identified: false), .system)
        XCTAssertEqual(try selected([region, domain, ip, application]), .selected)
        XCTAssertEqual(try selected([ip, region, application, domain]), .system)
    }

    func testOrderedProxyNeverLetsAnApplicationOverrideAnEarlierSiteOrIP() throws {
        let browser = RuleApplication(name: "Browser", identifier: app.identifier)
        let row = browser.rule(UUID())
        let domain = ExternalSavedRule(kind: .domainSuffix, target: "example.com", routing: .init(.vpn, application: browser))
        let ip = ExternalSavedRule(target: "9.9.9.9/32", routing: .init(.vpn))
        let home = ExternalSavedRule(kind: .region, target: "CN")
        let data = try OrderedRules.encode([ip, domain, row, home], way: .except, owners: [app.identifier])
        let plan = try ApplicationFlowPlan(applications: [app], regions: ["CN"], interfaceIndex: 7, scoped: true,
                            resolvers: [0x0102_0304], direct: [.init(address: 0x0102_0305, prefix: 32)], order: data).validated()
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        let index = try plan.sourceIndex()
        let first = to("8.8.8.8")
        let known = index.match(identifier: app.identifier, code: app.sources[0].code)
        func flow(_ name: String?, _ source: ApplicationFlowPlan.SourceMatch, _ dest: NWEndpoint) throws -> OrderedRelay.Flow {
            try XCTUnwrap(relay.flow(dest, hostname: name, source: source, bound: false, own: false, identified: true))
        }
        let selected = try flow("WWW.EXAMPLE.COM.", known, first)
        XCTAssertEqual(selected.way(first, paths: nil, ipv6: nil), .system)
        let other = try flow("badexample.com", known, first)
        XCTAssertEqual(other.way(first, paths: nil, ipv6: nil), .selected)
        XCTAssertEqual(other.way(to("9.9.9.9"), paths: nil, ipv6: nil), .system)
        XCTAssertEqual(other.way(to("8.8.4.4"), paths: nil, ipv6: nil), .system)
        XCTAssertEqual(try flow(nil, known, first).way(first, paths: nil, ipv6: nil), .system)
        XCTAssertEqual(try flow("other.example", .unverified, first).way(first, paths: nil, ipv6: nil), .system)
        XCTAssertEqual(try flow(nil, .unselected, to("1.2.3.6")).way(to("1.2.3.6"), paths: nil, ipv6: nil), .selected)
        for dst in [to("1.2.3.4"), to("1.2.3.5"), to("1.2.3.6", 53), to("10.1.2.3")] {
            XCTAssertEqual(try flow(nil, .unselected, dst).way(dst, paths: nil, ipv6: nil), .system)
        }
        XCTAssertNil(relay.flow(first, hostname: nil, source: known, bound: true, own: false, identified: true))
        XCTAssertNil(relay.flow(first, hostname: nil, source: known, bound: false, own: true, identified: true))
        XCTAssertThrowsError(try OrderedRelay(.init(applications: [], interfaceIndex: 7, order: data), table: table))
        XCTAssertThrowsError(try OrderedRelay(.init(applications: [app], interfaceIndex: 7, order: Data([1])), table: table))
        XCTAssertEqual(relay.slot, plan.slotCount - 1)
    }

    func testOrderedThroughAndIPv6AdmissionAreIndependent() throws {
        let host = to("2400::1")
        let rules = [ExternalSavedRule(kind: .region, target: "CN", routing: .init(.direct))]
        let data = try OrderedRules.encode(rules, way: .except, owners: [])
        let plan = ApplicationFlowPlan(applications: [], regions: ["CN"], interfaceIndex: 7, ipv6Tunnel: 42, order: data)
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        let flow = try XCTUnwrap(relay.flow(host, hostname: nil, source: .unselected, bound: false, own: false, identified: true))
        for allowed in [true, false] {
            let grant = try ExternalIPv6Relay(plan, .init(revision: 0, blocks: []), table: table) { _ in allowed }
            var unavailable = false
            XCTAssertTrue(flow.firstPortIs443)
            XCTAssertEqual(flow.way(host, paths: nil, ipv6: grant, unavailableIPv6: { unavailable = true }),
                           allowed ? .selected : .system)
            XCTAssertEqual(unavailable, !allowed)
        }
        let included = try OrderedRules.encode([.init(kind: .region, target: "CN")], way: .only, owners: [])
        let tunnel = try XCTUnwrap(OrderedRelay(.init(applications: [], regions: ["CN"], tunnel: .through, order: included), table: table))
        let other = try XCTUnwrap(tunnel.flow(host, hostname: nil, source: .unselected, bound: false, own: false, identified: true))
        let paths = RelayTunnel.Paths(physical: "en7", tunnel: nil)
        XCTAssertEqual(other.way(host, paths: paths, ipv6: nil), .refuse)
        XCTAssertEqual(other.way(to("1.2.3.4"), paths: paths, ipv6: nil), .selected)
        XCTAssertEqual(other.way(to("8.8.8.8"), paths: paths, ipv6: nil), .system)
    }

    func testDualStackUDPWebsiteDoesNotAuthorizeAnotherEndpoint() throws {
        let site = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
        let data = try OrderedRules.encode([site], way: .except, owners: [])
        let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 7, ipv6Tunnel: 42, order: data)
        let relay = try XCTUnwrap(OrderedRelay(plan, table: table))
        let grant = try ExternalIPv6Relay(plan, .init(revision: 0, blocks: []), table: table) { _ in true }
        for address in ["2400::1", "2.3.4.5"] {
            let first = to(address)
            let flow = try XCTUnwrap(relay.flow(first, hostname: "video.bilivideo.com", source: .unselected,
                                                bound: false, own: false, identified: true))
            XCTAssertTrue(flow.firstPortIs443)
            XCTAssertEqual(flow.way(first, paths: nil, ipv6: grant), .selected)
            XCTAssertEqual(flow.way(to(address, 8443), paths: nil, ipv6: grant), .system)
            XCTAssertEqual(flow.way(to("2400::9"), paths: nil, ipv6: grant), .system)
            let unknown = try XCTUnwrap(relay.flow(to(address, 8443), hostname: nil, source: .unselected,
                                                   bound: false, own: false, identified: true))
            XCTAssertFalse(unknown.firstPortIs443)
            XCTAssertEqual(unknown.way(unknown.first, paths: nil, ipv6: grant), .system)
        }
    }

    func testAPlanTakesRegionsWithOrWithoutApplications() throws {
        for apps in [[], [app]] {
            for plan in [ApplicationFlowPlan(applications: apps, regions: ["CN", "JP"], interfaceIndex: 7, scoped: true, resolvers: [0x0101_0101],
                                             direct: [.init(address: 0x0102_0300, prefix: 24)]),
                         .init(applications: apps, regions: ["CN"], tunnel: .around), .init(applications: apps, regions: ["CN"], tunnel: .through)] {
                var lease = ApplicationFlowLease(session: id, now: .now)
                try lease.accept(ApplicationFlowRequest.read(JSONEncoder().encode(ApplicationFlowRequest(session: id, sequence: 0, plan: plan))), now: .now)
                XCTAssertEqual(lease.plan, plan); XCTAssertEqual(plan.slotCount, apps.count + plan.regions.count)
            }
        }
        // The resolvers count for regions also where no routes are needed.
        XCTAssertNoThrow(try ApplicationFlowPlan(applications: [], regions: ["CN"], interfaceIndex: 7, resolvers: [1]).validated())
        for plan in [ApplicationFlowPlan(applications: [], interfaceIndex: 7), .init(applications: [], tunnel: .through),
                     .init(applications: [], regions: ["CN", "CN"], interfaceIndex: 7), .init(applications: [], regions: ["cn"], interfaceIndex: 7),
                     .init(applications: [], regions: ["CHN"], interfaceIndex: 7), .init(applications: [], regions: ["CN"], interfaceIndex: 0),
                     .init(applications: [app], interfaceIndex: 7, direct: [.init(address: 1, prefix: 32)]),
                     .init(applications: [], regions: ["CN"], interfaceIndex: 7, direct: [.init(address: 1, prefix: 0)]),
                     .init(applications: [], regions: ["CN"], interfaceIndex: 7, direct: .init(repeating: .init(address: 1, prefix: 32), count: 257))] {
            XCTAssertThrowsError(try plan.validated())
        }
        // An extension from before regions takes its plan from another place, and a plan without them is refused here.
        var top = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ApplicationFlowRequest(session: id, sequence: 0,
            plan: .init(applications: [app], interfaceIndex: 7)))) as? [String: Any])
        var old = try XCTUnwrap(top["plan"] as? [String: Any])
        old["regions"] = nil; top["plan"] = old
        XCTAssertThrowsError(try ApplicationFlowRequest.read(JSONSerialization.data(withJSONObject: top)))
        // What the table does not know is an error, never a region without addresses.
        XCTAssertThrowsError(try RegionRelay(.init(applications: [], regions: ["DE"], tunnel: .around), table: table))
        XCTAssertThrowsError(try RegionRelay(.init(applications: [], regions: ["CN"], tunnel: .around), table: { throw ApplicationFlowError.unavailable }))
        XCTAssertNil(try RegionRelay(.init(applications: [app], tunnel: .around), table: { throw ApplicationFlowError.unavailable })) // Not even read.
    }

    func testExternalIPv6UsesRegionsOrPrefixesOnlyForEligiblePaths() throws {
        let plan = try ApplicationFlowPlan(applications: [app], regions: ["CN"], interfaceIndex: 7, ipv6Tunnel: 42).validated()
        let entries = IPv6Destinations(revision: 1, blocks: ["2600:1::/64", "2600:2::1/128"])
        let relay = try ExternalIPv6Relay(plan, entries, table: table) { _ in true }
        func slot(_ host: String, _ port: NWEndpoint.Port = 443) -> Int? { relay.slot(to(host, port), bound: false, own: false) }
        XCTAssertEqual(slot("2400:4321::1"), 1)
        XCTAssertEqual(slot("2600:1::ffff"), 2)
        XCTAssertEqual(slot("2600:2::1"), 2)
        XCTAssertNil(slot("2600:2::2"))
        XCTAssertNil(slot("2600:1:0:1::1"))
        XCTAssertNil(slot("2400::1", 53))
        XCTAssertNil(slot("2400::1", 0))
        XCTAssertNil(slot("1.1.1.1"))
        XCTAssertNil(relay.slot(to("2400::1"), bound: true, own: false))
        XCTAssertNil(relay.slot(to("2400::1"), bound: false, own: true))
        XCTAssertNil(relay.slot(nil, bound: false, own: false))
        let counters = ProbeCounters()
        let blocked = try ExternalIPv6Relay(plan, entries, table: table, unavailable: counters.missedIPv6) { _ in false }
        for host in ["2400::1", "2600:1::42"] { XCTAssertNil(blocked.slot(to(host), bound: false, own: false)) }
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan, ipv6: entries)
        XCTAssertEqual(counters.reply(request).ipv6Unavailable, true)
        XCTAssertNil(counters.reply(.init(session: id, sequence: 1)).ipv6Unavailable)
        for bad in ["::/0", "ff00::/64", "2600:1::1/64", "2600:1::/48", "not-a-site"] {
            XCTAssertThrowsError(try ExternalIPv6Relay(plan, .init(revision: 2, blocks: [bad]), table: table) { _ in true })
        }
    }

    func testIPv6ApplicationVerifiesEveryComponentAndEachNewUDPTarget() throws {
        let helper = ApplicationFlowPlan.Source(identifier: "example.Web", code: Data(repeating: 3, count: 20))
        let browser = ApplicationFlowPlan.Identity(identifier: app.identifier, sources: app.sources + [helper])
        let music = ApplicationFlowPlan.Identity(identifier: "example.Music",
            sources: [.init(identifier: "example.Music", code: helper.code)], delivery: .system)
        let plan = ApplicationFlowPlan(applications: [browser, music], regions: ["CN"], interfaceIndex: 7, ipv6Tunnel: 42)
        let sources = try plan.sourceIndex()
        let entries = IPv6Destinations(revision: 0, blocks: ["2600:1::/64"])
        let blocked = try PolicyCore.IPv6Address("2600::9")
        let relay = try ExternalIPv6Relay(plan, entries, table: table) { $0 != blocked }
        let verified = sources.match(identifier: helper.identifier, code: helper.code)
        let main = sources.match(identifier: app.identifier, code: app.sources[0].code)
        func slot(_ host: String, _ source: ApplicationFlowPlan.SourceMatch, _ port: NWEndpoint.Port = 443) -> Int? {
            relay.slot(to(host, port), bound: false, own: false, source: source)
        }
        XCTAssertEqual(slot("2600::1", main), 0)
        XCTAssertEqual(slot("2600::1", verified), 1)
        XCTAssertEqual(slot("2400::2", verified), 1) // Region and component, one hit.
        XCTAssertEqual(slot("2600:1::2", main), 0)
        for other in [sources.match(identifier: helper.identifier, code: app.sources[0].code),
                      sources.match(identifier: music.identifier, code: helper.code),
                      sources.match(identifier: "example.NewHelper", code: helper.code), .unselected] {
            XCTAssertNil(slot("2600::1", other))
            XCTAssertEqual(slot("2400::2", other), 3)
            XCTAssertEqual(slot("2600:1::2", other), 4)
        }
        for host in ["2600::9", "192.0.2.4", "::ffff:192.0.2.4", "::1", "fd00::1", "2001:db8::42", "fe80::1", "ff02::1"] {
            XCTAssertNil(slot(host, verified), host)
        }
        XCTAssertNil(slot("2600::1", verified, 53))
        XCTAssertNil(relay.slot(to("2600::1"), bound: true, own: false, source: verified))
        XCTAssertNil(relay.slot(to("2600::1"), bound: false, own: true, source: verified))
        XCTAssertNil(relay.slot(nil, bound: false, own: false, source: verified))
        XCTAssertEqual(slot("2600::2", verified), 1)
    }

    func testDualStackReportsOnlyVerifiedApplicationHitsAndRejectsOldReplies() throws {
        XCTAssertEqual(ApplicationFlowRequest.ipv6Preference, "VPNSplitterApplicationsDualV2")
        let music = ApplicationFlowPlan.Identity(identifier: "example.Music",
            sources: [.init(identifier: "example.Music", code: app.sources[0].code)], delivery: .system)
        let plan = ApplicationFlowPlan(applications: [app, music], interfaceIndex: 7, ipv6Tunnel: 42)
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan, ipv6: .init(revision: 0, blocks: []))
        let counters = ProbeCounters()
        counters.recordRulesLoaded(2, slots: plan.slotCount, dualSources: plan.sourceCount)
        let evaluation = try ExternalFlowPolicy(rulesWire: plan.rules).evaluateWithDiagnostics(
            .init(sourceAppSigningIdentifier: app.identifier, remoteHostname: nil, destinationIPv4: nil))
        counters.record(.tcp, source: app.identifier, hasHostname: false, evaluation: evaluation, slot: 0)
        counters.record(.udp, source: app.identifier, hasHostname: false, evaluation: evaluation, slot: 0, ipv6: true)
        counters.record(.tcp, source: music.identifier, hasHostname: false, slot: 1, ipv6: true)
        counters.record(.tcp, source: app.identifier, hasHostname: false, unverified: true, ipv6: true)
        let reply = try JSONDecoder().decode(ApplicationFlowReply.self, from: JSONEncoder().encode(counters.reply(request)))
        XCTAssertEqual(reply.sourceHits, [2, 1, 0])
        XCTAssertEqual(reply.ipv6ApplicationHits, [1, 0])
        XCTAssertEqual(reply.unverifiedSources, 1)
        XCTAssertNoThrow(try reply.verified(for: request, plan: plan))
        let invalid: [[Int]?] = [nil, [], [0], [0, 0, 0], [-1, 0], [3, 0], [0, 1]]
        for hits in invalid {
            let wrong = ApplicationFlowReply(request: request, report: reply.report, sourceHits: reply.sourceHits,
                                             respondingFlows: reply.respondingFlows, ipv6ApplicationHits: hits)
            XCTAssertThrowsError(try wrong.verified(for: request, plan: plan))
        }
    }

    func testIPv6GrantCannotOutliveOrCrossASession() throws {
        let now = ContinuousClock.now
        let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 7, ipv6Tunnel: 42)
        var lease = ApplicationFlowLease(session: id, now: now)
        let entries = IPv6Destinations(revision: 1, blocks: ["2400:1::/64"])
        let request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan, ipv6: entries)
        let decoded = try ApplicationFlowRequest.read(JSONEncoder().encode(request))
        XCTAssertEqual(decoded.plan?.ipv6Tunnel, 42)
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 0, plan: plan), now: now))
        try lease.accept(decoded, now: now)
        let reply = ApplicationFlowReply(request: request, report: .init(), sourceHits: [0], respondingFlows: [0], ipv6ApplicationHits: [])
        XCTAssertNoThrow(try reply.verified(for: request, plan: plan))
        let changed = IPv6Destinations(revision: 2, blocks: [])
        XCTAssertThrowsError(try reply.verified(for: .init(session: id, sequence: 0, plan: plan, ipv6: changed), plan: plan))
        for invalid in [IPv6Destinations(revision: 1, blocks: []), .init(revision: 0, blocks: []),
                        .init(revision: 2, blocks: ["a", "a"]), .init(revision: 2, blocks: (0...IPv6Destinations.limit).map(String.init))] {
            XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 1, ipv6: invalid), now: now))
            XCTAssertEqual(lease.ipv6, entries)
        }
        XCTAssertThrowsError(try lease.accept(.init(session: UUID(), sequence: 1, ipv6: changed), now: now))
        try lease.accept(.init(session: id, sequence: 1, ipv6: changed), now: now)
        XCTAssertTrue(lease.ipv6?.blocks.isEmpty == true)
        XCTAssertThrowsError(try lease.accept(.init(session: id, sequence: 2, ipv6: changed), now: now + .seconds(10)))
        var other = ApplicationFlowLease(session: UUID(), now: now)
        XCTAssertNil(other.ipv6)
        XCTAssertThrowsError(try other.accept(decoded, now: now))
        XCTAssertThrowsError(try ApplicationFlowPlan(applications: [], interfaceIndex: 7, ipv6Tunnel: 7).validated())
        XCTAssertThrowsError(try other.accept(.init(session: other.session, sequence: 0, plan: .init(applications: [app], tunnel: .around), ipv6: entries), now: now))
    }

    func testWhatIsLeftAlone() throws {
        let other = try XCTUnwrap(RegionRelay(.init(applications: [app], regions: ["JP", "CN"], interfaceIndex: 7, resolvers: [0x0101_0101],
                                                    direct: [.init(address: 0x0102_0300, prefix: 24), .init(address: 0x0203_0405, prefix: 32)]), table: table))
        // Behind the one part of the application.
        XCTAssertEqual(other.slot(to("1.2.4.1")), 2); XCTAssertEqual(other.slot(to("2.1.1.1")), 1); XCTAssertNil(other.slot(to("9.9.9.9")))
        // The system's DNS, the server of the other VPN, any DNS, and what has no address.
        XCTAssertNil(other.slot(to("1.1.1.1"))); XCTAssertNil(other.slot(to("1.2.3.99"))); XCTAssertNil(other.slot(to("2.3.4.5")))
        XCTAssertEqual(other.slot(to("2.3.4.6")), 1); XCTAssertNil(other.slot(to("1.2.4.1", 53))); XCTAssertNil(other.slot(to("1.2.4.1", 0)))
        XCTAssertNil(other.slot(nil)); XCTAssertNil(other.slot(to("example.com")))
        // IPv6 only next to our own tunnel.
        XCTAssertNil(other.slot(to("2400::1")))
        let own = try XCTUnwrap(RegionRelay(.init(applications: [], regions: ["CN"], tunnel: .around), table: table))
        XCTAssertEqual(own.slot(to("2400:1234::1")), 0); XCTAssertNil(own.slot(to("2500::1")))

        // This app and this process.
        func token(_ process: pid_t) -> Data { (0..<8).reduce(into: Data()) { data, i in withUnsafeBytes(of: i == 5 ? process : 0) { data += Data($0) } } }
        XCTAssertTrue(RegionRelay.isOwn("io.github.xiaodou997.VPNSplitter.FlowProbe", token: nil))
        XCTAssertTrue(RegionRelay.isOwn("", token: token(getpid()))); XCTAssertFalse(RegionRelay.isOwn("", token: token(getpid() + 1)))
        XCTAssertFalse(RegionRelay.isOwn("example.Browser", token: nil)); XCTAssertFalse(RegionRelay.isOwn("example.Browser", token: Data([1])))
    }

    /// The other places that one UDP socket sends to go where they would go without us.
    func testOneSocketWithSeveralPlaces() throws {
        let paths = try RelayTunnel.Paths(physical: "en0", tunnel: nil, outside: [.init("192.168.1.0/24"), .init("1.9.9.9/32")], listed: [.init("9.9.9.0/24")])
        func way(_ host: String, _ tunnel: ApplicationFlowPlan.Tunnel?, _ paths: RelayTunnel.Paths?, _ port: NWEndpoint.Port = 443) throws -> RegionRelay.Way {
            let plan = tunnel.map { ApplicationFlowPlan(applications: [], regions: ["CN"], tunnel: $0) } ?? .init(applications: [], regions: ["CN"], interfaceIndex: 7)
            return try XCTUnwrap(RegionRelay(plan, table: table)).way(to(host, port), paths)
        }
        // Next to another VPN the system knows the rest.
        XCTAssertEqual(try way("1.2.3.4", nil, nil), .selected); XCTAssertEqual(try way("8.8.8.8", nil, nil), .system)
        XCTAssertEqual(try way("1.2.3.4", nil, nil, 53), .system)
        // Out of our tunnel, and everything else into it. The local network and the server never go in.
        XCTAssertEqual(try way("1.2.3.4", .around, paths), .selected); XCTAssertEqual(try way("8.8.8.8", .around, paths), .tunnel)
        XCTAssertEqual(try way("192.168.1.5", .around, paths), .physical); XCTAssertEqual(try way("9.9.9.9", .around, paths), .selected)
        XCTAssertEqual(try way("2400::1", .around, paths), .selected); XCTAssertEqual(try way("2500::1", .around, paths), .tunnel)
        // Into our tunnel, and everything else out of it. What the list names never leaves by accident.
        XCTAssertEqual(try way("1.2.3.4", .through, paths), .selected); XCTAssertEqual(try way("8.8.8.8", .through, paths), .physical)
        XCTAssertEqual(try way("1.9.9.9", .through, paths), .physical); XCTAssertEqual(try way("9.9.9.9", .through, paths), .selected)
        XCTAssertEqual(try way("2400::1", .through, paths), .refuse); XCTAssertEqual(try way("2500::1", .through, paths), .physical)
        for tunnel in [ApplicationFlowPlan.Tunnel.around, .through] { XCTAssertEqual(try way("1.2.3.4", tunnel, nil), .refuse) }
    }

    /// An address without a direct route ends the connection of a selected application, and
    /// leaves one to a region on the VPN.
    func testARegionGoesOnWithoutADirectRoute() async throws {
        let routes = ApplicationRouteQueue(), refused = to("9.9.9.9"), given = to("9.9.9.10")
        _ = try routes.advance(granted: [])
        async let first = routes.gives(refused, flow: UUID(), region: true)
        async let second = routes.gives(given, flow: UUID(), region: true)
        var batch: [UInt32] = []
        while batch.count < 2 { batch += try routes.advance(granted: batch).requested; try await Task.sleep(for: .milliseconds(10)); if batch.count == 1 { continue } }
        _ = try? routes.advance(granted: batch.filter { $0 != 0x0909_0909 }, refused: [0x0909_0909])
        let answers = try await (first, second)
        XCTAssertFalse(answers.0); XCTAssertTrue(answers.1)
        do { _ = try await routes.gives(refused, flow: UUID(), region: false); XCTFail("An application asked for the direct path alone.") }
        catch is ApplicationRouteQueue.Refused {}
        // No answer in time.
        let late = try await ApplicationRouteQueue().gives(given, flow: UUID(), region: true)
        XCTAssertFalse(late)
    }

    func testCountsOfRegionsAreBehindThoseOfTheApplications() throws {
        let plan = ApplicationFlowPlan(applications: [app], regions: ["CN", "JP"], interfaceIndex: 7)
        let counters = ProbeCounters(), request = ApplicationFlowRequest(session: id, sequence: 0, plan: plan)
        counters.recordRulesLoaded(1, slots: plan.slotCount)
        // A program without any identity, one of them answered.
        for (flow, answers) in [(UUID(), true), (UUID(), false)] {
            counters.record(.tcp, source: nil, hasHostname: false, region: 1)
            counters.recordRelayStarted(id: flow)
            if answers { counters.responseHandler(slot: 1, id: flow)?(.now) }
            counters.recordRelayEnded(.completed, id: flow)
        }
        let reply = counters.reply(request)
        XCTAssertEqual(reply.sourceHits, [0, 2, 0]); XCTAssertEqual(reply.respondingFlows, [0, 1, 0])
        XCTAssertNoThrow(try reply.verified(for: request, plan: plan))
        // Never more than there were connections.
        for hits in [[0, 3, 0], [0, 2], [1, 2, 0]] {
            let wrong = ApplicationFlowReply(request: request, report: counters.snapshot(), sourceHits: hits, respondingFlows: hits.map { _ in 0 })
            XCTAssertThrowsError(try wrong.verified(for: request, plan: plan))
        }
        let wrong = ApplicationFlowReply(request: request, report: counters.snapshot(), sourceHits: [0, 1, 1], respondingFlows: [0, 0, 2])
        XCTAssertThrowsError(try wrong.verified(for: request, plan: plan))
        // A connection that went on through the VPN says nothing about the direct path.
        for _ in 0..<10 {
            let flow = UUID()
            counters.recordRelayStarted(id: flow); counters.aside(flow); counters.recordRelayEnded(.failed, id: flow)
        }
        XCTAssertFalse(counters.pathQuestion())
    }
}
#endif
