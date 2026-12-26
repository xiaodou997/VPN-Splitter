// SPDX-License-Identifier: MIT
import XCTest
import PolicyCore
@testable import ExternalCore

/// ADR-EX-RULE-03: which addresses the websites and IP rules of a profile stand for.
final class ExternalSitesTests: XCTestCase {
    private func rule(_ target: String, _ kind: ExternalSavedRuleKind = .domain, enabled: Bool = true) -> ExternalSavedRule {
        .init(kind: kind, target: target, enabled: enabled)
    }
    private func ip(_ text: String) throws -> IPv4Address { try IPv4Address(text) }
    private func problem(_ rules: [ExternalSavedRule]) -> ExternalSites.Problem? {
        do { _ = try ExternalSites(rules); return nil } catch { return error as? ExternalSites.Problem }
    }
    private func network(extra: [ExternalRoute] = [], dns: [String] = ["10.20.0.53"]) throws -> ExternalObservation {
        var routes: Set<ExternalRoute> = try [
            .init(destination: IPv4CIDR("0.0.0.0/0"), gateway: "192.168.50.1", interface: "en7", flags: "UGScg"),
            .init(destination: IPv4CIDR("192.168.50.0/24"), gateway: "link#7", interface: "en7", flags: "UCS"),
            .init(destination: IPv4CIDR("0.0.0.0/1"), gateway: "10.20.0.1", interface: "utun42", flags: "UGSc"),
            .init(destination: IPv4CIDR("128.0.0.0/1"), gateway: "10.20.0.1", interface: "utun42", flags: "UGSc")
        ]
        routes.formUnion(extra)
        return try ExternalObservation(capturedAtUptime: 7, interfaces: [
            .init(name: "en7", isUp: true, isTunnelCandidate: false, addresses: [ip("192.168.50.9")],
                  linkIndex: 7, networks: [IPv4CIDR("192.168.50.0/24")]),
            .init(name: "utun42", isUp: true, isTunnelCandidate: true, addresses: [ip("10.20.0.2")])
        ], physicalPaths: [.init(service: "Physical", interface: "en7", gateway: ip("192.168.50.1"),
                                 networks: [IPv4CIDR("192.168.50.0/24")])],
           routes: routes, observedDNSServers: dns.map { try ip($0) })
    }
    private func choose(_ answers: ExternalSiteAnswers, on observation: ExternalObservation) throws -> ExternalSiteAnswers.Choice {
        try answers.choose { try ExternalPlanner.reviewEach($0, observation: observation, now: 7.1) }
    }

    func testOnlyEnabledAddressRulesAreUsedAndNothingIsDroppedSilently() throws {
        let sites = try ExternalSites([
            rule("8.8.8.8", .ipCIDR), rule("8.8.8.0/24", .ipCIDR), rule("9.9.9.9/32", .ipCIDR), rule("Example.COM"),
            rule("off.example", enabled: false), rule("word", .domainKeyword, enabled: false),
            .init(kind: .application, target: "Chat", applicationIdentifier: "org.example.chat")
        ])
        XCTAssertEqual(sites.blocks.map(\.shortText), ["8.8.8.0/24", "9.9.9.9"]) // The nested address adds nothing.
        XCTAssertEqual(sites.names, ["example.com"])
        XCTAssertEqual(problem([]), ExternalSites.Problem.none)
        XCTAssertEqual(problem([rule("example.com", enabled: false)]), ExternalSites.Problem.none)
        XCTAssertThrowsError(try ExternalSites([rule("example.com"), rule("word", .domainKeyword)]))
        XCTAssertEqual(problem([rule("8.8.0.0/23", .ipCIDR)]), .tooWide("8.8.0.0/23"))
    }

