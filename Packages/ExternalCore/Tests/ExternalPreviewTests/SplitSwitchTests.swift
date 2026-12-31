// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalControl
import ExternalCore
import PolicyCore
@testable import ExternalPreview

/// ADR-EX-UI-02: one press, and it stays on until the user or a real reason ends it.
@MainActor private final class Desk {
    let base = ApplicationFixture()
    lazy var split = base.make()
    let names = FakeResolver()
    lazy var sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { [names] in try names.answer($0) })
    var list: SavedSplitList
    var watched: (@MainActor () -> Void)?
    var pace = SplitSwitch.Pace(retries: [.milliseconds(20), .milliseconds(20)], proven: .seconds(60), settle: .milliseconds(1),
                                look: .seconds(60), approval: .milliseconds(5), approvalLimit: .milliseconds(200))
    lazy var power = SplitSwitch(split: split, sites: sites, pace: pace, workspace: { [unowned self] in list },
                                 watch: { [unowned self] in watched = $0 })
    static let site = ExternalSavedRule(target: "9.9.9.9/32")

    init(_ rules: [ExternalSavedRule] = [ApplicationFixture.rule, site]) { list = ApplicationFixture.saved(rules) }

    func wait(_ state: SplitSwitch.State, _ line: UInt = #line) async throws {
        for _ in 0..<600 where power.state != state { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(power.state, state, power.problem?.text ?? "", line: line)
    }
    func on(_ line: UInt = #line) async throws { power.turnOn(); try await wait(.on, line) }
}

final class SplitSwitchTests: XCTestCase {
    @MainActor func testOnePressAsksForPermissionAndOpensBothHalves() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        var asked = 0
        desk.base.port.onActivate = { asked += 1 }
        XCTAssertFalse(desk.split.authorized)
        try await desk.on()
        XCTAssertEqual(asked, 1); XCTAssertEqual(desk.split.phase, .running); XCTAssertEqual(desk.sites.phase, .running)
        XCTAssertNil(desk.power.problem)
        desk.power.turnOff(); XCTAssertEqual(desk.power.state, .closing)
        try await desk.wait(.off)
        XCTAssertEqual(desk.split.phase, .idle); XCTAssertFalse(desk.base.network.marker)
        try await desk.on() // Nothing is asked again.
        XCTAssertEqual(asked, 1)
        var left = false
        XCTAssertTrue(desk.power.turnOff { left = true })
        try await desk.wait(.off); XCTAssertTrue(left)
        XCTAssertFalse(desk.power.turnOff {})
    }

    @MainActor func testSleepAndAReconnectedVPNOnlyPauseIt() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        try await desk.on()
        desk.power.sleeps(true)
        try await desk.wait(.paused(.sleep)); XCTAssertFalse(desk.base.network.marker)
        desk.base.network.vpn = false
        desk.power.sleeps(false)
        try await desk.wait(.paused(.vpn))
        XCTAssertEqual(desk.base.port.starts, 1)
        desk.base.network.vpn = true; desk.watched?()
        try await desk.wait(.on)
        // The VPN drops while it is on. Another interface index is another network.
        desk.base.network.vpn = false; desk.base.changes.note()
        try await desk.wait(.paused(.vpn)); XCTAssertNil(desk.base.port.owner)
        desk.base.network.vpn = true; desk.base.index = 9; desk.watched?()
        try await desk.wait(.on)
        XCTAssertEqual(desk.base.port.starts, 3); XCTAssertNil(desk.power.problem)
        desk.power.turnOff(); try await desk.wait(.off)
    }

    @MainActor func testItWaitsForTheVPNOnTheFirstPressAndCanBeCalledOff() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        desk.base.network.vpn = false
        // The permission is there already; asking for it would look at the network first.
        desk.base.network.vpn = true; try await desk.base.authorize(desk.split); desk.base.network.vpn = false
        desk.power.turnOn(); try await desk.wait(.paused(.vpn))
        desk.power.turnOff(); try await desk.wait(.off)
        XCTAssertEqual(desk.base.port.starts, 0); XCTAssertNil(desk.power.problem)
    }

    @MainActor func testAChangedListIsAppliedAndAnEmptyOneTurnsItOff() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        try await desk.on()
        // The applications go on while websites change, also under another revision.
        func change(_ rules: [ExternalSavedRule]) {
            desk.list = .init(way: .except, revision: UUID(), list: .init(id: desk.list.list.id, rules: rules)); desk.power.listSaved()
        }
        change([ApplicationFixture.rule, Desk.site, .init(target: "8.8.4.4/32")])
        for _ in 0..<400 where desk.sites.selection?.rules.count != 2 || desk.power.state != .on { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(desk.sites.selection?.rules.count, 2)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(desk.split.phase, .running); XCTAssertEqual(desk.base.port.starts, 1)
        desk.power.componentsSaved()
        for _ in 0..<400 where desk.base.port.starts != 2 || desk.power.state != .on { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(desk.base.port.starts, 2); XCTAssertEqual(desk.sites.phase, .running)
        change([Desk.site])
        for _ in 0..<400 where desk.split.phase != .idle || desk.power.state != .on { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(desk.power.state, .on); XCTAssertEqual(desk.split.phase, .idle); XCTAssertEqual(desk.sites.phase, .running)
        var off = Desk.site; off.enabled = false
        change([off])
        try await desk.wait(.off)
        XCTAssertNotNil(desk.power.problem)
    }

    @MainActor func testTheFirstApplicationAsksWhileWebsitesAlreadyRun() async throws {
        let desk = Desk([Desk.site]); defer { desk.base.cleanup() }
        var asked = 0
        desk.base.port.onActivate = { asked += 1 }
        try await desk.on(); XCTAssertEqual(asked, 0)
        desk.list = ApplicationFixture.saved(desk.list.list.rules + [ApplicationFixture.rule]); desk.power.listSaved()
        for _ in 0..<600 where desk.split.phase != .running || desk.power.state != .on { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(asked, 1); XCTAssertEqual(desk.split.phase, .running); XCTAssertEqual(desk.sites.phase, .running)
        XCTAssertNil(desk.power.problem)
        desk.power.turnOff(); try await desk.wait(.off)
    }

    @MainActor func testAReasonThatNeedsTheUserEndsItsHalfOnly() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        desk.base.port.trip = true
        desk.power.turnOn()
        for _ in 0..<600 where desk.power.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(desk.power.problem?.text.contains(ApplicationSplitFailure.repeatedFailures.message) == true)
        try await desk.wait(.on); XCTAssertEqual(desk.sites.phase, .running); XCTAssertEqual(desk.split.phase, .idle)
        desk.power.turnOff(); try await desk.wait(.off)

        let alone = Desk([ApplicationFixture.rule]); defer { alone.base.cleanup() }
        alone.base.port.trip = true
        alone.power.turnOn(); for _ in 0..<600 where alone.power.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await alone.wait(.off)
        XCTAssertEqual(alone.base.port.starts, 1) // Not tried again on its own.
    }

    @MainActor func testOneUnknownNameDoesNotHoldBackTheApplications() async throws {
        let name = ExternalSavedRule(kind: .domain, target: "gone.example")
        let desk = Desk([ApplicationFixture.rule, name]); defer { desk.base.cleanup() }
        try await desk.on()
        XCTAssertEqual(desk.split.phase, .running); XCTAssertEqual(desk.sites.phase, .idle)
        XCTAssertTrue(desk.power.problem?.text.contains("gone.example") == true); XCTAssertEqual(desk.base.port.starts, 1)
        desk.power.turnOff(); try await desk.wait(.off)
    }

    @MainActor func testItGivesUpAfterAFewFailedStartsAndSaysWhy() async throws {
        let desk = Desk([ApplicationFixture.rule]); defer { desk.base.cleanup() }
        try await desk.on()
        desk.base.port.pathFailure = .handshake
        try await desk.wait(.off)
        XCTAssertEqual(desk.power.problem?.text, ApplicationSplitFailure.handshake.message)
        XCTAssertFalse(desk.power.isOn); XCTAssertFalse(desk.base.network.marker)
        // A first press is answered sooner.
        let checks = desk.base.port.checks.count
        desk.power.turnOn(); try await desk.wait(.opening); try await desk.wait(.off)
        XCTAssertEqual(desk.base.port.checks.count - checks, 2)
    }

    @MainActor func testOneCleanupRetryPerPress() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        try await desk.on()
        let port = desk.base.port
        port.failNextCleanup = true
        desk.power.sleeps(true)
        try await desk.wait(.paused(.sleep))
        XCTAssertEqual(port.cleanupAttempts, 2)
        XCTAssertNil(port.owner)
        desk.power.sleeps(false)
        try await desk.wait(.on)
        XCTAssertEqual(port.starts, 2)
        port.failNextCleanup = true
        desk.power.sleeps(true)
        try await desk.wait(.recovery)
        XCTAssertEqual(port.cleanupAttempts, 3)
        desk.power.recover(); try await desk.wait(.off)
    }

    @MainActor func testUnconfirmedCleanupIsNeverStartedOver() async throws {
        let desk = Desk([ApplicationFixture.rule]); defer { desk.base.cleanup() }
        try await desk.on()
        desk.base.port.failCleanup = true
        desk.power.sleeps(true); try await desk.wait(.recovery)
        desk.power.sleeps(false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(desk.power.state, .recovery); XCTAssertEqual(desk.base.port.starts, 1); XCTAssertFalse(desk.power.isOn)
        desk.power.turnOn(); XCTAssertFalse(desk.power.isOn)
        desk.base.port.failCleanup = false
        desk.power.recover(); try await desk.wait(.off)
        try await desk.on()
        desk.power.turnOff(); try await desk.wait(.off)
    }

    @MainActor func testARefusedPermissionIsExplainedAndAWaitingOneCanBeCancelled() async throws {
        let desk = Desk(); defer { desk.base.cleanup() }
        desk.base.port.onActivate = { throw ApplicationSplitFailure.restricted }
        desk.power.turnOn()
        for _ in 0..<600 where desk.power.problem == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await desk.wait(.off)
        XCTAssertEqual(desk.power.problem, .init(text: ApplicationSplitFailure.restricted.message, remedy: .permissions))
        desk.base.port.onActivate = { try await Task.sleep(for: .seconds(60)) }
        desk.power.turnOn(); try await desk.wait(.asking); XCTAssertNil(desk.power.problem)
        desk.power.turnOff(); try await desk.wait(.off)
        XCTAssertEqual(desk.base.port.starts, 0)
    }
}

final class AutomaticComponentsTests: XCTestCase {
    private func part(_ name: String, _ kind: String = "app", code: UInt8) -> ApplicationComponent {
        .init(name: name, identifier: "org.example." + name, code: Data(repeating: code, count: 20), kind: kind)
    }

    @MainActor func testSavedComponentsSurviveAnUpdateAndAnotherSignerDoesNotInheritThem() throws {
        let base = ApplicationFixture(); defer { base.cleanup() }
        func review(_ parts: [ApplicationComponent], team: String? = "T1") throws -> ApplicationReview {
            var app = ApplicationFixture.app
            app.team = team; app.components = parts
            return try ApplicationReview(selection: ApplicationSelection(base.document), installed: [app])
        }
        var first = try review([part("helper", code: 1), part("tool", "tool", code: 2)])
        try first.settle(from: base.defaults)
        XCTAssertEqual(first.groups[0].selected.map(\.name), ["Chat", "helper"]) // Suggested.
        first.groups[0].chosen = Set(first.groups[0].candidates)
        try first.remember(in: base.defaults)
        var same = try review([part("helper", code: 3), part("tool", "tool", code: 4)])
        try same.settle(from: base.defaults)
        XCTAssertEqual(same.total, 3)
        var updated = try review([part("tool", "tool", code: 5), part("renamed", code: 6)])
        try updated.settle(from: base.defaults)
        XCTAssertEqual(updated.groups[0].selected.map(\.name), ["Chat", "tool", "renamed"])
        XCTAssertTrue(updated.ready)
        var other = try review([], team: "T2")
        XCTAssertThrowsError(try other.settle(from: base.defaults)) { XCTAssertEqual($0 as? ApplicationSplitFailure, .signer) }
    }
}
#endif
