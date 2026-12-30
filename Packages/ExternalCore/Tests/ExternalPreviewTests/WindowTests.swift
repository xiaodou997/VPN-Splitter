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
    private func click(_ window: NSWindow, _ point: NSPoint) async throws {
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    func testMoreMenuTakesClicksAwayFromTheDots() async throws {
        let size = NSSize(width: 720, height: 52)
        let rect = NSRect(origin: .init(x: -9000, y: -9000), size: size)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let row = OrderedRuleRow(rule: .init(kind: .domainSuffix, target: "example.org"), index: 0,
            way: .except, status: .init(), canMove: true, count: 2, hits: 1234,
            layout: .table(contentWidth: size.width), height: size.height, running: true,
            highlight: .constant(nil), toggle: { _ in XCTFail() }, edit: { XCTFail() }, remove: { XCTFail() },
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

    func testDraggingNodeChangesOnlyItsPath() async throws {
        let house = try House(); defer { house.cleanup() }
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
        let lane = ForkLayout.table(contentWidth: rect.width - 2 * ForkLayout.margin)
        for step in 0...6 {
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 6 ? .leftMouseUp : .leftMouseDragged
            let x = rect.width - ForkLayout.margin - lane.inset - lane.width + lane.x(.direct) - CGFloat(step) * lane.width / 12
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: rect.height - 242),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: step == 6 ? 0 : 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(35))
        }
        try await house.saved()
        XCTAssertEqual(product.rules.map(\.id), original.map(\.id))
        XCTAssertEqual(product.rules.map { $0.path(.except) }, [.vpn,.direct])
        XCTAssertNil(window.attachedSheet)
        XCTAssertNil(product.current)

        // An ordinary click opens the offline sheet without touching either rule.
        let reordered = product.rules
        try await click(window, NSPoint(x: rect.width - ForkLayout.margin - 163, y: rect.height - 186))
        let sheet = try XCTUnwrap(window.attachedSheet)
        window.endSheet(sheet)
        XCTAssertEqual(product.rules, reordered)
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
        let lanes = ForkLayout.table(contentWidth: size.width - 2 * ForkLayout.margin)
        let control = at(size.width - ForkLayout.margin - lanes.inset - lanes.width / 2, 108)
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