    func testRoomForNamesAndAddresses() throws {
        let names = (0..<33).map { rule("n\($0).example") }
        XCTAssertEqual(problem(names), .tooMany)
        XCTAssertNil(problem(Array(names.prefix(32))))
        let addresses = (0..<64).map { rule("8.8.8.\($0)", .ipCIDR) }
        XCTAssertNil(problem(addresses))
        XCTAssertEqual(problem(addresses + [names[0]]), .tooMany)
    }

    func testAnswersThatCannotLeaveDirectlyNameTheReason() throws {
        var answers = ExternalSiteAnswers(try ExternalSites([rule("a.example")]))
        for (answer, expected) in [([], ExternalSites.Problem.unanswered("a.example")), (["198.18.0.7"], .virtualAddress("a.example")),
                                   (["10.1.2.3"], .privateAddress("a.example"))] as [([String], ExternalSites.Problem)] {
            XCTAssertThrowsError(try answers.record("a.example", answer.map { try ip($0) }, at: 0)) {
                XCTAssertEqual($0 as? ExternalSites.Problem, expected)
            }
        }
        XCTAssertThrowsError(try choose(answers, on: network())) {
            XCTAssertEqual($0 as? ExternalSites.Problem, .unanswered("a.example"))
        }
        // One usable address is enough; the others are left out.
        try answers.record("a.example", [ip("10.1.2.3"), ip("8.8.8.8")], at: 0)
        XCTAssertEqual(try choose(answers, on: network()).routes.map(\.shortText), ["8.8.8.8"])
    }

    func testAnswersRotateWithoutDroppingOpenConnections() throws {
        var answers = ExternalSiteAnswers(try ExternalSites([rule("a.example")]))
        func used() throws -> [String] { try choose(answers, on: network()).routes.map(\.shortText) }
        try answers.record("a.example", [ip("8.8.8.1")], at: 0)
        try answers.record("a.example", [ip("8.8.8.2")], at: 60)
        XCTAssertEqual(try used(), ["8.8.8.1", "8.8.8.2"])
        XCTAssertThrowsError(try answers.record("a.example", [], at: 120)) // A failed lookup changes nothing.
        XCTAssertEqual(try used(), ["8.8.8.1", "8.8.8.2"])
        try answers.record("a.example", [ip("8.8.8.2")], at: 599)
        XCTAssertEqual(try used(), ["8.8.8.1", "8.8.8.2"])
        try answers.record("a.example", [ip("8.8.8.2")], at: 600)
        XCTAssertEqual(try used(), ["8.8.8.2"])
        // Never more than eight per name, the newest first.
        for i in 0..<12 { try answers.record("a.example", [ip("8.8.9.\(i)")], at: 700 + Double(i)) }
        let choice = try choose(answers, on: network())
        XCTAssertEqual(choice.routes.count, ExternalSiteAnswers.perName)
        XCTAssertEqual(choice.addresses["a.example"]?.first, try ip("8.8.9.11"))
        XCTAssertEqual(choice.omitted, 0)
    }

    func testNamesShareTheRoomEvenly() throws {
        let blocks = (0..<32).map { rule("9.9.9.\($0)", .ipCIDR) }, names = (0..<32).map { "n\($0).example" }
        var answers = ExternalSiteAnswers(try ExternalSites(blocks + names.map { rule($0) }))
        for (i, name) in names.enumerated() {
            try answers.record(name, (0..<8).map { try ip("8.8.\(i).\($0)") }, at: 0)
        }
        let choice = try choose(answers, on: network())
        XCTAssertEqual(choice.routes.count, ExternalSites.maximumRoutes)
        XCTAssertEqual(Set(choice.addresses.keys), Set(names))
        XCTAssertTrue(choice.addresses.values.allSatisfy { $0.count == 1 })
        XCTAssertEqual(choice.omitted, 32 * 7)
    }

