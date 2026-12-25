// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import XCTest
import AppCore
import ExternalCore
@testable import ExternalPreview

@MainActor
final class ConnectionSelectionTests: XCTestCase {
    private func waitUntilIdle(_ selection: ConnectionSelection) async throws {
        for _ in 0..<500 {
            if !selection.busy && selection.selected?.rules.busy != true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ExternalProfileError.busy
    }

    func testSwitchSaveReviewAndReopenWithoutHelperOrCredentials() async throws {
        // WorkspaceLease deliberately rejects symlink ancestors such as /var.
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        var draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try WireGuardImport.parse(Data("""
        [Interface]
        PrivateKey = \(key)
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 198.51.100.9:51820
        AllowedIPs = 10.20.0.0/16
        """.utf8))
        let drafts = ConnectionDrafts(directory: root)
        let selection = ConnectionSelection(drafts: drafts, defaults: defaults)
        XCTAssertTrue(selection.externalSelected)
        _ = try await selection.add(draft)
        try await waitUntilIdle(selection)
        let model = try XCTUnwrap(selection.selected?.rules)
        XCTAssertEqual(model.mode, .wireGuard)
        XCTAssertThrowsError(try model.insert([.init(kind: .domainSuffix, target: "example.org")]))
        XCTAssertThrowsError(try model.insert([.init(kind: .application, target: "Test", applicationIdentifier: "org.example.Test")]))
        let target = try ExternalRuleTransfer.target("10.20.1.7")
        try model.insert([target, .init(kind: .application, target: "Test",
                                      applicationIdentifier: "org.example.Test", enabled: false)])
        try await waitUntilIdle(selection)
        XCTAssertFalse(selection.externalSelected)
        XCTAssertTrue(selection.canReview)
        let count = try await selection.ruleCount(draft.id)
        XCTAssertEqual(count, 2) // What a removal has to warn about.
        XCTAssertFalse(model.canRouteExecute)
        XCTAssertTrue(model.enabledRules.isEmpty)
        selection.review()
        try await waitUntilIdle(selection)
        XCTAssertFalse(selection.warning)
        XCTAssertTrue(selection.notice?.contains("范围检查通过") == true)
        model.batchText = "10.20.2.1"
        XCTAssertNil(selection.notice)
        XCTAssertFalse(selection.canReview)
        selection.select(nil)
        XCTAssertTrue(selection.managed)
        model.batchText = ""
        selection.select(nil)
        XCTAssertFalse(selection.managed)
        var sameName = draft
        sameName.id = UUID()
        _ = try await selection.add(sameName)
        try await waitUntilIdle(selection)
        XCTAssertNil(selection.selected?.rules.editor.draft)
        _ = try await selection.remove(sameName.id)
        XCTAssertTrue(selection.externalSelected)
        selection.select(draft)
        try await waitUntilIdle(selection)
        let restored = ConnectionSelection(drafts: drafts, defaults: defaults)
        try await waitUntilIdle(restored)
        let reopened = try XCTUnwrap(restored.selected?.rules)
        XCTAssertEqual(reopened.editor.workspace, model.editor.workspace)
        XCTAssertEqual(reopened.editor.draft?.rules.last?.enabled, false)
        try reopened.insert([ExternalRuleTransfer.target("10.21.0.7")])
        try await waitUntilIdle(restored)
        restored.review()
        try await waitUntilIdle(restored)
        XCTAssertTrue(restored.warning)
        selection.review()
        try await waitUntilIdle(selection)
        XCTAssertTrue(selection.warning, "A stale revision cannot produce a successful check")
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "json" {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(key))
        }
        // Its lists go with a connection, and nothing of another one.
        _ = try await selection.add(sameName, mode: .wireGuardApplications)
        try await waitUntilIdle(selection)
        XCTAssertEqual(selection.selected?.mode, .wireGuardApplications)
        let left = try await selection.remove(draft.id)
        XCTAssertEqual(left.map(\.id), [sameName.id]); XCTAssertEqual(selection.selected?.draft.id, sameName.id)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.contains(draft.id.uuidString) })
    }
}
#endif
