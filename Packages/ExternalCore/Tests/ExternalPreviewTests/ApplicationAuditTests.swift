// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
@testable import ExternalPreview

@MainActor final class ApplicationAuditTests: XCTestCase {
    private func build(_ number: UInt8, team: String? = "ONE") -> ExternalInstalledApplication {
        let app = ApplicationFixture.app
        return .init(displayName: app.displayName, signingIdentifier: app.id, bundleIdentifier: app.id,
                     location: URL(fileURLWithPath: "/synthetic/Chat\(number).app"),
                     verifiedCode: Data(repeating: number, count: 20), team: team, version: "\(number).0")
    }

    func testVersionsNeedOneLocalDecisionAndMatchOnlyVerifiedBuilds() async throws {
        let f = ApplicationFixture(); defer { f.cleanup() }
        let selection = try ApplicationSelection(f.document)
        let a = build(1), b = build(2)
        func review(_ apps: [ExternalInstalledApplication]) throws -> ApplicationReview {
            try ApplicationReview(selection: selection, installed: apps, defaults: f.defaults)
        }
        XCTAssertThrowsError(try review([a, b])) {
            XCTAssertEqual(($0 as? ApplicationIssues)?.items.first?.reason, .confirm)
        }
        let family = try XCTUnwrap(ApplicationFamily([b, a]))
        ApplicationConsent(list: selection.list, defaults: f.defaults).record(family, row: selection.rules[0].id, includeVersions: true)
        let result = try review([b, a, a])
        XCTAssertEqual(result.total, 2)
        XCTAssertEqual(result.groups[0].versions.count, 2)
        let index = try result.plan(interfaceIndex: 2).sourceIndex()
        XCTAssertEqual(index.match(identifier: a.id, code: a.verifiedCode!), .verified(owner: a.id, slot: 0))
        XCTAssertEqual(index.match(identifier: b.id, code: b.verifiedCode!), .verified(owner: a.id, slot: 1))
        XCTAssertEqual(index.match(identifier: b.id, code: build(3).verifiedCode!), .unverified)
        try result.checkInventory(review([a, b]))
        XCTAssertThrowsError(try result.checkInventory(review([a, build(3)])))
        XCTAssertThrowsError(try review([build(3, team: "OTHER")]))
        XCTAssertThrowsError(try review([a, build(2, team: "OTHER")]))
        XCTAssertThrowsError(try review([build(1, team: nil), build(2, team: nil)]))
        var bad = b; bad.verifiedCode = nil
        XCTAssertThrowsError(try review([a, bad]))
        let copy = ApplicationFixture.saved(selection.rules)
        XCTAssertThrowsError(try ApplicationReview(selection: ApplicationSelection(copy), installed: [a,b], defaults: f.defaults))
        let stored = f.defaults.persistentDomain(forName: f.suite)
        XCTAssertFalse(String(describing: stored).contains("/synthetic"))
        XCTAssertFalse(String(describing: stored).contains(a.verifiedCode!.base64EncodedString()))
    }

    func testEveryProblemKeepsOriginalNumberAndDisabledEntriesAreIgnored() async throws {
        let a = build(1)
        let absent = RuleApplication(name: "Missing", identifier: "example.absent")
        let scoped = ExternalSavedRule(kind: .domain, target: "example.org", routing: .init(.vpn, application: absent))
        var off = ApplicationFixture.rule; off.enabled = false
        let list = SplitList(rules: [off, scoped, .init(kind: .application, target: "Renamed", applicationIdentifier: a.id)])
        let audit = ApplicationAudit(list: list, installed: [a])
        XCTAssertEqual(audit.issues.map(\.number), [2, 3])
        XCTAssertEqual(audit.issues.map(\.name), ["Missing", "Renamed"])
        XCTAssertEqual(audit.issues.first?.id, scoped.id)
        XCTAssertThrowsError(try audit.requireValid()) {
            let message = ($0 as? ApplicationIssues)?.message ?? ""
            XCTAssertTrue(message.contains("第 2 条「Missing」"))
            XCTAssertFalse(message.contains("example.org"))
        }
    }

