// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
import ExternalFlowWire
import PolicyCore
@testable import ExternalPreview

@MainActor
private final class FakeApplicationPort: ApplicationProxyPort {
    var owner: UUID?
    var failCleanup = false
    var wrongReply = false
    var starts = 0
    var stops = 0
    var calls = 0
    var beforeStartReturns: (() -> Void)?
    var systemStatus: ApplicationExtensionStatus = .enabled
    private var lease: ApplicationFlowLease?
    var onActivate: (() async throws -> Void)?
    func extensionStatus() async throws -> ApplicationExtensionStatus { systemStatus }
    func activate() async throws { try await onActivate?() }
    func inspect() async throws -> UUID? { owner }
    func start(_ id: UUID) async throws {
        starts += 1
        owner = id
        lease = .init(session: id, now: .now)
        beforeStartReturns?()
    }
    func exchange(_ request: ApplicationFlowRequest) async throws -> ApplicationFlowReply {
        calls += 1
        try lease?.accept(request, now: .now)
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = lease?.plan?.applications.count ?? 0
        return .init(request: wrongReply ? .init(session: UUID(), sequence: request.sequence) : request, report: report)
    }
    func remove(_ id: UUID) async throws {
        guard !failCleanup, owner == id else { throw ApplicationSplitFailure.ownership }
        stops += 1
        owner = nil
    }
}

@MainActor
private final class ApplicationFixture {
    static let id = "org.example.chat"
    static let rule = ExternalSavedRule(kind: .application, target: "Chat", applicationIdentifier: id)
    static let app = ExternalInstalledApplication(displayName: "Chat", signingIdentifier: id,
        bundleIdentifier: id, location: URL(fileURLWithPath: "/synthetic/Chat.app"),
        verifiedCode: Data(repeating: 54, count: 20))

    static func workspace(_ list: [ExternalSavedRule]) -> ExternalProfileWorkspace {
        let profile = ExternalSavedProfile(name: "Sample", rules: list)
        return .init(revision: UUID(), profiles: [profile], selectedID: profile.id)
    }

    static func path(_ index: UInt32 = 7) throws -> ApplicationPath {
        let table = """
        Routing tables

        Internet:
        Destination Gateway Flags Netif Expire
        default 192.168.50.1 UGScg en7
        0/1 10.20.0.1 UGSc utun42
        128.0/1 10.20.0.1 UGSc utun42
        192.168.50 link#7 UCS en7

        """
        let observation = try ExternalObservation(capturedAtUptime: 7, interfaces: [
            .init(name: "en7", isUp: true, isTunnelCandidate: false,
                  addresses: [IPv4Address("192.168.50.9")], linkIndex: index),
            .init(name: "utun42", isUp: true, isTunnelCandidate: true, addresses: [IPv4Address("10.20.0.2")])
        ], physicalPaths: [.init(service: "Physical", interface: "en7",
               gateway: IPv4Address("192.168.50.1"), networks: [IPv4CIDR("192.168.50.0/24")])],
           routes: ExternalRouteTable.parse(Data(table.utf8)), observedDNSServers: [])
        return try ApplicationPath(observation, now: 7.1)
    }

    let port = FakeApplicationPort()
    let suite = UUID().uuidString
    let document = workspace([rule])
    lazy var defaults = UserDefaults(suiteName: suite)!
    var index: UInt32 = 7
    func make() -> ApplicationSplit {
        .init(port: port, defaults: defaults, path: { [unowned self] in try Self.path(self.index) },
              resolve: { selection, index in try selection.resolve([Self.app], interfaceIndex: index) })
    }
    func authorize(_ session: ApplicationSplit) async throws {
        session.activate(document, consent: true)
        try await wait(session, .idle)
        XCTAssertTrue(session.authorized)
    }
    func begin(_ session: ApplicationSplit) {
        session.start(document) { try ApplicationSelection(self.document) }
    }
    func wait(_ session: ApplicationSplit, _ stage: ApplicationSplit.Phase) async throws {
        for _ in 0..<300 where session.phase != stage { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.phase, stage, session.feedback ?? "")
    }
    func cleanup() { defaults.removePersistentDomain(forName: suite) }
}

