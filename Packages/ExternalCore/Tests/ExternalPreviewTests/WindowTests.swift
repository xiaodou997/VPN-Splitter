// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import ExternalCore
import SwiftUI
import XCTest
@testable import ExternalPreview

/// The upper part of the window lies where a title bar is. What is there has to take clicks.
@MainActor
final class WindowTests: XCTestCase {
    private func click(_ window: NSWindow, _ point: NSPoint, clicks: Int = 1) async throws {
        for number in 1...clicks {
            try await press(window, point, number: number)
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    private func press(_ window: NSWindow, _ point: NSPoint, number: Int) async throws {
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: number, pressure: pressure))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func testMoreMenuTakesClicksAwayFromTheDots() async throws {
        let size = NSSize(width: 720, height: 52)
        let rect = NSRect(origin: .init(x: -9000, y: -9000), size: size)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let row = OrderedRuleRow(rule: .init(kind: .domainSuffix, target: "example.org"), index: 0,
            way: .except, status: .init(), canMove: true, count: 2, hits: 1234,
            edit: { XCTFail() }, remove: { XCTFail() },
            change: { _ in XCTFail() }, move: { _ in XCTFail() }, test: { XCTFail() })
        window.contentView = NSHostingView(rootView: row)
        window.orderBack(nil); defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))

        let probe = MenuProbe()
        NotificationCenter.default.addObserver(probe, selector: #selector(MenuProbe.opened),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(probe) }
        for (i, delta) in [(-18, 17), (18, -17), (9, 0), (0, 0)].enumerated() {
            let point = NSPoint(x: size.width - 28 + CGFloat(delta.0), y: size.height / 2 + CGFloat(delta.1))
            try await click(window, point)
            XCTAssertEqual(probe.openings, i + 1)
        }
    }

    @MainActor private final class MenuProbe: NSObject {
        var openings = 0
        @objc func opened(_ notification: Notification) {
            guard let menu = notification.object as? NSMenu else { return }
            openings += 1
            menu.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil,
                         afterDelay: 0.01, inModes: [.eventTracking, .default])
        }
    }

    // Measured at the default text size. The guard banner precedes the toolbar.
    private var guardHeight: CGFloat { SplitGuard.visible ? 31 : 0 }

    func testThreePolicySegmentsChangeOnlyTheirOwnRow() async throws {
        let house = try House(guardStore: true); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        try product.editor.add("1.2.3.4\n9.9.9.9")
        try await house.saved()
        let original = product.rules
        let rect = NSRect(x: -9000, y: -9000, width: 960, height: 650)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SplitHome(product: product))
        window.orderBack(nil); defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        let lockRight = rect.width - RuleColumns.margin - RuleColumns.actions - RuleColumns.gap
        let right = lockRight - (SplitGuard.visible ? RuleColumns.protection + RuleColumns.gap : 0)
        let top = 58 + SplitHero.height + guardHeight + 56 + 30
        func select(_ segment: Int) async throws {
            let x = right - RuleColumns.policy + (CGFloat(segment) + 0.5) * RuleColumns.policy / 3
            try await click(window, NSPoint(x: x, y: rect.height - top - RuleColumns.row / 2))
            try await house.saved()
            XCTAssertEqual(product.rules.map(\.id), original.map(\.id))
            XCTAssertEqual(product.rules[1], original[1])
        }
        try await select(1)
        XCTAssertEqual(product.rules[0].policy(.except), .vpn)
        let lockPoint = NSPoint(x: lockRight - RuleColumns.protection / 2, y: rect.height - top - RuleColumns.row / 2)
        try await click(window, lockPoint)
        try await house.saved()
        XCTAssertTrue(product.protection.list?.isLocked(original[0].id) == true)
        XCTAssertFalse(product.protection.list?.isLocked(original[1].id) == true)
        XCTAssertEqual(product.rules[0].policy(.except), .vpn)
        try await select(2)
        XCTAssertEqual(product.rules[0].policy(.except), .off)
        XCTAssertEqual(product.rules[0].path(.except), .vpn)
        try await select(0)
        XCTAssertEqual(product.rules, original)
        XCTAssertTrue(product.protection.list?.isLocked(original[0].id) == true)
        XCTAssertEqual(product.protection.count, 0)
        try await click(window, lockPoint)
        try await house.saved()
        XCTAssertFalse(product.protection.list?.isLocked(original[0].id) == true)
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(product.current)

        // An ordinary click opens the offline sheet without touching either rule.
        let reordered = product.rules
        try await click(window, NSPoint(x: rect.width - RuleColumns.margin - 163, y: rect.height - 178 - guardHeight))
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet)
        XCTAssertEqual(product.rules, reordered)
        XCTAssertNil(product.current)
    }

    func testDoubleClickingNameOpensEditorWithoutChangingPolicy() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let product = house.product
        try product.editor.add("example.org")
        try await house.saved()
        let before = product.rules
        let rect = NSRect(x: -9000, y: -9000, width: 780, height: 600)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SplitHome(product: product))
        window.orderBack(nil); defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        try await click(window, NSPoint(x: 155, y: rect.height - 260 - guardHeight), clicks: 2)
        window.endSheet(try XCTUnwrap(window.attachedSheet))
        XCTAssertEqual(product.rules, before)
        XCTAssertNil(product.current)
    }

    func testTheTabsAndTheSwitchTakeClicks() async throws {
        let house = try House(); defer { house.cleanup() }
        let product = house.product
        _ = try await house.connect()
        try product.editor.add("9.9.9.9"); try await house.saved()
        let size = NSSize(width: 860, height: 752)
        // As `.windowStyle(.hiddenTitleBar)` makes it.
        let window = NSWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: SplitHome(product: product))
        window.setContentSize(size); window.orderBack(nil); defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        let height = window.contentLayoutRect.height < size.height ? window.frame.height : size.height
        // From the top left, like the drawings of ScreenTests.
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { .init(x: x, y: height - y) }
        try await click(window, at(337, 29)); XCTAssertEqual(product.source, .wireGuard)
        try await click(window, at(148, 29)); XCTAssertEqual(product.source, .app)
        let control = at(size.width - RuleColumns.margin - 30, 58 + SplitHero.height / 2)
        try await click(window, control); XCTAssertEqual(product.position, .except)
        try await house.until { product.power.state == .on }
        let owner = house.base.port.owner
        // Clicking the active tab is still a no-op, not a second connection.
        try await click(window, at(148, 29))
        XCTAssertEqual(product.position, .except)
        XCTAssertEqual(house.base.port.owner, owner)
        XCTAssertNil(product.notice)
        try await click(window, control); XCTAssertEqual(product.position, .off)
        try await house.until { product.power.state == .off }
        XCTAssertFalse(house.base.network.marker)
        try await click(window, at(337, 29))
        product.show(.only)
        try product.editor.add("8.8.8.8"); try await house.saved()
        try await click(window, control); XCTAssertEqual(product.position, .only)
        try await house.answer()
        try await click(window, control); house.vpn.become(.idle)
        try await house.until { product.position == .off && !product.tunnel.locked }
    }
}
#endif
