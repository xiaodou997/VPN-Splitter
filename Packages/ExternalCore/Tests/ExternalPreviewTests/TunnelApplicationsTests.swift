// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import XCTest
@testable import ExternalPreview

@MainActor
final class TunnelApplicationsTests: XCTestCase {
    private let port = FakeApplicationPort()
    private var suite = ""
    private var defaults: UserDefaults!
    private var list: SavedSplitList? = ApplicationFixture.saved([ApplicationFixture.rule])
    private var unreadable = false

    private func make(retries: [Duration] = [.milliseconds(30)]) throws -> TunnelApplications {
        suite = UUID().uuidString; defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return .init(port: port, defaults: defaults, pace: .init(retries: retries), beat: .milliseconds(5), regions: ApplicationFixture.regions) {
            try ApplicationReview(selection: $0, installed: [ApplicationFixture.app])
        }
    }
    private func start(_ part: TunnelApplications, _ tunnel: ApplicationFlowPlan.Tunnel = .around) {
        part.start(tunnel) { [unowned self] in if unreadable { throw ExternalProfileError.staleRevision }; return list }
    }
    private func wait(_ line: UInt = #line, _ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), line: line)
    }
    private func end(_ part: TunnelApplications) async {
        part.stop(); await part.finished()
        XCTAssertEqual(part.phase, .off); XCTAssertNil(part.problem); XCTAssertNil(port.owner); XCTAssertTrue(part.traffic.isEmpty)
        defaults.removePersistentDomain(forName: suite)
    }

    func testOnlyAListWithApplicationsTouchesTheSystem() async throws {
        let part = try make()
        list = ApplicationFixture.saved([.init(target: "9.9.9.9/32")])
        start(part); try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(port.starts, 0); XCTAssertFalse(part.locked)
        list = ApplicationFixture.saved([ApplicationFixture.rule]); try await wait { part.phase == .on }
        XCTAssertTrue(port.beside); XCTAssertEqual(port.plan?.tunnel, .around); XCTAssertEqual(port.plan?.interfaceIndex, 0); XCTAssertEqual(port.plan?.scoped, false)
        XCTAssertTrue(port.checks.isEmpty) // Nobody is contacted to find out about a direct path.
        try await wait { part.traffic[ApplicationFixture.rule.id] == .init(connections: 1, answers: 0) }
        // Other entries and an unreadable moment change nothing. No application is left: the session ends, and nothing else.
        list = ApplicationFixture.saved([ApplicationFixture.rule, .init(target: "9.9.9.9/32")]); unreadable = true
        try await Task.sleep(for: .milliseconds(40)); XCTAssertEqual(part.phase, .on); XCTAssertEqual(port.starts, 1)
        unreadable = false; list = nil; try await Task.sleep(for: .milliseconds(20)); list = ApplicationFixture.saved([])
        try await wait { part.phase == .off }; XCTAssertEqual(port.stops, 1); XCTAssertNil(port.owner)
        await end(part)
    }

    /// A region needs no application and is counted behind them.
    func testRegionsAreAPartOfItWithOrWithoutApplications() async throws {
        let part = try make()
        list = ApplicationFixture.saved([ApplicationFixture.region]); start(part, .through); try await wait { part.phase == .on }
        XCTAssertEqual(port.plan?.regions, ["CN"]); XCTAssertEqual(port.plan?.applications, []); XCTAssertEqual(port.plan?.tunnel, .through)
        try await wait { part.traffic[ApplicationFixture.region.id] == .init(connections: 1, answers: 0) }
        list = ApplicationFixture.saved([ApplicationFixture.region, ApplicationFixture.rule]); try await wait { part.phase == .on && port.starts == 2 }
        try await wait { part.traffic[ApplicationFixture.rule.id]?.connections == 1 && part.traffic[ApplicationFixture.region.id]?.connections == 0 }
        XCTAssertEqual(port.plan?.slotCount, 2)
        // The data of this build does not have it: said, and nothing begins.
        list = ApplicationFixture.saved([.init(kind: .region, target: "QQ")]); try await wait { part.phase == .failed }
        XCTAssertTrue(part.problem?.contains("它们仍直接连接") == true, part.problem ?? ""); XCTAssertEqual(port.starts, 2)
        await end(part)
    }

