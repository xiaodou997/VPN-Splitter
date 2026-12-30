// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalFlowWire

final class WebCandidateTests: XCTestCase {
    private let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 7, order: Data([1]))
    private let first = WebCandidates(tunnel: 42, revision: 0, entries: [])
    private let key = Data(repeating: 3, count: 32).base64EncodedString()
    private let session = UUID()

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
                      .init(applications: [], interfaceIndex: 7, ipv6Tunnel: 42, order: Data([1])),
                      .init(applications: [], regions: ["CN"], interfaceIndex: 7)] {
            XCTAssertThrowsError(try first.validate(after: nil, plan: other))
        }
    }
}
