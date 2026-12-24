// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
import PolicyCore
@testable import ExternalPreview

final class ApplicationInspectionTests: XCTestCase {
    private func fixture(_ name: String, byte: UInt8, enabled: Bool = true) -> (ExternalSavedRule, ExternalInstalledApplication) {
        let owner = "example." + name
        let rule = ExternalSavedRule(kind: .application, target: name, applicationIdentifier: owner, enabled: enabled)
        let prefix = "/Applications/" + name + ".app/Contents/"
        let app = ExternalInstalledApplication(displayName: name, signingIdentifier: owner, bundleIdentifier: owner,
            location: URL(fileURLWithPath: "/Applications/" + name + ".app"),
            verifiedCode: Data(repeating: byte, count: 20), team: "EXAMPLE",
            components: ["Helper", "Second"].enumerated().map { index, label in
                ApplicationComponent(name: label, identifier: owner + ".helper",
                    code: Data(repeating: byte + UInt8(index + 1), count: 20), kind: "app",
                    nativeIdentity: .init(executable: prefix + "Helpers/" + label + ".app/Contents/MacOS/" + label,
                                          requirement: "identifier \"\(owner).helper\" and anchor apple generic"))
            }, nativeIdentity: .init(executable: prefix + "MacOS/" + name,
                                     requirement: "identifier \"\(owner)\" and anchor apple generic"))
        return (rule, app)
    }

    private func document(_ rules: [ExternalSavedRule]) -> ExternalProfileWorkspace {
        let profile = ExternalSavedProfile(name: "Sample", rules: rules)
        return .init(revision: UUID(), profiles: [profile], selectedID: profile.id)
    }

    private func review() throws -> ApplicationReview {
        let (a, first) = fixture("Reader", byte: 1)
        let (b, second) = fixture("Editor", byte: 8)
        return try .init(selection: ApplicationSelection(document([a, b])), installed: [second, first])
    }