    func testWhatPassesIsTriedAgainAndOnlyThenMentioned() async throws {
        let part = try make(retries: [.milliseconds(60)])
        port.wrongReply = true
        start(part); try await wait { part.phase == .waiting }
        XCTAssertNil(part.problem); XCTAssertNil(port.owner)
        try await wait { part.problem != nil }
        XCTAssertGreaterThanOrEqual(port.starts, 2); XCTAssertTrue(part.problem?.contains("正在自动重试") == true)
        port.wrongReply = false; try await wait { part.phase == .on }; XCTAssertNil(part.problem)
        // Connections that cannot leave directly go back to the VPN for a while.
        port.trip = true; try await wait { part.phase == .waiting }; XCTAssertNil(port.owner)
        port.trip = false; try await wait { part.phase == .on }
        await end(part)
    }

    func testWhatNeedsTheUserWaitsForAChange() async throws {
        let part = try make()
        port.question = { throw ApplicationSplitFailure.configurationRefused }
        start(part, .through); try await wait { part.phase == .failed }
        XCTAssertTrue(part.problem?.contains("它们仍直接连接") == true); XCTAssertTrue(part.problem?.contains("允许") == true)
        try await Task.sleep(for: .milliseconds(60)); XCTAssertEqual(port.starts, 1)
        port.question = nil
        list = ApplicationFixture.saved([.init(id: UUID(), kind: .application, target: ApplicationFixture.rule.target, applicationIdentifier: ApplicationFixture.rule.applicationIdentifier)])
        try await wait { part.phase == .on }; XCTAssertEqual(port.plan?.tunnel, .through)
        await end(part)
    }

    func testItEndsWhileTheSystemAsksAndBeginsAgainAtOnce() async throws {
        let part = try make()
        port.owner = UUID() // Left behind by an app that ended unexpectedly.
        var open = true
        port.question = { while open { try? await Task.sleep(for: .milliseconds(2)) } }
        start(part); try await wait { self.port.starts == 1 }; XCTAssertEqual(port.stops, 1)
        part.stop(); XCTAssertEqual(part.phase, .closing)
        start(part, .through) // The next connection is already there.
        try await Task.sleep(for: .milliseconds(20)); XCTAssertEqual(port.starts, 1)
        open = false; try await wait { part.phase == .on }
        XCTAssertEqual(port.starts, 2); XCTAssertEqual(port.stops, 2); XCTAssertEqual(port.plan?.tunnel, .through)
        await end(part)
    }

    func testTheWordsSayWhatHappensInstead() {
        for (tunnel, still) in [(ApplicationFlowPlan.Tunnel.around, "走 VPN"), (.through, "直接连接")] {
            for reason in [ApplicationSplitFailure.configurationRefused, .signer, .capacity, .response, .missing] {
                XCTAssertTrue(TunnelApplications.message(reason, tunnel, "应用").contains("它们仍" + still), "\(reason)")
            }
        }
        XCTAssertTrue(TunnelApplications.passes(ApplicationSplitFailure.repeatedFailures)); XCTAssertFalse(TunnelApplications.passes(ApplicationSplitFailure.signer))
        typealias Status = RuleRowStatus
        let app = ApplicationFixture.rule
        XCTAssertEqual(Status.relayed(app, .only, .on, .init(connections: 3, answers: 2)), .init(text: "正在走 VPN", tone: .good))
        XCTAssertEqual(Status.relayed(app, .except, .on, .init(connections: 3, answers: 2)), .init(text: "正在直接连接", tone: .good))
        XCTAssertEqual(Status.relayed(app, .except, .on, .init()).text, "等它联网"); XCTAssertEqual(Status.relayed(app, .only, .opening, nil).text, "正在开启，现在仍直接连接")
        XCTAssertEqual(Status.relayed(app, .except, .waiting, nil).tone, .attention)
    }
}
#endif
