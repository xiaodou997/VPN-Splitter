// SPDX-License-Identifier: MIT
#if os(macOS)
import Carbon
import ServiceManagement
import XCTest
import ExternalCore
@testable import ExternalPreview
@testable import ProviderConfiguration

/// What macOS keeps about the login item, without touching the real one.
@MainActor final class LoginItems {
    var status = SMAppService.Status.notRegistered
    /// The user turned it off in System Settings, which the app cannot change.
    var denied = false
    var installed = true
    var error: (any Error)?
    private(set) var opened = 0
    var system: LoginStart.System {
        .init(installed: installed, status: { self.status }, register: {
            if let error = self.error { throw error }
            self.status = self.denied ? .requiresApproval : .enabled
        }, unregister: {
            if let error = self.error { throw error }
            self.status = .notRegistered
        }, openSettings: { self.opened += 1 })
    }
}

@MainActor
final class LoginStartTests: XCTestCase {
    private struct Refused: Error {}

    // MARK: The choice

    func testMacOSKeepsTheChoice() throws {
        let base = ApplicationFixture(), items = LoginItems(); defer { base.cleanup() }
        let login = LoginStart(items.system, defaults: base.defaults)
        XCTAssertFalse(login.isOn); XCTAssertTrue(login.changeable) // Off until the user wants it.
        login.set(true); XCTAssertTrue(login.isOn); XCTAssertEqual(items.opened, 0)
        login.set(false); XCTAssertFalse(login.isOn); XCTAssertFalse(login.failed)

        items.error = Refused(); login.set(true)
        XCTAssertFalse(login.isOn); XCTAssertTrue(login.failed); XCTAssertTrue(login.detail.contains("没有设置成功"))
        items.status = .enabled; login.set(true) // "Already registered" is what the user wants.
        XCTAssertTrue(login.isOn); XCTAssertFalse(login.failed)
        items.error = nil

        items.status = .requiresApproval; login.refresh() // In System Settings.
        XCTAssertFalse(login.isOn); XCTAssertTrue(login.detail.contains("登录项与扩展"))
        items.denied = true; login.set(true)
        XCTAssertFalse(login.isOn); XCTAssertFalse(login.failed); XCTAssertEqual(items.opened, 1)
        try login.remove(); XCTAssertEqual(items.status, .notRegistered)
        items.error = Refused(); try login.remove() // Nothing to remove, so nothing can fail.

        items.installed = false
        let elsewhere = LoginStart(items.system, defaults: base.defaults)
        XCTAssertFalse(elsewhere.changeable); XCTAssertTrue(elsewhere.detail.contains("应用程序"))
        let absent = LoginStart(.absent, defaults: base.defaults)
        absent.set(true); XCTAssertFalse(absent.isOn || absent.changeable)
    }

    func testWhatWasOnIsKeptForOneStartAndOnlyWhenWanted() {
        let base = ApplicationFixture(), items = LoginItems(); defer { base.cleanup() }
        let login = LoginStart(items.system, defaults: base.defaults)
        login.remember("external"); items.status = .enabled; XCTAssertNil(login.take())
        login.remember("external"); XCTAssertEqual(login.take(), "external"); XCTAssertNil(login.take())
        login.remember("external"); login.remember(nil); XCTAssertNil(login.take())
        login.remember("external"); items.status = .requiresApproval; XCTAssertNil(login.take())
        items.status = .enabled; XCTAssertNil(login.take()) // Gone for good.
    }

