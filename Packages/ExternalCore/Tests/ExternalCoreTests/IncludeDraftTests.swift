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

    func testWireGuardBatchNeverExpandsHostBitsOrIncludesDomains() throws {
        for row in ["example.com", "10.20.2.1/24", "IP-CIDR,10.20.2.1/24", "APP,Example", "::1"] {
            XCTAssertThrowsError(try ExternalRuleTransfer.textRules("10.20.1.7\n" + row, mode: .wireGuard))
        }
        let rules = try ExternalRuleTransfer.textRules("10.20.1.7\n# note\n10.20.2.0/24", mode: .wireGuard)
        XCTAssertEqual(rules.map(\.target), ["10.20.1.7/32", "10.20.2.0/24"])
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
}
