// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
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
        try await click(window, at(533, 34)); XCTAssertEqual(product.source, .wireGuard)
        try await click(window, at(329, 34)); XCTAssertEqual(product.source, .app)
        // The compact switch sits between the route cards, 40 pt above the header edge.
        let on = at(size.width / 2 + 56, SplitHero.height - 40)
        let off = at(size.width / 2 - 56, SplitHero.height - 40)
        try await click(window, on); XCTAssertEqual(product.position, .except)
        try await house.until { product.power.state == .on }
        let owner = house.base.port.owner
        try await click(window, on)
        XCTAssertEqual(product.position, .except)
        XCTAssertEqual(house.base.port.owner, owner)
        XCTAssertNil(product.notice)
        try await click(window, off); XCTAssertEqual(product.position, .off)
        try await house.until { product.power.state == .off }
        XCTAssertFalse(house.base.network.marker)
        try await click(window, at(533, 34))
        product.show(.only)
        try product.editor.add("8.8.8.8"); try await house.saved()
        try await click(window, on); XCTAssertEqual(product.position, .only)
        try await house.answer()
        try await click(window, off); house.vpn.become(.idle)
        try await house.until { product.position == .off && !product.tunnel.locked }
    }
}
#endif
