// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import Combine
import ExternalCore
import Foundation
import ProviderConfiguration
import XCTest
@testable import ExternalPreview

final class ConsumerExperienceTests: XCTestCase {
    private func app(_ id: String) -> ExternalInstalledApplication {
        .init(displayName: "同名应用", signingIdentifier: "org.example." + id,
              bundleIdentifier: "org.example.bundle." + id, location: URL(fileURLWithPath: "/synthetic/" + id))
    }

    func testMultipleSelectionUsesIdentityAndNeverEnablesApps() throws {
        let a = app("a"), b = app("b"), c = app("c")
        var selection = ApplicationChoices(saved: [c.id], single: false)
        selection.toggle(a)
        selection.toggle(c)
        selection.toggle(b)
        XCTAssertEqual(selection.values, [a, b])
        let rules = try ApplicationChoices.additions(selection.values, existing: [])
        XCTAssertEqual(rules.compactMap(\.applicationIdentifier), [a.id, b.id])
        XCTAssertTrue(rules.allSatisfy { !$0.enabled && $0.kind == .application })
        try SplitRuleMode.wireGuard.validate(rules)
        let profile = ExternalSavedProfile(name: "测试", rules: rules)
        XCTAssertEqual(try profile.routeExecutionRulesText(), "")
        XCTAssertThrowsError(try profile.wireGuardReviewTargets())
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(profile), as: UTF8.self).contains("synthetic"))
        selection.toggle(a)
        XCTAssertEqual(selection.values, [b])
    }

    func testRebindingIsSingleAndDuplicatesOrCapacityRejectWholeBatch() throws {
        let a = app("a"), b = app("b")
        var selection = ApplicationChoices(saved: [], single: true)
        selection.toggle(a)
        selection.toggle(b)
        XCTAssertEqual(selection.values, [b])
        let existing = try ApplicationChoices.additions([b], existing: [])
        XCTAssertThrowsError(try ApplicationChoices.additions([a, b], existing: existing))
        XCTAssertThrowsError(try ApplicationChoices.additions([a, a], existing: []))
        XCTAssertThrowsError(try ApplicationChoices.additions([], existing: existing))
        let full = (0..<63).map { ExternalSavedRule(target: "192.0.2.\($0)/32") }
        XCTAssertThrowsError(try ApplicationChoices.additions([a, b], existing: full))
        XCTAssertEqual(try ApplicationChoices.additions([a], existing: full).count, 1)
    }

    func testRecoveryAndRunningTakePrecedenceOverSetup() {
        for saved in [false, true] {
            for matched in [false, true] {
                XCTAssertEqual(TunnelPanelStage.resolve(submitted: true, recovery: true, loaded: saved, matches: matched), .running)
                XCTAssertEqual(TunnelPanelStage.resolve(submitted: false, recovery: true, loaded: saved, matches: matched), .recovery)
                XCTAssertEqual(TunnelPanelStage.resolve(submitted: false, recovery: false, loaded: saved, matches: matched),
                               saved ? (matched ? .ready : .file) : .inspect)
            }
        }
    }

    func testImportAdmissionMatchesRangeReviewWithoutSavingCredentials() throws {
        let config = """
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 198.51.100.9:51820
        AllowedIPs = 10.20.0.0/16
        """
        let valid = try WireGuardImport.parse(Data(config.utf8))
        try ManagedWireGuardInput.validateDraftScope(valid)
        XCTAssertEqual(try ManagedWireGuardInput.reviewDraft(valid, targets: "10.20.1.7/32"), 1)
        XCTAssertThrowsError(try ManagedWireGuardInput.reviewDraft(valid, targets: "10.21.1.7/32"))
        let withDNS = try WireGuardImport.parse(Data(config.replacingOccurrences(
            of: "[Peer]", with: "DNS = 192.0.2.55\n[Peer]").utf8))
        try ManagedWireGuardInput.validateDraftScope(withDNS)
        XCTAssertTrue(try ManagedConfigurationPart(withDNS).ignoresDNS)
        XCTAssertFalse(try ManagedConfigurationPart(valid).ignoresDNS)
    }

    @MainActor
    func testMenuBarInsertionEchoOnlyPublishesActualChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ConsumerPreferences(store: defaults)
        var changes = 0
        let observer = prefs.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }

        // MenuBarExtra writes the current insertion state back when a scene is updated.
        prefs.menuBar = true
        XCTAssertEqual(changes, 0)
        XCTAssertNil(defaults.object(forKey: "splitMenuBar"))
        prefs.menuBar = false
        prefs.menuBar = false
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(ConsumerPreferences(store: defaults).menuBar)
        prefs.menuBar = true
        prefs.menuBar = true
        XCTAssertEqual(changes, 2)
        XCTAssertTrue(ConsumerPreferences(store: defaults).menuBar)
    }

    @MainActor
    func testAppearanceWelcomeAndMenuSurviveReopenWithoutRuntimeAuthorization() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = ConsumerPreferences(store: defaults)
        XCTAssertFalse(prefs.welcomed)
        XCTAssertTrue(prefs.menuBar)
        XCTAssertTrue(prefs.remind)
        XCTAssertEqual(prefs.appearance, .system)
        prefs.welcomed = true
        prefs.menuBar = false
        prefs.remind = false
        prefs.appearance = .dark
        let reopened = ConsumerPreferences(store: defaults)
        XCTAssertTrue(reopened.welcomed)
        XCTAssertFalse(reopened.menuBar)
        XCTAssertFalse(reopened.remind)
        XCTAssertEqual(reopened.appearance, .dark)
        XCTAssertNil(defaults.object(forKey: UnifiedTunnel.key))
        XCTAssertNil(defaults.object(forKey: "selectedWireGuardDraftID"))
    }

    func testLicensesAreReadWholeOrNotAtAll() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(OpenSourceComponent.read(nil), []); XCTAssertEqual(OpenSourceComponent.read(file), [])
        try Data(#"[{"name":"Core","version":"1.2","license":"MPL-2.0","copyright":"C","source":"https://example.org","note":"","text":"Terms"}]"#.utf8).write(to: file)
        XCTAssertEqual(OpenSourceComponent.read(file).map(\.title), ["Core 1.2"])
        try Data(#"[{"name":"Core","version":""}]"#.utf8).write(to: file) // No text: the row is not shown at all.
        XCTAssertEqual(OpenSourceComponent.read(file), [])
    }
}
#endif