    func testWrittenAddressesMustWorkButNamesMayLoseSome() throws {
        let foreign = try ExternalRoute(destination: IPv4CIDR("8.8.4.4/32"), gateway: "10.20.0.1", interface: "utun42", flags: "UGHS")
        let direct = try ExternalRoute(destination: IPv4CIDR("7.7.7.7/32"), gateway: "192.168.50.1", interface: "en7", flags: "UGHS")
        let seen = try network(extra: [foreign, direct])
        for (target, reason) in [("8.8.4.4", ExternalError.existingRouteConflict), ("192.168.50.77", .protectedRange), ("10.20.0.53", .protectedRange)] {
            let answers = ExternalSiteAnswers(try ExternalSites([rule(target, .ipCIDR), rule("9.9.9.9", .ipCIDR)]))
            XCTAssertThrowsError(try choose(answers, on: seen)) {
                XCTAssertEqual($0 as? ExternalSites.Problem, .refused(target, reason))
            }
        }
        // A target that already leaves directly works, but it is not ours to add or remove.
        var answers = ExternalSiteAnswers(try ExternalSites([rule("7.7.7.7", .ipCIDR), rule("a.example")]))
        try answers.record("a.example", [ip("8.8.4.4"), ip("8.8.8.8"), ip("7.7.7.7")], at: 0)
        let choice = try choose(answers, on: seen)
        XCTAssertEqual(choice.routes.map(\.shortText), ["8.8.8.8"])
        XCTAssertEqual(choice.direct.map(\.shortText), ["7.7.7.7"])
        XCTAssertEqual(Set(choice.addresses["a.example"] ?? []), [try ip("8.8.8.8"), try ip("7.7.7.7")])
        answers = ExternalSiteAnswers(try ExternalSites([rule("a.example")]))
        try answers.record("a.example", [ip("8.8.4.4")], at: 0)
        XCTAssertThrowsError(try choose(answers, on: seen)) {
            XCTAssertEqual($0 as? ExternalSites.Problem, .refused("a.example", .existingRouteConflict))
        }
    }

    func testAnAnswerInsideAWrittenNetworkNeedsNoRowOfItsOwn() throws {
        var answers = ExternalSiteAnswers(try ExternalSites([rule("8.8.8.0/24", .ipCIDR), rule("a.example"), rule("b.example")]))
        try answers.record("a.example", [ip("8.8.8.8")], at: 0)
        try answers.record("b.example", [ip("9.9.9.9"), ip("8.8.8.8")], at: 0)
        let choice = try choose(answers, on: network())
        XCTAssertEqual(choice.routes.map(\.shortText), ["8.8.8.0/24", "9.9.9.9"])
        XCTAssertEqual(choice.addresses["a.example"], [try ip("8.8.8.8")])
    }

    func testEveryProblemHasItsOwnWords() {
        let problems: [ExternalSites.Problem] = [.none, .tooWide("a"), .tooMany, .unanswered("a"), .virtualAddress("a"),
            .privateAddress("a"), .refused("a", .protectedRange), .refused("a", .existingRouteConflict), .refused("a", .expired)]
        XCTAssertEqual(Set(problems.map(\.message)).count, problems.count)
    }

    func testPathSamplesSkipTheUsersOwnSites() throws {
        XCTAssertEqual(ExternalIPv4PathProbe.samples(outside: [IPv4CIDR]()), [.lower, .upper])
        XCTAssertEqual(ExternalIPv4PathProbe.samples(outside: [try IPv4CIDR("223.5.5.0/24")]), [.lower])
        XCTAssertTrue(ExternalIPv4PathProbe.samples(outside: try [IPv4CIDR("223.5.5.5/32"), IPv4CIDR("1.1.1.1/32")]).isEmpty)
    }

