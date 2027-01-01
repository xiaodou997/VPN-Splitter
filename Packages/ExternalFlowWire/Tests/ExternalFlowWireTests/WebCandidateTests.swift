// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalFlowWire

final class WebCandidateTests: XCTestCase {
    private let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 7, order: Data([1]))
    private let first = WebCandidates(tunnel: 42, revision: 0, entries: [])
    private let key = Data(repeating: 3, count: 32).base64EncodedString()
    private let session = UUID()

    func testReferenceRequiresTheCurrentTableAndDoesNotRefreshItsEntries() throws {
        let time = ContinuousClock.now
        var lease = ApplicationFlowLease(session: session, now: time)
        let table = WebCandidates(tunnel: 42, revision: 1, entries: [
            .init(0x02030405, key: key, until: WebCandidates.now + 1)
        ])
        func reuse(_ sequence: UInt64, _ reference: WebCandidates.Reference,
                   full: WebCandidates? = nil) -> ApplicationFlowRequest {
            .init(session: session, sequence: sequence, web: full, webReference: reference)
        }
        XCTAssertThrowsError(try lease.accept(.init(session: session, sequence: 0, plan: plan,
                                                   webReference: first.reference), now: time))
        let start = ApplicationFlowRequest(session: session, sequence: 0, plan: plan, web: first)
        try lease.accept(start, now: time)
        XCTAssertThrowsError(try lease.accept(reuse(1, first.reference), now: time))
        try lease.accept(.init(session: session, sequence: 1, web: table), now: time)
        for bad in [reuse(2, table.reference, full: table), reuse(2, first.reference),
                    reuse(2, .init(tunnel: 43, revision: 1)), reuse(2, .init(tunnel: 42, revision: 2)),
                    reuse(3, table.reference), .init(session: UUID(), sequence: 2, webReference: table.reference)] {
            XCTAssertThrowsError(try lease.accept(bad, now: time + .seconds(9)))
            XCTAssertEqual(lease.web, table)
        }
        let message = try JSONEncoder().encode(reuse(2, table.reference))
        XCTAssertFalse(String(decoding: message, as: UTF8.self).contains("entries"))
        let decoded = try ApplicationFlowRequest.read(message)
        XCTAssertNil(decoded.web)
        XCTAssertEqual(decoded.webReference, table.reference)
        var expired = lease
        XCTAssertThrowsError(try expired.accept(decoded, now: time + .seconds(10)))
        try lease.accept(decoded, now: time + .seconds(2))
        XCTAssertEqual(lease.web, table)
        try lease.accept(.init(session: session, sequence: 3, web: .init(tunnel: 42, revision: 2, entries: [])), now: time + .seconds(3))
        XCTAssertThrowsError(try lease.accept(reuse(4, table.reference), now: time + .seconds(4)))
    }

    func testWebReferencesAreNegotiatedOnceAndRequireExactReceipts() throws {
        let start = ApplicationFlowRequest(session: session, sequence: 0, plan: plan, web: first)
        let next = ApplicationFlowRequest(session: session, sequence: 2, webReference: .init(tunnel: 42, revision: 1))
        func reply(_ request: ApplicationFlowRequest, supported: Bool) throws -> ApplicationFlowReply {
            let value = ApplicationFlowReply(request: request, report: .init(), sourceHits: [0], respondingFlows: [0],
                                             webCounts: .init(), supportsWebReferences: supported)
            return try JSONDecoder().decode(ApplicationFlowReply.self, from: JSONEncoder().encode(value))
        }
        XCTAssertNil(try reply(start, supported: false).supportsWebReferences)
        let enabled = try reply(start, supported: true)
        XCTAssertEqual(enabled.supportsWebReferences, true)
        XCTAssertNoThrow(try enabled.verified(for: start, plan: plan))
        let receipt = try reply(next, supported: true)
        XCTAssertNil(receipt.supportsWebReferences)
        XCTAssertNoThrow(try receipt.verified(for: next, plan: plan))
        let newer = ApplicationFlowRequest(session: session, sequence: 2, webReference: .init(tunnel: 42, revision: 2))
        XCTAssertThrowsError(try receipt.verified(for: newer, plan: plan))
        let missing = ApplicationFlowReply(request: next, report: .init(), sourceHits: [0], respondingFlows: [0])
        XCTAssertThrowsError(try missing.verified(for: next, plan: plan))
    }

    func testCandidatesCannotAppearOrDisappearInAnExistingSession() throws {
        var lease = ApplicationFlowLease(session: session, now: .now)
        let start = ApplicationFlowRequest(session: session, sequence: 0, plan: plan, web: first)
        try lease.accept(start, now: .now)
        let entry = WebCandidates.Entry(0x08080808, key: key, until: WebCandidates.now + 55)
        func request(_ sequence: UInt64, _ revision: UInt64, _ values: [WebCandidates.Entry],
                     tunnel: UInt32 = 42) -> ApplicationFlowRequest {
            .init(session: session, sequence: sequence, web: .init(tunnel: tunnel, revision: revision, entries: values))
        }
        for bad in [ApplicationFlowRequest(session: session, sequence: 1),
                    request(1, 0, [entry]), request(1, 1, [entry, entry]), request(1, 1, [entry], tunnel: 43),
                    request(1, 1, [.init(1, key: "not a comparison key", until: 1)]),
                    request(1, 1, [.init(1, key: key, until: .max)])] {
            XCTAssertThrowsError(try lease.accept(bad, now: .now))
            XCTAssertEqual(lease.web, first)
        }
        let maxed = request(1, 1, (0..<WebCandidates.limit).map { .init(UInt32($0), key: key, until: entry.until) })
        let data = try JSONEncoder().encode(maxed)
        try lease.accept(ApplicationFlowRequest.read(data), now: .now)
        XCTAssertThrowsError(try lease.accept(request(2, 0, []), now: .now))
        XCTAssertThrowsError(try lease.accept(request(2, 2, (maxed.web?.entries ?? []) + [entry]), now: .now))
        try lease.accept(request(2, 2, []), now: .now)
        XCTAssertThrowsError(try lease.accept(request(3, 3, []), now: .now + .seconds(11)))
        var old = ApplicationFlowLease(session: session, now: .now)
        try old.accept(.init(session: session, sequence: 0, plan: plan), now: .now)
        XCTAssertThrowsError(try old.accept(request(1, 0, []), now: .now))
    }

    func testDualTablesRequireTheSameTunnelAndDistinctAddressFamilies() throws {
        let dual = ApplicationFlowPlan(applications: [], interfaceIndex: 7, ipv6Tunnel: 42, order: Data([1]))
        let addresses = IPv6Destinations(revision: 0, blocks: [])
        var lease = ApplicationFlowLease(session: session, now: .now)
        let start = ApplicationFlowRequest(session: session, sequence: 0, plan: dual, ipv6: addresses, web: first)
        try lease.accept(start, now: .now)
        let raw = UInt128(0x2400) << 112 | 0x02030405
        let expiry = WebCandidates.now + 50
        let four = WebCandidates.Entry(0x02030405, key: key, until: expiry)
        let six = WebCandidates.Entry(.v6(raw), key: key, until: expiry)
        let snapshot = WebCandidates(tunnel: 42, revision: 1, entries: [four, six])
        XCTAssertThrowsError(try snapshot.validate(after: first, plan: plan))
        let renewal = ApplicationFlowRequest(session: session, sequence: 1, ipv6: addresses, web: snapshot)
        let decoded = try ApplicationFlowRequest.read(JSONEncoder().encode(renewal))
        try lease.accept(decoded, now: .now)
        XCTAssertEqual(lease.web, snapshot)
        XCTAssertNotEqual(four.address, six.address)
        XCTAssertThrowsError(try JSONEncoder().encode(WebCandidates.Address.v6(1)))
        XCTAssertThrowsError(try JSONDecoder().decode(WebCandidates.Address.self, from: Data("\"2400::1\"".utf8)))
        func reply(_ values: WebCounts) -> ApplicationFlowReply {
            .init(request: renewal, report: .init(), sourceHits: [0], respondingFlows: [0],
                  ipv6ApplicationHits: [], webCounts: values)
        }
        var counters = WebCounts()
        XCTAssertThrowsError(try reply(counters).verified(for: renewal, plan: dual))
        counters.confirmedIPv6 = 1
        XCTAssertThrowsError(try reply(counters).verified(for: renewal, plan: dual))
        counters.candidates = 1
        counters.confirmed = 1
        XCTAssertNoThrow(try reply(counters).verified(for: renewal, plan: dual))
    }

    func testDualRenewalFitsTheExistingMessageBudget() throws {
        let raw = UInt128(0x2400) << 112
        let entries = (0..<WebCandidates.limit).map {
            WebCandidates.Entry(.v6(raw + UInt128($0)), key: key, until: WebCandidates.now + 60)
        }
        let six = IPv6Destinations(revision: 1, blocks: (0..<IPv6Destinations.limit).map {
            "2400:ffff:ffff:ffff:ffff:ffff:ffff:" + String(0x1000 + $0, radix: 16) + "/128"
        })
        let request = ApplicationFlowRequest(session: session, sequence: 1, ipv6: six,
            web: .init(tunnel: 42, revision: 1, entries: entries))
        let data = try JSONEncoder().encode(request)
        XCTAssertLessThan(data.count, ApplicationFlowRequest.maximumBytes)
        XCTAssertEqual(try ApplicationFlowRequest.read(data).web, request.web)
    }

    func testMixedVersionsAndOtherModesCannotEnableTheTrial() throws {
        let start = ApplicationFlowRequest(session: session, sequence: 0, plan: plan, web: first)
        func reply(_ counts: WebCounts?) -> ApplicationFlowReply {
            .init(request: start, report: .init(), sourceHits: [0], respondingFlows: [0], webCounts: counts)
        }
        XCTAssertThrowsError(try reply(nil).verified(for: start, plan: plan))
        XCTAssertNoThrow(try reply(.init()).verified(for: start, plan: plan))
        var bad = WebCounts()
        bad.confirmed = 1
        XCTAssertThrowsError(try reply(bad).verified(for: start, plan: plan))
        for other in [ApplicationFlowPlan(applications: [], tunnel: .through, order: Data([1])),
                      .init(applications: [], interfaceIndex: 7, ipv6Tunnel: 43, order: Data([1])),
                      .init(applications: [], regions: ["CN"], interfaceIndex: 7)] {
            XCTAssertThrowsError(try first.validate(after: nil, plan: other))
        }
    }
}