    func testOnlyTheEndOfTheSessionCountsAsOne() {
        func quit(_ reason: OSType?, _ id: AEEventID = kAEQuitApplication, attribute: Bool = true) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            guard let reason else { return event }
            if attribute { event.setAttribute(.init(typeCode: reason), forKeyword: AEKeyword(kAEQuitReason)) }
            else { event.setParam(.init(enumCode: reason), forKeyword: AEKeyword(kAEQuitReason)) }
            return event
        }
        for reason in [kAEReallyLogOut, kAERestart, kAEShutDown] {
            XCTAssertTrue(LoginStart.endsSession(quit(reason))); XCTAssertTrue(LoginStart.endsSession(quit(reason, attribute: false)))
            XCTAssertFalse(LoginStart.endsSession(quit(reason, kAEOpenApplication)))
        }
        for event in [nil, quit(nil), quit(kAEQuitAll)] { XCTAssertFalse(LoginStart.endsSession(event)) }
    }

    // MARK: Another start of the app

    private func end(_ house: House, _ line: UInt = #line) async throws {
        var left = false
        let reply = house.product.mayQuit(endsSession: true, ask: { XCTFail("A logout must not wait for an answer.", line: line); return false },
                                          go: { left = true })
        XCTAssertNotEqual(reply, .terminateCancel, line: line) // That would stop the logout.
        if reply == .terminateLater { try await house.until(line) { left } }
        XCTAssertFalse(house.base.network.marker, line: line); XCTAssertNil(house.base.port.owner, line: line)
        XCTAssertEqual(house.product.mayQuit(endsSession: true, ask: { false }, go: {}), .terminateNow, line: line)
    }

    /// Restart with the split on: it cleans up without a question, and goes on when the network and the VPN are back.
    func testTheSplitGoesOnAfterTheNextLogin() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        house.product.login.set(true)
        try house.product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.product.turn(.except)
        try await house.until { house.product.power.state == .on }
        try await end(house)

        let again = try House(after: house), product = again.product
        again.base.network.absent = true; again.base.network.vpn = false
        product.resume(); XCTAssertEqual(product.position, .except)
        try await again.until { product.power.state == .paused(.network) } // Not a reason to give up.
        XCTAssertNil(product.notice); XCTAssertFalse(product.needsUser)
        again.base.network.absent = false
        try await again.until { product.power.state == .paused(.vpn) }
        XCTAssertEqual(again.base.port.starts, 0)
        again.base.network.vpn = true
        try await again.until { product.power.state == .on }
        XCTAssertEqual(again.base.port.starts, 1); XCTAssertEqual(product.summary.tone, .on)

        // A start after a crash. Clean up before opening the interrupted split once.
        let third = try House(after: again)
        try await third.saved()
        third.base.port.owner = again.base.port.owner
        third.product.resume()
        try await third.until { third.product.power.state == .on }
        XCTAssertEqual(third.base.port.stops, 1)
        XCTAssertEqual(third.base.port.starts, 1)
        third.product.turn(.off); try await third.until { third.product.power.state == .off }
        // Both fixtures share preferences, but each has a separate fake system proxy.
        again.base.port.owner = nil
        product.turn(.off); try await again.until { product.power.state == .off }
    }

    func testClosingDuringCrashRecoveryCancelsTheRestart() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        try house.product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.product.turn(.except)
        try await house.until { house.product.power.state == .on }
        let next = try House(after: house)
        try await next.saved()
        next.base.port.owner = house.base.port.owner
        house.base.port.owner = nil
        next.base.port.stuck = true
        next.product.resume()
        try await next.until { next.base.port.cleanupAttempts == 1 }
        next.product.turn(.off)
        next.base.port.stuck = false
        try await next.until { next.product.power.state == .off }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(next.base.port.starts, 0)
        house.product.turn(.off); try await house.until { house.product.power.state == .off }
    }

    func testACleanupThatHangsDoesNotStopTheLogout() async throws {
        let house = try House(leaving: .milliseconds(200)); defer { house.cleanup() }
        try await house.saved()
        house.product.login.set(true)
        try house.product.editor.add([ApplicationFixture.app]); try await house.saved()
        house.product.turn(.except)
        try await house.until { house.product.power.state == .on }
        house.base.port.stuck = true
        var left = false
        XCTAssertEqual(house.product.mayQuit(endsSession: true, ask: { false }, go: { left = true }), .terminateLater)
        try await Task.sleep(for: .milliseconds(50)); XCTAssertFalse(left)
        try await house.until { left }
        XCTAssertEqual(house.product.power.state, .closing)
        // The next start retries once, but cannot ignore a refusal.
        let next = try House(after: house)
        try await next.saved(); next.base.port.failCleanup = true; next.product.resume()
        try await next.until { next.product.power.state == .recovery }
        XCTAssertEqual(next.product.power.state, .recovery); XCTAssertEqual(next.base.port.starts, 0)
        house.base.port.stuck = false
        try await house.until { house.product.power.state == .off }
    }

    func testOnlyWhatWasOnGoesOn() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        try await house.saved()
        try product.editor.add([ApplicationFixture.app]); try await house.saved()
        func start(_ state: SplitSwitch.State = .off, _ line: UInt = #line) async throws {
            let next = try House(after: house)
            next.product.resume()
            try await next.until(line) { !next.lists.busy && next.product.connections.loaded }
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(next.product.power.state, state, line: line); XCTAssertEqual(next.product.needsUser, state == .recovery, line: line)
            XCTAssertEqual(next.base.port.starts, 0, line: line); XCTAssertEqual(next.vpn.deliveries, 0, line: line)
        }
        // On, but the user does not want it back.
        product.turn(.except); try await house.until { product.power.state == .on }
        try await end(house); house.items.status = .enabled
        try await start()

        // Off when the session ended.
        let second = try House(after: house)
        try await second.saved(); try await end(second); try await start()

        // The user left the app, which turns it off.
        let third = try House(after: house)
        try await third.saved(); third.product.turn(.except)
        try await third.until { third.product.power.state == .on }
        var left = false
        XCTAssertEqual(third.product.mayQuit(ask: { true }, go: { left = true }), .terminateCancel)
        try await third.until { left }; try await start()

        // Another VPN is chosen than the one that was on.
        house.base.defaults.set("wireGuard except " + UUID().uuidString, forKey: "splitWasOnAtLogout"); try await start()

        // A login request also waits for cleanup.
        house.base.defaults.set("app except ", forKey: "splitWasOnAtLogout")
        house.base.defaults.set(UUID().uuidString, forKey: "applicationSplitPendingV1")
        let restored = try House(after: house)
        restored.product.resume()
        try await restored.until { restored.product.power.state == .on }
        restored.product.turn(.off); try await restored.until { restored.product.power.state == .off }
    }

    func testAConnectionGoesOnWhenThereIsANetwork() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        house.product.login.set(true)
        _ = try await house.connect(); house.product.look(at: .wireGuard)
        func connected(_ house: House, _ line: UInt = #line) async throws {
            try await house.until(line) { house.product.tunnel.phase == .connecting }
            house.vpn.become(.connected)
            try await house.until(line) { house.product.tunnel.phase == .connected }
        }
        house.product.turn(.except); try await connected(house)
        try await end(house)

        let again = try House(after: house), product = again.product
        again.online = false
        product.resume()
        try await again.until { product.connections.loaded && product.lists.lists != nil }
        XCTAssertEqual(product.summary, .resuming(managed: true)); XCTAssertEqual(product.position, .except)
        try await Task.sleep(for: .milliseconds(100)); XCTAssertEqual(again.vpn.deliveries, 0)
        again.online = true
        try await again.until { again.vpn.deliveries == 1 }
        again.vpn.reason = .serverName; again.vpn.become(.idle) // The name service is not there yet.
        try await again.until { again.vpn.deliveries == 2 }
        XCTAssertNil(product.notice)
        try await connected(again)
        try await again.until { product.position == .except && product.tunnel.running && product.summary != .resuming(managed: true) }
        try await end(again)

        // What the user has to solve is said once, and not tried again.
        let third = try House(after: again)
        third.product.resume()
        try await third.until { third.vpn.deliveries == 1 }
        third.vpn.reason = .credentials; third.vpn.become(.idle)
        try await third.until { third.product.current == nil && third.product.notice != nil }
        XCTAssertTrue(third.product.needsUser); XCTAssertEqual(third.product.notice?.action, .account)
        try await Task.sleep(for: .milliseconds(100)); XCTAssertEqual(third.vpn.deliveries, 1)
    }

    func testItGivesUpAfterTheLastTryAndAPressStopsTheWaiting() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        house.product.login.set(true)
        let work = try await house.connect()
        func start() throws -> House {
            house.base.defaults.set("wireGuard except " + work.id.uuidString, forKey: "splitWasOnAtLogout")
            return try House(after: house)
        }
        let tries = try start()
        tries.vpn.reason = .silent; tries.product.resume()
        for round in 1...2 { // One pause in the pace of the tests.
            try await tries.until { tries.vpn.deliveries == round && tries.product.tunnel.phase == .connecting }
            tries.vpn.become(.idle)
        }
        try await tries.until { tries.product.current == nil && tries.product.notice != nil }
        XCTAssertEqual(tries.product.notice?.text, ManagedConnection.message(ManagedRunFailure.silent)); XCTAssertEqual(tries.vpn.deliveries, 2)

        let stopped = try start()
        stopped.online = false; stopped.product.resume()
        try await stopped.until { stopped.product.position == .except && stopped.product.connections.loaded }
        stopped.product.turn(.off)
        try await stopped.until { stopped.product.current == nil }
        stopped.online = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(stopped.vpn.deliveries, 0); XCTAssertNil(stopped.product.notice)

        // A logout meanwhile is no reason to forget it.
        let waiting = try start()
        waiting.online = false; waiting.product.resume()
        try await waiting.until { waiting.product.position == .except && waiting.product.connections.loaded }
        try await end(waiting)
        XCTAssertEqual(waiting.product.login.take(), "wireGuard except " + work.id.uuidString)
    }
}
#endif
