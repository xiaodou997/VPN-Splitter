// SPDX-License-Identifier: MIT
#if os(macOS)
@preconcurrency import UserNotifications
import XCTest
import ExternalCore
@testable import ExternalPreview
@testable import ProviderConfiguration

/// The notifications of macOS, without sending any.
@MainActor final class Notes {
    var status = UNAuthorizationStatus.notDetermined
    /// What the user answers.
    var answer = UNAuthorizationStatus.authorized
    var watched = false
    private(set) var asked = 0, windows = 0, settings = 0
    /// Every one that was sent, and the one that is still there.
    private(set) var sent: [SplitStop] = []
    private(set) var left: SplitStop?
    var system: StopAlerts.System {
        .init(status: { self.status }, ask: { self.asked += 1; self.status = self.answer },
              show: { self.sent.append($0); self.left = $0 }, clear: { self.left = nil },
              openSettings: { self.settings += 1 }, watched: { self.watched }, openWindow: { self.windows += 1 })
    }
}

/// ADR-EX-UI-06: what worked and ended without a press is told once, and nothing else is.
@MainActor
final class StopAlertsTests: XCTestCase {
    private func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }

    // MARK: The choice

    func testMacOSIsAskedOnceAndOnlyWhenSomethingWorks() async throws {
        let base = ApplicationFixture(), notes = Notes(); defer { base.cleanup() }
        let alerts = StopAlerts(notes.system, defaults: base.defaults)
        XCTAssertTrue(alerts.wanted); XCTAssertTrue(alerts.detail.contains("会问一次"))
        notes.answer = .denied
        alerts.prepare(); alerts.prepare(); try await settle()
        XCTAssertEqual(notes.asked, 1); XCTAssertTrue(alerts.denied); XCTAssertTrue(alerts.detail.contains("系统设置 → 通知"))
        alerts.prepare(); try await settle(); XCTAssertEqual(notes.asked, 1)
        alerts.openSettings(); XCTAssertEqual(notes.settings, 1)
        notes.status = .authorized; await alerts.refresh() // In System Settings.
        XCTAssertFalse(alerts.denied); XCTAssertFalse(alerts.detail.contains("macOS"))

        // A prompt that nobody answers does not come back each time.
        let quiet = Notes(); quiet.answer = .notDetermined
        let other = StopAlerts(quiet.system, defaults: base.defaults)
        other.prepare(); try await settle(); other.prepare(); try await settle(); XCTAssertEqual(quiet.asked, 1)
    }

    func testItCanBeSwitchedOffAndStaysThatWay() async throws {
        let base = ApplicationFixture(), notes = Notes(); defer { base.cleanup() }
        let alerts = StopAlerts(notes.system, defaults: base.defaults)
        alerts.tell(.split, shown: false); XCTAssertEqual(notes.left, .split)
        alerts.set(false); XCTAssertNil(notes.left)
        alerts.prepare(); alerts.tell(.split, shown: false); try await settle()
        XCTAssertEqual(notes.asked, 0); XCTAssertEqual(notes.sent.count, 1)
        let next = StopAlerts(notes.system, defaults: base.defaults)
        XCTAssertFalse(next.wanted)
        next.set(true); try await settle() // The user wants it now, so now is the time to ask.
        XCTAssertEqual(notes.asked, 1); XCTAssertTrue(StopAlerts(notes.system, defaults: base.defaults).wanted)
    }

    // MARK: A VPN from a file

    func testAVPNThatEndsByItselfIsTold() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, notes = house.notes
        product.look(at: .wireGuard); _ = try await house.connect(); try await house.saved()
        // It never worked, and the user has just pressed.
        house.vpn.reason = .serverName
        product.turn(.except); try await house.until { product.tunnel.phase == .connecting }
        house.vpn.become(.idle); try await house.until { product.tunnel.feedback != nil }
        try await settle(); XCTAssertTrue(notes.sent.isEmpty); XCTAssertEqual(notes.asked, 0)
        // Turned off, and lost for a moment.
        house.vpn.reason = nil
        product.turn(.except); try await house.answer()
        house.vpn.become(.waiting); house.vpn.become(.connected)
        product.turn(.off); house.vpn.become(.idle); try await house.until { !product.tunnel.locked }
        try await settle(); XCTAssertTrue(notes.sent.isEmpty); XCTAssertEqual(notes.asked, 1)
        // The server ends it.
        product.turn(.except); try await house.answer()
        house.vpn.reason = .refused; house.vpn.become(.idle)
        try await house.until { !notes.sent.isEmpty }
        XCTAssertEqual(notes.sent, [.vpn(.wireGuard, clean: true)]); XCTAssertTrue(notes.left?.text.contains("直接连接") == true)
        XCTAssertNotNil(product.notice) // The reason is in the window.
        // A click shows it, also when the window was about something else.
        product.look(at: .app); product.openStop()
        XCTAssertEqual(product.source, .wireGuard); XCTAssertEqual(notes.windows, 1)
        XCTAssertEqual(product.notice?.text, ManagedConnection.message(.refused))
        // On again: the old one is over.
        product.turn(.except); try await house.until { product.tunnel.phase == .connecting }; XCTAssertNil(notes.left)
        house.vpn.become(.connected)
        house.vpn.reason = .cleanup; house.vpn.become(.idle)
        try await house.until { notes.sent.count == 2 }
        XCTAssertEqual(notes.left, .vpn(.wireGuard, clean: false)); XCTAssertTrue(notes.left?.text.contains("没有撤销") == true)
        XCTAssertEqual(notes.asked, 1)
    }

    func testNothingIsSentToAUserWhoSeesIt() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, notes = house.notes
        product.look(at: .wireGuard); _ = try await house.connect(); try await house.saved()
        notes.watched = true
        product.turn(.except); try await house.answer()
        house.vpn.become(.idle); try await house.until { product.tunnel.feedback != nil }
        try await settle(); XCTAssertTrue(notes.sent.isEmpty)
        // The window is open, but about another VPN.
        product.turn(.except); try await house.answer()
        product.look(at: .app)
        house.vpn.become(.idle); try await house.until { notes.sent.count == 1 }
        // From one to the other, and at the end of the app, it ends because the user wants it.
        notes.watched = false
        product.look(at: .wireGuard); product.turn(.except); try await house.answer()
        XCTAssertEqual(product.mayQuit(ask: { true }, go: {}), .terminateNow)
        house.vpn.become(.idle); try await house.until { !product.tunnel.locked }
        try await settle(); XCTAssertEqual(notes.sent.count, 1)
    }

    /// The applications next to the tunnel come back by themselves, so one short break is not told.
    func testAPartNextToTheTunnelIsToldOnceUntilItIsBack() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, notes = house.notes, port = house.base.port
        product.look(at: .wireGuard); _ = try await house.connect()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        product.turn(.except); try await house.answer()
        try await house.until { product.tunnel.programs.phase == .on }
        port.wrongReply = true
        try await house.until { !notes.sent.isEmpty }
        XCTAssertEqual(notes.sent, [.part("应用", .wireGuard, .except)]); XCTAssertTrue(notes.sent[0].text.contains("它们现在走 VPN"))
        let tries = port.starts
        try await house.until { port.starts > tries + 2 }; XCTAssertEqual(notes.sent.count, 1)
        port.wrongReply = false
        try await house.until { product.tunnel.programs.phase == .on }; XCTAssertNil(notes.left)
        // It comes and goes. That was told.
        port.wrongReply = true; try await house.until { product.tunnel.programs.problem != nil }
        try await settle(); XCTAssertEqual(notes.sent.count, 1)
        product.turn(.off); house.vpn.become(.idle); try await house.until { !product.tunnel.locked }
        XCTAssertEqual(notes.sent.count, 1)
    }

    func testAPartThatNeverWorkedIsNotTold() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        product.look(at: .wireGuard); _ = try await house.connect()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.base.port.question = { throw ApplicationSplitFailure.configurationRefused }
        product.turn(.except); try await house.answer()
        try await house.until { product.tunnel.programs.phase == .failed }
        try await settle(); XCTAssertTrue(house.notes.sent.isEmpty)
    }

    // MARK: Next to the VPN of another application

    func testASplitThatGivesUpIsToldAndAPauseIsNot() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, notes = house.notes
        try await house.saved()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        product.turn(.except); try await house.until { product.power.state == .on }
        try await settle(); XCTAssertEqual(notes.asked, 1)
        product.power.sleeps(true); try await house.until { product.power.state == .paused(.sleep) }
        product.power.sleeps(false); try await house.until { product.power.state == .on }
        XCTAssertTrue(notes.sent.isEmpty)
        house.base.port.pathFailure = .handshake
        product.power.sleeps(true); product.power.sleeps(false)
        try await house.until { product.power.state == .off }
        XCTAssertEqual(notes.sent, [.split]); XCTAssertEqual(notes.asked, 1)
        // A press that does not work is answered in the window.
        product.turn(.except); XCTAssertNil(notes.left)
        try await house.until { product.power.state == .off }
        house.base.port.pathFailure = nil
        // Off by the user, once with the switch and once with the last entry of the list.
        product.turn(.except); try await house.until { product.power.state == .on }
        product.turn(.off); try await house.until { product.power.state == .off }
        product.turn(.except); try await house.until { product.power.state == .on }
        try product.editor.enable(product.rules[0], false)
        try await house.until { product.power.state == .off }
        XCTAssertNotNil(product.notice); XCTAssertEqual(notes.sent.count, 1)
    }

    func testOneHalfAndAnUnfinishedCleanup() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product, notes = house.notes
        try await house.saved()
        try product.editor.add([ApplicationFixture.app]); try product.editor.add("9.9.9.9"); try await house.saved()
        product.turn(.except); try await house.until { product.power.state == .on }
        house.base.port.trip = true
        try await house.until { !notes.sent.isEmpty }
        XCTAssertEqual(notes.sent, [.part("应用", .app, .except)])
        XCTAssertTrue(product.power.problem?.text.hasPrefix("应用的分流已停止。") == true); XCTAssertEqual(product.sites.phase, .running)
        house.base.port.trip = false
        product.turn(.off); try await house.until { product.power.state == .off }; XCTAssertNil(notes.left)

        product.turn(.except); try await house.until { product.power.state == .on }
        house.base.port.failCleanup = true
        product.power.sleeps(true); try await house.until { product.power.state == .recovery }
        try await house.until { notes.sent.count == 2 }
        XCTAssertEqual(notes.left, .recovery)
        house.base.port.failCleanup = false
        product.power.recover(); try await house.until { product.power.state == .off }
    }

    // MARK: The words

    /// A notification can be read by others, so it never has a reason, a website or an address.
    func testTheWordsAreFixedAndSayWhatHappensNow() {
        let all: [SplitStop] = [.split, .recovery, .part("网站和 IP ", .app, .except)] + [SplitSource.openVPN, .wireGuard].flatMap { source in
            [SplitStop.vpn(source, clean: true), .vpn(source, clean: false), .part("应用和地区", source, .except), .part("应用和地区", source, .only)]
        }
        for stop in all {
            XCTAssertFalse(stop.title.isEmpty); XCTAssertLessThanOrEqual(stop.title.count, 14, stop.title)
            XCTAssertLessThanOrEqual(stop.text.count, 42, stop.text); XCTAssertTrue(stop.text.contains("点这里"))
        }
        XCTAssertEqual(SplitStop.part("网站和 IP ", .app, .except).title, "网站和 IP 的分流已停止")
        XCTAssertTrue(SplitStop.part("应用", .openVPN, .only).text.contains("直接连接"))
        XCTAssertTrue(SplitStop.part("应用", .openVPN, .except).text.contains("它们现在走 VPN"))
    }
}
#endif
