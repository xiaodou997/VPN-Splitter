// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import Combine
import ExternalCore
import Foundation
import ProviderConfiguration
import XCTest
@testable import ExternalPreview

final class SplitPreferencesTests: XCTestCase {
    @MainActor func testIndependentLanguageUpdatesExistingRegionCatalogAndSurvivesReopen() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = SplitLanguage.current
        defer { defaults.removePersistentDomain(forName: suite); original.apply() }
        let prefs = SplitPreferences(store: defaults)
        XCTAssertEqual(prefs.language, .chinese)
        let regions = ApplicationFixture.regions
        let jp = ExternalSavedRule(kind: .region, target: "JP")
        XCTAssertEqual(regions.common.first { $0.code == "JP" }?.name, "日本")
        prefs.language = .english
        XCTAssertEqual(SplitLanguage.current, .english)
        XCTAssertEqual(regions.common.first { $0.code == "JP" }?.name, "Japan")
        XCTAssertEqual(jp.text, "Japan")
        XCTAssertEqual(jp.target, "JP")
        XCTAssertEqual(SplitPreferences(store: defaults).language, .english)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), ["splitLanguage"])
        prefs.language = .chinese
        XCTAssertEqual(jp.text, "日本")
        defaults.set("de", forKey: "splitLanguage")
        XCTAssertEqual(SplitPreferences(store: defaults).language, .chinese)
    }

    @MainActor func testVersionCopyUsesOnlyRunningProductMetadata() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let version = ProductVersion(info: ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "20261229.0423",
                                           "CFBundleName": "Private name", "extra": "example.org"])
        XCTAssertTrue(version.copy(to: board))
        XCTAssertEqual(board.string(forType: .string), "VPN Splitter v1.2.3 (20261229.0423)")
        XCTAssertEqual(ProductVersion(info: ["CFBundleVersion": "42"]).display, "42")
        XCTAssertNil(ProductVersion(info: ["CFBundleVersion": "bad\nvalue"]).build)
    }

    @MainActor func testCompactWindowKeepsStoredAppNamesStable() {
        XCTAssertLessThan(SplitHero.height, 200)
        let cli = RuleApplication(name: "Claude Code（命令行）", identifier: "com.anthropic.claude-code")
        XCTAssertFalse(cli.label.isEmpty)
        XCTAssertEqual(cli.rule(UUID()).target, "Claude Code（命令行）")
        XCTAssertEqual(RuleApplication(name: "规则", identifier: "org.example.user").label, "规则")
    }

    private func app(_ id: String) -> ExternalInstalledApplication {
        .init(displayName: "同名应用", signingIdentifier: "org.example." + id,
              bundleIdentifier: "org.example.bundle." + id, location: URL(fileURLWithPath: "/synthetic/" + id))
    }

    func testMultipleSelectionUsesIdentityAndNotNames() {
        let a = app("a"), b = app("b"), c = app("c")
        var selection = ApplicationChoices(saved: [c.id], single: false)
        for app in [a, c, b] { selection.toggle(app) }
        XCTAssertEqual(selection.values, [a, b])
        selection.toggle(a)
        XCTAssertEqual(selection.values, [b])
        var one = ApplicationChoices(saved: [], single: true)
        one.toggle(a); one.toggle(b)
        XCTAssertEqual(one.values, [b])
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
        let prefs = SplitPreferences(store: defaults)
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
        XCTAssertFalse(SplitPreferences(store: defaults).menuBar)
        prefs.menuBar = true
        prefs.menuBar = true
        XCTAssertEqual(changes, 2)
        XCTAssertTrue(SplitPreferences(store: defaults).menuBar)
    }

    @MainActor
    func testAppearanceAndMenuSurviveReopen() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = SplitPreferences(store: defaults)
        XCTAssertTrue(prefs.menuBar)
        XCTAssertTrue(prefs.remind)
        XCTAssertEqual(prefs.appearance, .system)
        prefs.menuBar = false
        prefs.remind = false
        prefs.appearance = .dark
        let reopened = SplitPreferences(store: defaults)
        XCTAssertFalse(reopened.menuBar)
        XCTAssertFalse(reopened.remind)
        XCTAssertEqual(reopened.appearance, .dark)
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