    func testAPlannedSessionSeesTheTableWithoutItsOwnRows() throws {
        let own = try ExternalRoute(destination: IPv4CIDR("8.8.8.8/32"), gateway: "192.168.50.1", interface: "en7", flags: "UGHS2")
        let seen = try network(extra: [own])
        XCTAssertEqual(seen.removing([own]).routes, try network().routes)
        XCTAssertEqual(seen.removing([own]).id, seen.id)
        let preview = try ExternalPlanner.baseline(seen, now: 7.1)
        XCTAssertTrue(preview.proposals.isEmpty)
        XCTAssertEqual(preview.topology.tunnelInterface, "utun42")
        XCTAssertThrowsError(try ExternalPlanner.baseline(seen, now: 60))
    }
}

/// ADR-RULE-WILD-01: names below a wildcard, known only once a program asks.
final class WildcardSitesTests: XCTestCase {
    private func ip(_ text: String) -> IPv4Address { try! IPv4Address(text) }
    private func rule(_ target: String, _ kind: ExternalSavedRuleKind = .domainSuffix) -> ExternalSavedRule { .init(kind: kind, target: target) }

    func testAWildcardAloneIsEnoughAndTheirNumberIsLimited() throws {
        let sites = try ExternalSites([rule("example.com"), rule("example.com"), rule("example.org", .domain)])
        XCTAssertEqual(sites.wildcards, ["example.com"]); XCTAssertEqual(sites.names, ["example.org"])
        XCTAssertNoThrow(try ExternalSites((0..<16).map { rule("n\($0).example.com") }))
        XCTAssertThrowsError(try ExternalSites((0...16).map { rule("n\($0).example.com") })) { XCTAssertEqual($0 as? ExternalSites.Problem, .tooManyWildcards) }
        XCTAssertThrowsError(try ExternalSites([rule("com")]))
    }

    func testGivenAddressesHaveTheirOwnRoomAndLeaveOutWhatCannotBeUsed() throws {
        func verdict(_ block: IPv4CIDR, _ how: ExternalRouteProposal.Disposition = .wouldAdd) -> ExternalRouteProposal {
            .init(destination: block, gateway: ip("192.168.50.1"), interface: "en7", disposition: how)
        }
        let written = (0..<60).map { rule("9.9.\($0).0/24", .ipCIDR) }
        var answers = ExternalSiteAnswers(try ExternalSites(written + [rule("example.com"), rule("cdn.example.com")]))
        XCTAssertEqual(answers.give("www.example.com", [ip("8.8.4.4"), ip("192.168.1.9"), ip("198.18.0.3")], at: 1), [ip("8.8.4.4")])
        XCTAssertEqual(answers.give("lan.example.com", [ip("10.0.0.1")], at: 1), []); XCTAssertFalse(answers.gave("lan.example.com"))
        XCTAssertEqual(answers.give("a.cdn.example.com", [ip("7.7.7.7"), ip("9.9.3.4")], at: 2), [ip("7.7.7.7"), ip("9.9.3.4")])
        _ = answers.give("bad.example.com", [ip("6.6.6.6")], at: 3)
        for n in 0..<100 { _ = answers.give("n\(n).example.com", [IPv4Address(rawValue: 0x05050500 + UInt32(n))], at: 4) }
        let choice = try answers.choose { blocks in
            blocks.map { $0.networkAddress == ip("6.6.6.6") ? .failure(.existingRouteConflict) : .success(verdict($0, $0.networkAddress == ip("7.7.7.7") ? .alreadyDirectNoOwnership : .wouldAdd)) }
        }
        XCTAssertEqual(choice.routes.count, 60 + 101) // More than the written ones could have.
        XCTAssertFalse(choice.wild.contains(ip("6.6.6.6"))); XCTAssertTrue(choice.wild.isSuperset(of: [ip("8.8.4.4"), ip("7.7.7.7"), ip("9.9.3.4")]))
        XCTAssertFalse(choice.routes.contains { $0.prefixLength == 32 && $0.contains(ip("9.9.3.4")) }) // Covered already.
        XCTAssertEqual(choice.wildNames, ["example.com": 101, "cdn.example.com": 1]); XCTAssertEqual(choice.omitted, 0)
    }
}
