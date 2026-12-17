// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalFlowWire

final class ExternalFlowWireTests: XCTestCase, @unchecked Sendable {
    func testReportBoundsAndSnapshotValidation() throws {
        var report = ExternalFlowProbeReport()
        for i in 0..<4 {
            report.record(transport: .tcp, category: .other, hasSource: i < 3, hasHostname: i < 2)
        }
        XCTAssertNoThrow(try report.validated())
        report.withRemoteHostname = 5
        XCTAssertThrowsError(try report.validated())

        let snapshot = ExternalFlowProbeSnapshot(configurationCount: 1,
            configurationEnabled: true, connectionStatus: "connected", providerReport: nil)
        XCTAssertNoThrow(try snapshot.validated())
        XCTAssertThrowsError(try ExternalFlowProbeSnapshot(configurationCount: 9,
            configurationEnabled: false, connectionStatus: "invalid status", providerReport: nil).validated())
    }

    func testProviderMessageStatusMustMatchReportPresence() throws {
        var report = ExternalFlowProbeReport()
        report.record(transport: .tcp, category: .other, hasSource: false, hasHostname: false)
        XCTAssertNoThrow(try ExternalFlowProbeSnapshot(
            configurationCount: 1, configurationEnabled: true,
            connectionStatus: "connected", providerMessageStatus: "pass",
            providerReport: report).validated())
        XCTAssertThrowsError(try ExternalFlowProbeSnapshot(
            configurationCount: 1, configurationEnabled: true,
            connectionStatus: "connected", providerMessageStatus: "send_failed",
            providerReport: report).validated())
        XCTAssertThrowsError(try ExternalFlowProbeSnapshot(
            configurationCount: 1, configurationEnabled: true,
            connectionStatus: "connected", providerMessageStatus: "pass",
            providerReport: nil).validated())
        XCTAssertNoThrow(try ExternalFlowProbeSnapshot(
            configurationCount: 1, configurationEnabled: false,
            connectionStatus: "disconnected", providerMessageStatus: "not_connected",
            providerReport: nil).validated())
        XCTAssertThrowsError(try ExternalFlowProbeSnapshot(
            configurationCount: 1, configurationEnabled: false,
            connectionStatus: "disconnected", providerMessageStatus: "mystery",
            providerReport: nil).validated())
    }

    func testPauseFieldsRoundtripAndStayBackwardCompatible() throws {
        var report = ExternalFlowProbeReport()
        for _ in 0..<3 { report.record(transport: .tcp, category: .other, hasSource: false, hasHostname: false) }
        report.relayPaused = true; report.relayRefusedPaused = 2
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(ExternalFlowProbeReport.self, from: data)
        XCTAssertEqual(decoded, report)
        XCTAssertNoThrow(try decoded.validated())
        // Reports written by older providers without pause fields still decode.
        let legacy = Data("""
        {"format":"external-flow-probe-v1","total":1,"tcp":1,"udp":0,\
        "withSourceSigningIdentifier":1,"withRemoteHostname":0,"withRemoteEndpoint":1}
        """.utf8)
        let old = try JSONDecoder().decode(ExternalFlowProbeReport.self, from: legacy)
        XCTAssertFalse(old.relayPaused)
        XCTAssertEqual(old.relayRefusedPaused, 0)
        XCTAssertNoThrow(try old.validated())
        // Pause refusals are bounded like every other counter.
        var invalid = ExternalFlowProbeReport()
        invalid.relayRefusedPaused = 1
        XCTAssertThrowsError(try invalid.validated())
    }

    func testUDPRelayFieldsRoundtripAndStayBackwardCompatible() throws {
        var report = ExternalFlowProbeReport()
        for i in 0..<5 { report.record(transport: i < 2 ? .tcp : .udp, category: .other, hasSource: false, hasHostname: false) }
        report.relayUDPStarted = 3; report.relayUDPActive = 1
        report.relayUDPCompleted = 1; report.relayUDPFailed = 1
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(ExternalFlowProbeReport.self, from: data)
        XCTAssertEqual(decoded, report)
        XCTAssertNoThrow(try decoded.validated())
        // Reports written by older providers without UDP relay fields still decode.
        let legacy = Data("""
        {"format":"external-flow-probe-v1","total":1,"tcp":1,"udp":0,\
        "withSourceSigningIdentifier":1,"withRemoteHostname":0,"withRemoteEndpoint":1}
        """.utf8)
        let old = try JSONDecoder().decode(ExternalFlowProbeReport.self, from: legacy)
        XCTAssertEqual(old.relayUDPStarted, 0)
        XCTAssertEqual(old.relayUDPActive, 0)
        XCTAssertEqual(old.relayUDPRefusedLimit, 0)
        XCTAssertNoThrow(try old.validated())
        // UDP counters are bounded like every other counter.
        var invalidSum = ExternalFlowProbeReport()
        invalidSum.record(transport: .udp, category: .other, hasSource: false, hasHostname: false)
        invalidSum.relayUDPStarted = 1; invalidSum.relayUDPCompleted = 2
        XCTAssertThrowsError(try invalidSum.validated())
        var invalidRefusal = ExternalFlowProbeReport()
        invalidRefusal.relayUDPRefusedLimit = 1
        XCTAssertThrowsError(try invalidRefusal.validated())
    }

    func testRoundtripStoreUsesCountsOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "flow-wire-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ExternalFlowProbeSnapshotStore(directory: root.appendingPathComponent("bridge"))
        let initial = try await store.load()
        XCTAssertNil(initial)
        var report = ExternalFlowProbeReport()
        report.record(transport: .tcp, category: .classify("org.telegram.demo"), hasSource: true, hasHostname: true)
        report.record(transport: .tcp, category: .other, hasSource: false, hasHostname: false)
        let value = ExternalFlowProbeSnapshot(configurationCount: 1, configurationEnabled: true,
                                               connectionStatus: "connected",
                                               providerMessageStatus: "pass", providerReport: report)
        try await store.save(value)
        let reloaded = try await store.load()
        let loaded = try XCTUnwrap(reloaded)
        XCTAssertEqual(loaded, value)
        let bridge = root.appendingPathComponent("bridge")
        let snapshotFile = bridge.appendingPathComponent("snapshot.json")
        let dirMode = try FileManager.default.attributesOfItem(atPath: bridge.path)[.posixPermissions] as! NSNumber
        let fileMode = try FileManager.default.attributesOfItem(atPath: snapshotFile.path)[.posixPermissions] as! NSNumber
        XCTAssertEqual(dirMode.intValue & 0o777, 0o700)
        XCTAssertEqual(fileMode.intValue & 0o777, 0o600)
        let data = try Data(contentsOf: snapshotFile)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("example.com"))
        XCTAssertFalse(text.contains("org.telegram"))
        XCTAssertFalse(text.contains("/Applications/"))
    }
}