    func testHandlerIsNeverAutomaticallyTreatedAsItsCommand() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product, id = "com.anthropic.claude-code"
        let wrapper = ExternalInstalledApplication(displayName: "Claude Code URL Handler", signingIdentifier: id,
            bundleIdentifier: id, location: URL(fileURLWithPath: "/synthetic/Handler.app"), problem: "签名无效")
        let command = ExternalInstalledApplication(displayName: "Claude Code（命令行）", signingIdentifier: id,
            bundleIdentifier: nil, location: URL(fileURLWithPath: "/synthetic/claude"), verifiedCode: Data(repeating: 1, count: 20),
            team: "ONE", command: true)
        house.installed = [wrapper, command]
        let row = ExternalSavedRule(kind: .application, target: wrapper.displayName, applicationIdentifier: id, routing: .init(.vpn))
        try p.editor.add([ApplicationFixture.region, row])
        try await house.saved()
        await p.checkApplications()
        let audit = try XCTUnwrap(p.applicationAudit)
        let issue = try XCTUnwrap(audit.issues.first)
        XCTAssertEqual(issue.reason, .handler)
        XCTAssertEqual(p.status(row).tone, .invalid)
        XCTAssertEqual(row.target, p.rules[1].target)
        XCTAssertThrowsError(try ApplicationReview(selection: ApplicationSelection(try XCTUnwrap(p.lists.lists?.saved(.except))), installed: house.installed))
        house.installed = [wrapper]
        do { try await p.repair(issue, in: audit); XCTFail("stale replacement") } catch {}
        XCTAssertEqual(p.rules[1], row)
        house.installed = [wrapper, command]
        try await p.repair(issue, in: audit)
        try await house.saved()
        await p.checkApplications()
        XCTAssertTrue(p.appIssues.isEmpty)
        XCTAssertEqual(p.rules[1].id, row.id)
        XCTAssertEqual(p.rules[1].target, command.displayName)
        XCTAssertEqual(p.rules[1].routing, row.routing)
        XCTAssertNil(p.current)
        try p.lists.undo(.except, source: .app)
        XCTAssertEqual(p.rules[1], row)
        try await house.saved()
    }

    func testBatchRequiresCurrentSnapshotAndOnlyStartsAfterSaving() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        let missing = RuleApplication(name: "Absent", identifier: "example.absent").rule(UUID())
        try p.editor.add([missing, ApplicationFixture.rule])
        try await house.saved()
        await p.checkApplications()
        let audit = try XCTUnwrap(p.applicationAudit)
        try p.editor.move(missing.id, to: ApplicationFixture.rule.id)
        try await house.saved()
        do { try await p.disableIssues([missing.id], in: audit, start: true); XCTFail("stale plan") } catch {}
        XCTAssertNil(p.current)
        XCTAssertEqual(p.rules.last, missing)
        await p.checkApplications()
        try await p.disableIssues([missing.id], in: XCTUnwrap(p.applicationAudit), start: true)
        XCTAssertFalse(house.lists.busy)
        XCTAssertFalse(p.rules[1].enabled)
        XCTAssertEqual(p.rules[0], ApplicationFixture.rule)
        try await house.until { p.power.state == .on }
        p.turn(.off)
        try await house.until { p.power.state == .off }
    }

    func testAddingAnAppRejectsChangedIdentityAndRetainsInactiveRowsPlace() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        var disabled = ApplicationFixture.rule; disabled.enabled = false; disabled.target = "Old Name"
        try p.editor.add([disabled, ApplicationFixture.region])
        try await house.saved()
        let snapshot = try XCTUnwrap(p.appCheckKey.list)
        let a = build(1)
        let checked = [a.id: try XCTUnwrap(ApplicationFamily([a]))]
        let selected = RuleApplication(name: a.displayName, identifier: a.id).rule(UUID())
        house.installed = [build(2)]
        do { try await p.saveApplications([selected], replacing: nil, expected: checked, snapshot: snapshot); XCTFail("changed") }
        catch { XCTAssertEqual(p.rules, snapshot.rules) }
        house.installed = [a]
        try await p.saveApplications([selected], replacing: nil, expected: checked, snapshot: snapshot)
        try await house.saved()
        XCTAssertEqual(p.rules.first, ApplicationFixture.rule)
        XCTAssertEqual(p.rules.last, ApplicationFixture.region)
        house.installed = [build(2, team: "OTHER")]
        await p.checkApplications()
        XCTAssertEqual(p.appIssues.first?.reason, .signer)
    }

    func testApprovalSurvivesRelaunchAndRechecksEachBuild() async throws {
        let house = try House(); defer { house.cleanup() }
        try await house.saved()
        let p = house.product
        try p.editor.add([ApplicationFixture.rule])
        try await house.saved()
        house.installed = [build(1), build(2)]
        await p.checkApplications()
        let audit = try XCTUnwrap(p.applicationAudit)
        try await p.repair(XCTUnwrap(audit.issues.first), in: audit)
        await p.checkApplications()
        XCTAssertTrue(p.appIssues.isEmpty)
        let list = try XCTUnwrap(p.appCheckKey.list)
        XCTAssertTrue(ApplicationAudit(list: list, installed: [build(3), build(2)], defaults: house.base.defaults).issues.isEmpty)
        var broken = build(3)
        broken.problem = "签名错误"
        let invalid = ApplicationAudit(list: list, installed: [build(2), broken], defaults: house.base.defaults)
        XCTAssertEqual(invalid.issues.first?.reason, .invalid("签名错误"))
        XCTAssertNil(p.current)
    }
}
#endif