final class ApplicationSplitTests: XCTestCase {
    @MainActor func testNoImplicitEnablingOrSilentMixedSelection() async throws {
        typealias F = ApplicationFixture
        var off = F.rule
        off.enabled = false
        XCTAssertThrowsError(try ApplicationSelection(F.workspace([off])))
        let mixed = F.workspace([F.rule, .init(target: "192.0.2.1")])
        XCTAssertThrowsError(try ApplicationSelection(mixed))
        XCTAssertThrowsError(try mixed.selected?.routeExecutionRulesText())
        XCTAssertThrowsError(try ApplicationSelection(F.workspace([F.rule,
            .init(kind: .application, target: "Copy", applicationIdentifier: F.id)])))
        XCTAssertThrowsError(try ApplicationSelection(F.workspace([.init(kind: .application, target: "Missing")])))
        XCTAssertThrowsError(try ApplicationSelection(F.workspace([.init(kind: .application,
            target: "Self", applicationIdentifier: "io.github.xiaodou997.VPNSplitter.FlowProbe")])))
        let apps = try ApplicationSelection(F.workspace([F.rule, .init(target: "192.0.2.1", enabled: false)]))
        XCTAssertThrowsError(try apps.resolve([], interfaceIndex: 7))
        XCTAssertThrowsError(try apps.resolve([F.app, F.app], interfaceIndex: 7))
        var changed = F.app
        changed.verifiedCode = nil
        XCTAssertThrowsError(try apps.resolve([changed], interfaceIndex: 7))
        XCTAssertEqual(try apps.resolve([F.app], interfaceIndex: 7).applications.first?.identifier, F.id)
        XCTAssertFalse(ApplicationSplit.available)
    }

    @MainActor func testQuickTrialRequiresExactlyOneChromeAndMatchingHelper() async throws {
        typealias F = ApplicationFixture
        let chrome = ExternalInstalledApplication(displayName: "Browser", signingIdentifier: ApplicationFlowPlan.chrome,
            bundleIdentifier: ApplicationFlowPlan.chrome, location: URL(fileURLWithPath: "/synthetic/browser"),
            verifiedCode: Data(repeating: 5, count: 20), helperCodes: [Data(repeating: 7, count: 20), Data(repeating: 8, count: 20)])
        let rule = try ApplicationSelection.chromeRule(in: [chrome])
        let selection = try ApplicationSelection(F.workspace([rule]))
        XCTAssertTrue(selection.onlyChrome)
        let initial = try selection.resolve([chrome], interfaceIndex: 7)
        XCTAssertEqual(initial.applications.first?.helperCodes, chrome.helperCodes)
        var updated = chrome
        updated.helperCodes = [Data(repeating: 9, count: 20)]
        let next = try selection.resolve([updated], interfaceIndex: 7)
        XCTAssertEqual(next.match(identifier: ApplicationFlowPlan.chromeHelper, code: chrome.helperCodes[1]), .unverified)
        XCTAssertEqual(initial.match(identifier: ApplicationFlowPlan.chromeHelper, code: updated.helperCodes[0]), .unverified)
        var bad = chrome
        bad.helperCodes = []
        XCTAssertThrowsError(try ApplicationSelection.chromeRule(in: [bad]))
        XCTAssertThrowsError(try ApplicationSelection.chromeRule(in: [chrome, chrome]))
        XCTAssertThrowsError(try ApplicationSelection.chromeRule(in: [F.app]))
        XCTAssertThrowsError(try selection.resolve([bad], interfaceIndex: 7))
        let f = F()
        defer { f.cleanup() }
        let session = f.make()
        session.activate(F.workspace([rule]), consent: true)
        try await f.wait(session, .idle)
        XCTAssertFalse(session.authorized)
        XCTAssertNotNil(session.feedback)
        XCTAssertEqual(f.port.starts, 0)
    }

