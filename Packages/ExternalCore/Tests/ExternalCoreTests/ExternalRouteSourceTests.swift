// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore
import XCTest
@testable import ExternalCore

/// Scripted readers only. No process, sysctl or live network.
final class ExternalRouteSourceTests: XCTestCase {
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var tables: [String: Set<ExternalRoute>] = [:]
        private var later: [String: Set<ExternalRoute>] = [:]
        private var failing: Set<String> = []
        private var calls: [String] = []
        private var events: [ExternalRouteSource.Event] = []

        func set(_ rows: Set<ExternalRoute>, native: Set<ExternalRoute>? = nil) {
            lock.withLock { tables = ["system": rows, "native": native ?? rows]; later = [:]; calls = [] }
        }
        /// The next reads see `rows` once each source has been read once more.
        func change(_ name: String, to rows: Set<ExternalRoute>) { lock.withLock { later[name] = rows } }
        func fail(_ name: String, _ on: Bool) { lock.withLock { if on { failing.insert(name) } else { failing.remove(name) } } }
        func read(_ name: String) throws -> Set<ExternalRoute> {
            try lock.withLock {
                calls.append(name)
                if failing.contains(name) { throw ExternalError.readFailed }
                defer { if let next = later.removeValue(forKey: name) { tables[name] = next } }
                return tables[name] ?? []
            }
        }
        func note(_ event: ExternalRouteSource.Event) { lock.withLock { events.append(event) } }
        var log: [String] { lock.withLock { defer { calls = [] }; return calls } }
        var seen: [ExternalRouteSource.Event] { lock.withLock { events } }
    }

    private func row(_ last: UInt32, _ flags: String = "UGSc", gateway: String = "192.0.2.1", prefix: Int = 32,
                     expired: Bool = false) throws -> ExternalRoute {
        .init(destination: try IPv4CIDR(address: IPv4Address(rawValue: 0xc6336400 + last), prefixLength: prefix),
              gateway: gateway, interface: "en7", flags: flags, isExpired: expired)
    }
    private func make(_ script: Script) -> ExternalRouteSource {
        ExternalRouteSource(native: { try script.read("native") }, system: { try script.read("system") }, report: script.note)
    }
    @discardableResult
    private func window(_ source: ExternalRouteSource, at now: TimeInterval) throws -> Set<ExternalRoute> {
        let window = try source.open(now: now)
        try source.confirm(window, now: now)
        return window.routes
    }
    private let both = ["native", "system", "system", "native"]

    func testFirstWindowIsReadBothWaysThenNativeStandsAlone() throws {
        let script = Script(), source = make(script), rows: Set = [try row(1), try row(2)]
        script.set(rows)
        XCTAssertEqual(try window(source, at: 1), rows)
        XCTAssertEqual(script.log, both)
        for now in [2.0, 100, 300.9] {
            XCTAssertEqual(try window(source, at: now), rows)
            XCTAssertEqual(script.log, ["native", "native"])
        }
        // Agreement expires, and is not carried over a clock that went back.
        try window(source, at: 301)
        XCTAssertEqual(script.log, both)
        try window(source, at: 300)
        XCTAssertEqual(script.log, both)
        XCTAssertEqual(script.seen, [.verified, .verified, .verified])
    }

    /// The rows that this program adds appear only later. Each new combination
    /// has to agree once before native reading may show it alone.
    func testEveryNewKindOfRowIsCheckedAgainstNetstatFirst() throws {
        let script = Script(), source = make(script)
        var rows: Set = [try row(0, "UGSc", prefix: 24)]
        script.set(rows); try window(source, at: 1)
        for (index, new) in [try row(1, "UGHS2"), try row(2, "UGHS2I"), try row(3, "UHLWI", gateway: "a:0:ff:1:2:3"),
                             try row(4, "UHLWI", gateway: "a.0.ff.1.2.3"), try row(5, "UHR", gateway: "link#7"),
                             try row(6, "UGHS2I", expired: true)].enumerated() {
            rows.insert(new); script.set(rows)
            XCTAssertEqual(try window(source, at: Double(index) + 2), rows)
            XCTAssertEqual(script.log, both, new.flags)
            // Another row of the same kind needs no further check.
            rows.insert(.init(destination: try row(UInt32(index) + 20).destination, gateway: new.gateway,
                              interface: "en8", flags: new.flags, isExpired: new.isExpired))
            script.set(rows)
            XCTAssertEqual(try window(source, at: Double(index) + 2), rows)
            XCTAssertEqual(script.log, ["native", "native"], new.flags)
        }
    }

    func testDisagreementReturnsNetstatAndEndsNativeReading() throws {
        let script = Script(), source = make(script), rows: Set = [try row(1), try row(2)]
        script.set(rows, native: [try row(1)])
        XCTAssertEqual(try window(source, at: 1), rows)
        XCTAssertEqual(script.seen, [.mismatch])
        script.set(rows)
        for now in [2.0, 1000] {
            XCTAssertEqual(try window(source, at: now), rows)
            XCTAssertEqual(script.log, ["system", "system"])
        }
        // Rows hidden from the epoch still count here.
        let other = Script(), strict = make(other)
        other.set(rows.union([try row(9, "UHLWI", gateway: "a:0:0:0:0:1")]), native: rows)
        try window(strict, at: 1)
        XCTAssertEqual(other.seen, [.mismatch])
    }

    func testUnreadableNativeTablePausesWithoutFailingTheWindow() throws {
        let script = Script(), source = make(script), rows: Set = [try row(1)]
        script.set(rows); script.fail("native", true)
        XCTAssertEqual(try window(source, at: 1), rows)
        XCTAssertEqual(script.log, ["native", "system", "system"])
        script.fail("native", false)
        XCTAssertEqual(try window(source, at: 300), rows)
        XCTAssertEqual(script.log, ["system", "system"])
        try window(source, at: 301)
        XCTAssertEqual(script.log, both)
        // A second read that fails is replaced by netstat and does not end the session.
        let open = try source.open(now: 302)
        script.fail("native", true)
        try source.confirm(open, now: 302)
        XCTAssertEqual(script.log, ["native", "native", "system"])
        XCTAssertEqual(try window(source, at: 303), rows)
        XCTAssertEqual(script.seen, [.unreadable("readFailed"), .verified, .unreadable("readFailed")])
        XCTAssertEqual(script.seen.map(\.word), ["unreadable reason=readFailed", "verified", "unreadable reason=readFailed"])
        // A real change is still found, whichever reader finds it.
        script.fail("native", false); script.set(rows); try window(source, at: 700)
        let changed = try source.open(now: 701)
        script.fail("native", true); script.set(rows.union([try row(2)]))
        XCTAssertThrowsError(try source.confirm(changed, now: 701)) { XCTAssertEqual($0 as? ExternalError, .changedDuringRead) }
    }

    func testChangesInsideAWindowAreReportedAndNeverCountAsAgreement() throws {
        let rows: Set = [try row(1)], more = rows.union([try row(2)])
        // Netstat saw the change: the window fails, as before.
        let script = Script(), source = make(script)
        script.set(rows); script.change("system", to: more)
        XCTAssertThrowsError(try window(source, at: 1)) { XCTAssertEqual($0 as? ExternalError, .changedDuringRead) }
        // Only the outer native reads saw it: usable, but undecided.
        script.set(rows); script.change("native", to: more)
        XCTAssertEqual(try window(source, at: 2), rows)
        XCTAssertEqual(script.seen, [])
        script.set(rows)
        try window(source, at: 3)
        // Native alone detects a new row and ignores a neighbor cache row.
        _ = script.log
        script.change("native", to: more)
        XCTAssertThrowsError(try window(source, at: 4)) { XCTAssertEqual($0 as? ExternalError, .changedDuringRead) }
        script.set(rows); script.change("native", to: rows.union([try row(3, "UHLWI", gateway: "a:0:0:0:0:1")]))
        XCTAssertEqual(try window(source, at: 5), rows)
        XCTAssertEqual(script.log, ["native", "native"])
    }

    func testNetstatFailuresAndTheSwitchBackKeepTheOldBehavior() throws {
        let script = Script(), rows: Set = [try row(1)]
        let source = ExternalRouteSource(native: nil, system: { try script.read("system") }, report: script.note)
        script.set(rows)
        for now in [1.0, 2, 400] { XCTAssertEqual(try window(source, at: now), rows) }
        XCTAssertEqual(script.log, Array(repeating: "system", count: 6))
        script.fail("system", true)
        XCTAssertThrowsError(try window(source, at: 401)) { XCTAssertEqual($0 as? ExternalError, .readFailed) }
        XCTAssertEqual(script.seen, [])
    }
}
