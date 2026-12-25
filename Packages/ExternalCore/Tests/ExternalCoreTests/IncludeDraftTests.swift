// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore

final class IncludeDraftTests: XCTestCase, @unchecked Sendable {
    private func sample() throws -> ExternalSavedProfile {
        try ExternalSavedProfile(name: "Example", rules: [
            .init(target: "10.20.1.7"), .init(target: "10.20.2.0/24", enabled: false),
            .init(kind: .application, target: "Example", applicationIdentifier: "org.example.App", enabled: false)
        ]).validated()
    }

    func testReviewRejectsEntireMixedPolicyEvenWhenIPIsValid() throws {
        var value = try sample()
        XCTAssertEqual(try value.wireGuardReviewTargets(), "10.20.1.7/32")
        value.rules[2].enabled = true
        XCTAssertThrowsError(try value.wireGuardReviewTargets())
        XCTAssertThrowsError(try ExternalRuleTransfer.encode(value, mode: .wireGuard))
        value.rules[2].enabled = false
        value.rules[2].applicationIdentifier = nil
        XCTAssertThrowsError(try value.wireGuardReviewTargets())
        value.rules.removeLast()
        value.rules[0].enabled = false
        XCTAssertThrowsError(try value.wireGuardReviewTargets())
    }

    func testNoImplicitDirectionConversionDuringExchange() throws {
        let value = try sample()
        let direct = try ExternalRuleTransfer.encode(value)
        let include = try ExternalRuleTransfer.encode(value, mode: .wireGuard)
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(direct, plainText: false, mode: .wireGuard)) {
            XCTAssertEqual($0 as? RuleInputError, .wrongDirection)
        }
        XCTAssertThrowsError(try ExternalRuleTransfer.decode(include, plainText: false))
        let copy = try ExternalRuleTransfer.decode(include, plainText: false, mode: .wireGuard)
        XCTAssertEqual(try ExternalRuleTransfer.encode(copy, mode: .wireGuard), include)
        XCTAssertNotEqual(copy.id, value.id)
        XCTAssertEqual(copy.rules.last?.applicationIdentifier, "org.example.App")
    }

    func testWireGuardBatchTakesWebsitesAndNeverExpandsHostBits() throws {
        for row in ["DOMAIN-SUFFIX,example.com", "DOMAIN-KEYWORD,video", "10.20.2.1/24", "IP-CIDR,10.20.2.1/24", "APP,Example", "::1"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.textRules("10.20.1.7\n" + row, mode: .wireGuard))
        }
        let rules = try ExternalRuleTransfer.textRules("10.20.1.7\n# note\n10.20.2.0/24\nWww.Example.com", mode: .wireGuard)
        XCTAssertEqual(rules.map(\.target), ["10.20.1.7/32", "10.20.2.0/24", "www.example.com"])
        XCTAssertThrowsError(try ExternalRuleTransfer.textRules("example.com", mode: .wireGuardApplications))
    }

    func testStoreSeparatesExternalAndTwoIdenticallyNamedDrafts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = UUID(), b = UUID()
        let direct = ExternalProfileStore(directory: root)
        let first = ExternalProfileStore(directory: root, wireGuardDraftID: a)
        let second = ExternalProfileStore(directory: root, wireGuardDraftID: b)
        let initial = try ExternalProfileWorkspace().replacing(sample())
        let external = try await direct.save(initial, expectedRevision: nil)
        let include = try await first.save(initial, expectedRevision: nil)
        let other = try await second.load()
        XCTAssertTrue(other.profiles.isEmpty)
        let externalReloaded = try await direct.load()
        let includeReloaded = try await first.load()
        XCTAssertEqual(externalReloaded, external)
        XCTAssertEqual(includeReloaded, include)
        var invalid = include
        invalid.profiles[0].rules[2].enabled = true
        do {
            _ = try await first.save(invalid, expectedRevision: include.revision)
            XCTFail("Active application must be rejected")
        } catch ExternalProfileError.wireGuardRules {}
        let after = try await first.load()
        XCTAssertEqual(after, include)
        let source = root.appendingPathComponent("include-" + a.uuidString + ".json")
        let dest = root.appendingPathComponent("include-" + b.uuidString + ".json")
        try FileManager.default.copyItem(at: source, to: dest)
        do {
            _ = try await second.load()
            XCTFail("A copied draft must not bind to another UUID")
        } catch ExternalProfileError.invalidDocument {}
    }

    func testEachDirectionHasItsOwnListAndFile() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("rules", isDirectory: true), id = UUID()
        let include = ExternalProfileStore(directory: root, wireGuardDraftID: id)
        let bypass = ExternalProfileStore(directory: root, wireGuardDraftID: id, mode: .wireGuardBypass)
        XCTAssertEqual([include.mode, bypass.mode], [.wireGuard, .wireGuardBypass])
        let profile = try ExternalSavedProfile(name: "Direct", rules: [ExternalRuleTransfer.target("10.20.1.7")]).validated()
        let saved = try await bypass.save(ExternalProfileWorkspace(profiles: [profile], selectedID: profile.id), expectedRevision: nil)
        let other = try await include.load(), same = try await bypass.load()
        XCTAssertTrue(other.profiles.isEmpty); XCTAssertEqual(same, saved)
        // A renamed file of the other direction is refused, not reinterpreted.
        try FileManager.default.copyItem(at: root.appendingPathComponent("bypass-\(id.uuidString).json"),
                                         to: root.appendingPathComponent("include-\(id.uuidString).json"))
        do { _ = try await include.load(); XCTFail() } catch { XCTAssertEqual(error as? ExternalProfileError, .unsupportedVersion) }
        let file = try ExternalRuleTransfer.encode(profile, mode: .wireGuardBypass)
        XCTAssertNoThrow(try ExternalRuleTransfer.decode(file, plainText: false, mode: .wireGuardBypass))
        for mode in [SplitRuleMode.external, .wireGuard] {
            XCTAssertThrowsError(try ExternalRuleTransfer.decode(file, plainText: false, mode: mode)) {
                guard case .wrongDirection? = $0 as? RuleInputError else { return XCTFail("\($0)") }
            }
        }
        XCTAssertEqual(try ExternalSavedProfile(name: "Empty").wireGuardReviewTargets(.wireGuardBypass), "")
        XCTAssertThrowsError(try ExternalSavedProfile(name: "Empty").wireGuardReviewTargets())
        // Websites belong to both lists of addresses, one name each.
        let site = ExternalSavedRule(kind: .domain, target: "example.org")
        for mode in [SplitRuleMode.wireGuard, .wireGuardBypass] {
            XCTAssertNoThrow(try mode.validate([site]))
            XCTAssertEqual(try ExternalSavedProfile(name: "Site", rules: [site]).wireGuardReviewTargets(mode), "example.org")
            for kind in [ExternalSavedRuleKind.domainSuffix, .domainKeyword] {
                XCTAssertThrowsError(try mode.validate([.init(kind: kind, target: "example.org", enabled: false)]))
            }
        }
        XCTAssertThrowsError(try SplitRuleMode.wireGuardApplications.validate([site]))
    }

    func testApplicationsAreAListOfTheirOwn() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("rules", isDirectory: true), id = UUID()
        let mode = SplitRuleMode.wireGuardApplications
        let store = ExternalProfileStore(directory: root, wireGuardDraftID: id, mode: mode)
        let app = ExternalSavedRule(kind: .application, target: "Mail", applicationIdentifier: "com.example.Mail")
        let profile = ExternalSavedProfile(name: "Apps", rules: [app])
        let saved = try await store.save(ExternalProfileWorkspace(profiles: [profile], selectedID: profile.id), expectedRevision: nil)
        let same = try await store.load()
        XCTAssertEqual(same, saved)
        for other in SplitRuleMode.connection where other != mode {
            let list = try await ExternalProfileStore(directory: root, wireGuardDraftID: id, mode: other).load()
            XCTAssertTrue(list.profiles.isEmpty)
            XCTAssertThrowsError(try other.validate([app])) // An address list never runs an application.
            XCTAssertThrowsError(try ExternalRuleTransfer.decode(ExternalRuleTransfer.encode(profile, mode: mode), plainText: false, mode: other))
        }
        XCTAssertEqual(try ExternalRuleTransfer.decode(ExternalRuleTransfer.encode(profile, mode: mode), plainText: false, mode: mode).rules.map(\.target), ["Mail"])
        XCTAssertEqual(try profile.wireGuardReviewTargets(mode), "")
        XCTAssertThrowsError(try ExternalSavedProfile(name: "Empty").wireGuardReviewTargets(mode))
        XCTAssertThrowsError(try mode.validate([ExternalRuleTransfer.target("10.20.1.7")]))
        XCTAssertThrowsError(try mode.validate([.init(kind: .application, target: "Mail")]))
    }
}