    func testNativeManagerRoundTripDistinguishesBroaderScopeAndSameIDTools() throws {
        let fresh = try review()
        var draft = fresh
        draft.direction = .include
        draft.groups[0].chosen = Set(draft.groups[0].candidates.prefix(1))
        draft.groups[1].chosen = Set(draft.groups[1].candidates.dropFirst())
        let result = try NativeApplicationInspector.compare(draft, fresh: fresh)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[draft.groups[0].id], .includesSpawnedTools)
        XCTAssertEqual(result[draft.groups[1].id], .toolsOnly(2))
        XCTAssertThrowsError(try draft.plan(interfaceIndex: 7))
        draft.direction = .bypass
        XCTAssertEqual(draft.groups, fresh.groups)
        XCTAssertThrowsError(try NativeApplicationInspector.compare(draft, fresh: fresh))
        draft.direction = .include
        XCTAssertEqual(draft.groups[0].chosen.count, 1)
        XCTAssertEqual(draft.groups[1].chosen.count, 2)
    }

    func testDisabledApplicationsInspectionDoesNotCreatePermissionOrRewritePreferences() throws {
        let (rule, app) = fixture("Reader", byte: 1, enabled: false)
        let workspace = document([rule, .init(target: "192.0.2.1")])
        XCTAssertThrowsError(try ApplicationSelection(workspace))
        let selected = try ApplicationSelection(workspace, inspectionOnly: true)
        var draft = try ApplicationReview(selection: selected, installed: [app])
        XCTAssertEqual(draft.direction, .include)
        XCTAssertFalse(draft.selection.rules[0].enabled)
        XCTAssertEqual(try NativeApplicationInspector.compare(draft, fresh: draft)[rule.id], .includesSpawnedTools)
        draft.direction = .bypass
        XCTAssertFalse(draft.ready)
        XCTAssertThrowsError(try draft.plan(interfaceIndex: 7))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertThrowsError(try draft.remember(in: defaults))
        XCTAssertNil(defaults.data(forKey: "applicationComponents.v2." + selected.profile.uuidString))
    }

    func testNoEmptyToolFallbackAndCheckedMaterialCannotBeReplaced() throws {
        let (rule, original) = fixture("Viewer", byte: 3)
        let selected = try ApplicationSelection(document([rule]))
        var draft = try ApplicationReview(selection: selected, installed: [original])
        draft.direction = .include
        draft.groups[0].chosen = []
        XCTAssertThrowsError(try NativeApplicationInspector.compare(draft, fresh: draft))
        draft.groups[0].chosen = Set(original.components)
        var updated = original
        updated.components[0].nativeIdentity = original.components[1].nativeIdentity
        var conflict = try ApplicationReview(selection: selected, installed: [updated])
        conflict.direction = .include
        conflict.groups[0].chosen = Set(updated.components)
        XCTAssertThrowsError(try NativeApplicationInspector.compare(draft, fresh: conflict))
        XCTAssertThrowsError(try NativeApplicationInspector.compare(conflict, fresh: conflict))
        updated.components[0].nativeIdentity = nil
        var missing = try ApplicationReview(selection: selected, installed: [updated])
        missing.direction = .include
        missing.groups[0].chosen = Set(updated.components)
        XCTAssertThrowsError(try NativeApplicationInspector.compare(missing, fresh: missing))
    }

    func testRoutingObservationIsNeverADirectGuarantee() throws {
        let physical = ExternalInterface(name: "en7", isUp: true, isTunnelCandidate: false,
                                         addresses: [try IPv4Address("192.168.50.9")], linkIndex: 7)
        let vpn = ExternalInterface(name: "utun42", isUp: true, isTunnelCandidate: true, addresses: [])
        let path = ExternalPhysicalPath(service: "LAN", interface: "en7", gateway: try IPv4Address("192.168.50.1"),
                                        networks: [try IPv4CIDR("192.168.50.0/24")])
        let local = ExternalRoute(destination: try IPv4CIDR("192.168.50.0/24"), gateway: "link#7", interface: "en7", flags: "UCS")
        let route = ExternalRoute(destination: try IPv4CIDR("0.0.0.0/0"), gateway: "utun42", interface: vpn.name, flags: "US")
        let global = try ExternalObservation(capturedAtUptime: 7, interfaces: [physical, vpn], physicalPaths: [path],
                                             routes: [local, route], observedDNSServers: [])
        let ambiguous = try ExternalObservation(capturedAtUptime: 7, interfaces: [physical, vpn], physicalPaths: [path, path],
                                                routes: [local, route], observedDNSServers: [])
        let unknown = try ExternalObservation(capturedAtUptime: 7, interfaces: [physical], physicalPaths: [path],
                                              routes: [local], observedDNSServers: [])
        typealias Baseline = ApplicationRouteInspection.Baseline
        XCTAssertEqual(Baseline.assess(global, now: 8), .globalTunnel)
        XCTAssertEqual(Baseline.assess(global, now: 37), .unconfirmed)
        XCTAssertEqual(Baseline.assess(ambiguous, now: 8), .ambiguous)
        XCTAssertEqual(Baseline.assess(unknown, now: 8), .unconfirmed)
    }

    @MainActor func testLateInspectionCannotReplaceNewResultsAndExpires() async throws {
        let model = ApplicationInspectionModel(lifetime: .milliseconds(200))
        var draft = try review()
        let old = ApplicationRouteInspection(baseline: .ambiguous, scopes: [:])
        let latest = ApplicationRouteInspection(baseline: .globalTunnel, scopes: [:])
        model.check(draft) { _ in old }
        XCTAssertEqual(model.state, .idle)
        draft.direction = .include
        let stream = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        model.check(draft) { _ in
            await withCheckedContinuation { stream.continuation.yield($0) }
            return old
        }
        var iterator = stream.stream.makeAsyncIterator()
        let delayed = await iterator.next()
        model.check(draft) { _ in latest }
        delayed?.resume()
        stream.continuation.finish()
        for _ in 0..<50 where model.report == nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(model.report, latest)
        XCTAssertFalse(latest.canApply)
        for _ in 0..<100 where model.report != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.state, .expired)
        model.invalidate()
        XCTAssertEqual(model.state, .idle)
    }
}
#endif