    func testOnlyCurrentChromeHelpersAreVerifiedAndInvalidSiblingBlocksAll() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let framework = root.appendingPathComponent("Contents/Frameworks/Google Chrome Framework.framework")
        let helpers = framework.appendingPathComponent("Versions/1.2.3.4/Helpers")
        let base = "Google Chrome Helper"
        let alternate = base + " (Aperitif)"
        for name in [base, base + " (GPU)", base + " (Aperitif Renderer)", "GoogleUpdater"] {
            try manager.createDirectory(at: helpers.appendingPathComponent(name + ".app"), withIntermediateDirectories: true)
        }
        try manager.createSymbolicLink(at: framework.appendingPathComponent("Helpers"), withDestinationURL: helpers)
        let a = Data(repeating: 1, count: 20)
        let b = Data(repeating: 2, count: 20)
        func resolve(_ version: String = "1.2.3.4", invalid: String? = nil) -> [Data] {
            ExternalApplicationCatalog.chromeHelpers(in: root, version: version) { url, name in
                XCTAssertTrue([base, alternate].contains(name))
                XCTAssertEqual(url.lastPathComponent, name + ".app")
                if name == invalid { return nil }
                return name == base ? a : b
            }
        }
        XCTAssertEqual(resolve(), [a])
        let extra = helpers.appendingPathComponent(alternate + ".app")
        try manager.createDirectory(at: extra, withIntermediateDirectories: false)
        XCTAssertEqual(resolve(), [a, b])
        XCTAssertEqual(resolve(invalid: alternate), [])
        XCTAssertEqual(resolve(invalid: base), [])
        for invalid in ["1.2.3.5", "1.2.3.", "../1.2.3.4", "1.2.3.x"] { XCTAssertEqual(resolve(invalid), []) }
        try manager.removeItem(at: extra)
        try manager.createSymbolicLink(at: extra, withDestinationURL: helpers.appendingPathComponent(base + " (GPU).app"))
        XCTAssertEqual(resolve(), [])
    }

    @MainActor func testExplicitConsentOneStartThenOwnedStop() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        f.begin(session)
        session.activate(f.document, consent: false)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.authorized)
        try await f.authorize(session)
        XCTAssertEqual(f.port.starts, 0)
        f.begin(session)
        f.begin(session)
        try await f.wait(session, .running)
        XCTAssertEqual(f.port.starts, 1)
        XCTAssertEqual(session.report?.rulesLoaded, 1)
        session.stop()
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.stops, 1)
        XCTAssertNil(f.port.owner)
        XCTAssertEqual(f.make().phase, .idle)
    }

    @MainActor func testCancellationDuringSystemStartNeverArmsAndUnwinds() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        f.port.beforeStartReturns = { [weak session] in session?.stop() }
        f.begin(session)
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.calls, 0)
        XCTAssertEqual(f.port.stops, 1)
    }

    @MainActor func testApprovalCanBeLeftAndLateCompletionCannotAuthorizeOrStart() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        let entered = expectation(description: "waiting for system approval")
        var reply: CheckedContinuation<Void, Never>?
        f.port.onActivate = {
            await withCheckedContinuation {
                reply = $0
                entered.fulfill()
            }
        }
        session.activate(f.document, consent: true)
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(session.phase, .authorizing)
        XCTAssertFalse(session.locked)
        session.stop()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.preparing)

        f.port.onActivate = { throw ApplicationSplitFailure.cancelled }
        session.activate(f.document, consent: true)
        reply?.resume()
        try await f.wait(session, .idle)
        XCTAssertFalse(session.authorized)
        XCTAssertEqual(session.feedback, ApplicationSplitFailure.cancelled.message)
        XCTAssertEqual(f.port.starts, 0)
        XCTAssertNil(f.port.owner)
    }

    @MainActor func testRevokedApprovalCanBeConfiguredAgainWithoutStarting() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        f.port.systemStatus = .disabled
        f.begin(session)
        try await f.wait(session, .idle)
        XCTAssertFalse(session.authorized)
        XCTAssertEqual(session.extensionStatus, .disabled)
        XCTAssertEqual(f.port.starts, 0)
        XCTAssertNil(f.port.owner)

        f.port.systemStatus = .waiting
        await session.refreshExtensionStatus()
        XCTAssertEqual(session.extensionStatus, .waiting)
        f.port.systemStatus = .enabled
        await session.refreshExtensionStatus()
        XCTAssertEqual(session.extensionStatus, .enabled)
        XCTAssertFalse(session.authorized)
        try await f.authorize(session)
        XCTAssertEqual(f.port.starts, 0)
        f.begin(session)
        try await f.wait(session, .running)
        XCTAssertEqual(f.port.starts, 1)
        session.stop()
        try await f.wait(session, .idle)
    }

    @MainActor func testStaleReceiptRecoverySurvivesReopenAndRefusesAnotherOwner() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        f.port.wrongReply = true
        f.port.failCleanup = true
        f.begin(session)
        try await f.wait(session, .recovery)
        XCTAssertNil(session.report)
        let original = try XCTUnwrap(f.port.owner)
        let reopened = f.make()
        XCTAssertEqual(reopened.phase, .recovery)
        f.port.failCleanup = false
        f.port.owner = UUID()
        reopened.recover()
        try await f.wait(reopened, .recovery)
        XCTAssertEqual(f.port.stops, 0)
        f.port.owner = original
        reopened.recover()
        try await f.wait(reopened, .idle)
        XCTAssertEqual(f.port.stops, 1)
    }

    @MainActor func testRevisionAndNetworkChangeAreCheckedBeforeForwarding() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        session.start(f.document) { try ApplicationSelection(ApplicationFixture.workspace([ApplicationFixture.rule])) }
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.starts, 0)
        f.port.beforeStartReturns = { [weak f] in f?.index = 9 }
        f.begin(session)
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.stops, 1)
        XCTAssertEqual(f.port.calls, 0)
    }
}
#endif
