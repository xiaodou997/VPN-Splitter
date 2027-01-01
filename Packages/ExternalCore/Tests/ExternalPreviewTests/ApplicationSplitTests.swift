// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import ExternalCore
import ExternalFlowWire
import PolicyCore
@testable import ExternalPreview

@MainActor
final class FakeApplicationPort: ApplicationProxyPort {
    /// The session that the system has.
    var owner: UUID?
    /// The configuration that stays between sessions.
    private(set) var configured = false
    var failCleanup = false
    var failNextCleanup = false
    var cleanupAttempts = 0
    /// The system does not answer when the session ends.
    var stuck = false
    var wrongReply = false
    var ipv6Match = false
    var oldDualReply = false
    var oldWebReply = false
    var supportsWebReferences = true
    var web: WebCandidates? { lease?.web }
    var checks: [Bool] = []
    var pathFailure: ApplicationSplitFailure?
    var trip = false
    /// What the extension asks for with each answer, once.
    var asks: [[UInt32]] = []
    private(set) var granted: [[UInt32]] = []
    private(set) var refused: [[UInt32]] = []
    var destinations: IPv6Destinations? { lease?.ipv6 }
    var plan: ApplicationFlowPlan? { lease?.plan }
    func checkDirectPath(_ path: ApplicationPath, scoped: Bool, sites: [IPv4CIDR], handshake: Bool) async throws {
        checks.append(handshake)
        if let pathFailure { throw pathFailure }
    }
    var starts = 0
    var stops = 0
    var calls = 0
    var afterAccept: ((ApplicationFlowRequest) async throws -> Void)?
    var beforeStartReturns: (() -> Void)?
    /// The system asks the user while this runs.
    var question: (() async throws -> Void)?
    var systemStatus: ApplicationExtensionStatus = .enabled
    private var lease: ApplicationFlowLease?
    var onActivate: (() async throws -> Void)?
    func extensionStatus() async throws -> ApplicationExtensionStatus { systemStatus }
    func activate() async throws { try await onActivate?() }
    var onDeactivate: (() async throws -> Bool)?
    func deactivate() async throws -> Bool {
        let later = try await onDeactivate?() ?? false
        systemStatus = .missing
        return later
    }
    func inspect() async throws -> UUID? { owner }
    var answers = 0
    /// Which of the two the last session belongs to.
    private(set) var beside = false
    func startDualStack(_ id: UUID) async throws { try await start(id, beside: false) }
    var orderedStarts = 0
    var orderedHits: [Int]?
    func startOrdered(_ id: UUID, beside: Bool, dual: Bool) async throws {
        orderedStarts += 1
        try await start(id, beside: beside)
    }
    func start(_ id: UUID, beside tunnel: Bool) async throws {
        starts += 1; beside = tunnel
        try await question?()
        configured = true
        owner = id
        lease = .init(session: id, now: .now)
        beforeStartReturns?()
    }
    func exchange(_ request: ApplicationFlowRequest) async throws -> ApplicationFlowReply {
        calls += 1
        try lease?.accept(request, now: .now)
        try await afterAccept?(request)
        if !request.granted.isEmpty { granted.append(request.granted) }
        if !request.refused.isEmpty { refused.append(request.refused) }
        var report = ExternalFlowProbeReport()
        report.rulesLoaded = lease?.plan?.applications.count ?? 0
        // One of a region does not match an application.
        report.record(transport: .tcp, category: .other, hasSource: true, hasHostname: false, applicationMatched: lease?.plan?.applications.isEmpty != true)
        report.relayStarted = min(answers, 1)
        if trip {
            for _ in 1..<5 {
                report.record(transport: .tcp, category: .other, hasSource: true, hasHostname: false, applicationMatched: true)
            }
            report.relayStarted = 5
            report.relayFailed = 5
        }
        var hits = Array(repeating: 0, count: lease?.plan?.slotCount ?? 1)
        hits[0] = trip ? 5 : 1
        var six = request.ipv6.map { _ in Array(repeating: 0, count: lease?.plan?.sourceCount ?? 0) }
        if ipv6Match, six?.isEmpty == false { six?[0] = 1 }
        var webCounts = request.webRevision != nil && !oldWebReply ? WebCounts() : nil
        if request.ipv6 != nil { webCounts?.confirmedIPv6 = 0 }
        return .init(request: wrongReply ? .init(session: UUID(), sequence: request.sequence) : request,
                     report: report, sourceHits: hits, respondingFlows: hits.map { min($0, answers) }, stoppedForFailures: trip,
                     requested: asks.isEmpty ? [] : asks.removeFirst(), ipv6ApplicationHits: oldDualReply ? nil : six,
                     orderedHits: lease?.plan?.order == nil ? nil : orderedHits,
                     webCounts: webCounts, supportsWebReferences: supportsWebReferences)
    }
    func end(_ id: UUID) async throws {
        cleanupAttempts += 1
        if failNextCleanup { failNextCleanup = false; throw ApplicationSplitFailure.ownership }
        while stuck { try await Task.sleep(for: .milliseconds(5)) }
        guard !failCleanup else { throw ApplicationSplitFailure.ownership }
        guard let owner else { return }
        guard owner == id else { throw ApplicationSplitFailure.ownership }
        stops += 1
        self.owner = nil
    }
    func remove() async throws {
        guard owner == nil else { throw ApplicationSplitFailure.ownership }
        configured = false
    }
}

final class FakeChanges: ExternalChangeCounting, @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64?
    private var log: [Bool] = []
    var count: UInt64? { lock.withLock { value } }
    var runs: [Bool] { lock.withLock { log } }
    func start() { lock.withLock { value = 0; log.append(true) } }
    func stop() { lock.withLock { value = nil; log.append(false) } }
    func note() { lock.withLock { value = value.map { $0 + 1 } } }
}

@MainActor
final class ApplicationFixture {
    static let id = "org.example.chat"
    static let rule = ExternalSavedRule(kind: .application, target: "Chat", applicationIdentifier: id)
    static let app = ExternalInstalledApplication(displayName: "Chat", signingIdentifier: id,
        bundleIdentifier: id, location: URL(fileURLWithPath: "/synthetic/Chat.app"),
        verifiedCode: Data(repeating: 54, count: 20))

    static let region = ExternalSavedRule(kind: .region, target: "CN")
    /// The real table of the repository.
    static let regions: RegionCatalog = {
        var folder = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { folder.deleteLastPathComponent() }
        return RegionCatalog(try! RegionTable(contentsOf: folder.appendingPathComponent("third-party/dbip/" + RegionTable.file)))
    }()

    static func saved(_ rules: [ExternalSavedRule]) -> SavedSplitList { .init(way: .except, revision: UUID(), list: .init(rules: rules)) }

    static func path(_ index: UInt32 = 7) throws -> ApplicationPath {
        let network = FakeNetwork()
        network.index = index
        return try ApplicationPath(network.observation(), now: 7.1)
    }

    let port = FakeApplicationPort()
    let suite = UUID().uuidString
    let document = saved([rule])
    lazy var defaults = UserDefaults(suiteName: suite)!
    let network = FakeNetwork()
    var index: UInt32 { get { network.index } set { network.index = newValue } }
    var captures: Int { network.captures }
    let changes = FakeChanges()
    lazy var routes = RouteSession(network.environment)
    func make(installed: [ExternalInstalledApplication] = [ApplicationFixture.app]) -> ApplicationSplit {
        .init(port: port, defaults: defaults, changes: changes, routes: routes, regions: Self.regions,
              resolve: { try ApplicationReview(selection: $0, installed: installed) })
    }
    func authorize(_ session: ApplicationSplit) async throws {
        session.activate(document, consent: true)
        try await wait(session, .idle)
        XCTAssertTrue(session.authorized)
    }
    var review: ApplicationReview {
        get throws { try ApplicationReview(selection: ApplicationSelection(document), installed: [Self.app]) }
    }
    func begin(_ session: ApplicationSplit) {
        guard let snapshot = try? review else { return XCTFail("Missing fixture") }
        session.start(document, review: snapshot) { try ApplicationSelection(self.document) }
    }
    func wait(_ session: ApplicationSplit, _ stage: ApplicationSplit.Phase) async throws {
        for _ in 0..<300 where session.phase != stage { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.phase, stage, session.feedback ?? "")
    }
    func cleanup() { defaults.removePersistentDomain(forName: suite) }
}

final class ApplicationSplitTests: XCTestCase {
    @MainActor func testNoImplicitEnablingAndOnlyApplicationsAreSelected() async throws {
        typealias F = ApplicationFixture
        var off = F.rule
        off.enabled = false
        XCTAssertThrowsError(try ApplicationSelection(F.saved([off])))
        let mixed = F.saved([F.rule, .init(target: "192.0.2.1/32")])
        XCTAssertEqual(try ApplicationSelection(mixed).rules, [F.rule]) // The address belongs to the other part.
        XCTAssertThrowsError(try ApplicationSelection(F.saved([.init(target: "192.0.2.1/32")])))
        XCTAssertThrowsError(try ApplicationSelection(F.saved([F.rule,
            .init(kind: .application, target: "Copy", applicationIdentifier: F.id)])))
        XCTAssertThrowsError(try ApplicationSelection(F.saved([.init(kind: .application, target: "Missing")])))
        XCTAssertThrowsError(try ApplicationSelection(F.saved([.init(kind: .application,
            target: "Self", applicationIdentifier: "io.github.xiaodou997.VPNSplitter.FlowProbe")])))
        let apps = try ApplicationSelection(F.saved([F.rule, .init(target: "192.0.2.1/32", enabled: false)]))
        XCTAssertThrowsError(try ApplicationReview(selection: apps, installed: []))
        XCTAssertEqual(try ApplicationReview(selection: apps, installed: [F.app, F.app]).total, 1) // Same signed copy.
        var changed = F.app
        changed.verifiedCode = nil
        XCTAssertThrowsError(try ApplicationReview(selection: apps, installed: [changed]))
        XCTAssertEqual(try ApplicationReview(selection: apps, installed: [F.app]).plan(interfaceIndex: 7).applications.first?.identifier, F.id)
        XCTAssertFalse(ApplicationSplit.available)
    }

    @MainActor func testExactScopeAndKeywordDoNotExpandOnUpdate() throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        var app = ApplicationFixture.app
        app.team = "TEST"
        let id = "org.unrelated.Service"
        let one = ApplicationComponent(name: "Tool", identifier: id, code: Data(repeating: 8, count: 20), kind: "app")
        let two = ApplicationComponent(name: "Tool Beta", identifier: id, code: Data(repeating: 9, count: 20), kind: "app")
        let update = ApplicationComponent(name: "Updater", identifier: "test.update", code: Data(repeating: 10, count: 20), kind: "app")
        app.components = [one, two, update]
        let selection = try ApplicationSelection(f.document)
        var review = try ApplicationReview(selection: selection, installed: [app])
        XCTAssertEqual(review.total, 3)
        XCTAssertEqual(review.groups[0].matching("unRELATED"), [one, two])
        XCTAssertEqual(review.groups[0].matching("beta"), [two])
        review.groups[0].chosen = [two]
        let index = try review.plan(interfaceIndex: 7).sourceIndex()
        XCTAssertEqual(index.match(identifier: id, code: one.code), .unverified)
        XCTAssertEqual(index.match(identifier: id, code: two.code), .verified(owner: app.id, slot: 0))
        XCTAssertEqual(index.match(identifier: app.id, code: try XCTUnwrap(app.verifiedCode)), .unselected)
        try review.remember(in: f.defaults)
        let data = try XCTUnwrap(f.defaults.data(forKey: "applicationComponents.v2." + selection.list.uuidString))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(two.code.base64EncodedString()))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("/synthetic"))
        let newBuild = ApplicationComponent(name: two.name, identifier: id, code: Data(repeating: 13, count: 20), kind: "app")
        app.components = [one, newBuild, update]
        var next = try ApplicationReview(selection: selection, installed: [app])
        try next.restore(from: f.defaults)
        XCTAssertEqual(next.groups[0].chosen, [newBuild])
        XCTAssertThrowsError(try review.rechecked(next, interfaceIndex: 7))
        app.team = "DIFFERENT"
        var changed = try ApplicationReview(selection: selection, installed: [app])
        try changed.restore(from: f.defaults)
        XCTAssertFalse(changed.ready)
        XCTAssertThrowsError(try changed.plan(interfaceIndex: 7))
    }

    @MainActor func testConflictingSharedBinaryAndLargeMessageAreRejectedBeforeStart() throws {
        typealias F = ApplicationFixture
        let second = ExternalSavedRule(kind: .application, target: "Editor", applicationIdentifier: "editor")
        var firstApp = F.app
        let shared = ApplicationComponent(name: "Shared", identifier: "shared", code: Data(repeating: 3, count: 20), kind: "xpc")
        firstApp.components = [shared]
        let other = ExternalInstalledApplication(displayName: "Editor", signingIdentifier: "editor", bundleIdentifier: nil,
            location: URL(fileURLWithPath: "/synthetic/Editor.app"), verifiedCode: Data(repeating: 4, count: 20),
            components: [shared])
        let pair = try ApplicationSelection(F.saved([F.rule, second]))
        var review = try ApplicationReview(selection: pair, installed: [firstApp, other])
        XCTAssertNoThrow(try review.plan(interfaceIndex: 7))
        review.groups[0].chosen.insert(shared)
        XCTAssertThrowsError(try review.plan(interfaceIndex: 7))
        for i in review.groups.indices {
            let owner = review.groups[i]
            let tools = (0..<60).map { n in
                ApplicationComponent(name: "Tool", identifier: String(repeating: "A", count: 242) + ".\(i).\(n)",
                                     code: Data(repeating: UInt8(n), count: 20), kind: "app")
            }
            review.groups[i] = .init(id: owner.id, title: owner.title, owner: owner.owner, team: owner.team,
                                     candidates: tools, excluded: 0, chosen: Set(tools))
        }
        XCTAssertThrowsError(try review.plan(interfaceIndex: 7)) { error in
            guard case ApplicationSplitFailure.capacity = error else { return XCTFail("Expected byte limit") }
        }
    }

    @MainActor func testAssignmentsSwapOnlyReviewedApplicationsAndPersistSeparately() throws {
        typealias F = ApplicationFixture
        let f = F()
        defer { f.cleanup() }
        let rule = ExternalSavedRule(kind: .application, target: "Music", applicationIdentifier: "org.example.music")
        var off = ExternalSavedRule(kind: .application, target: "Off", applicationIdentifier: "org.example.off")
        off.enabled = false
        let selection = try ApplicationSelection(F.saved([F.rule, off, rule]))
        let second = ExternalInstalledApplication(displayName: rule.target, signingIdentifier: "org.example.music",
            bundleIdentifier: nil, location: URL(fileURLWithPath: "/synthetic/Music.app"),
            verifiedCode: Data(repeating: 9, count: 20))
        let original = try ApplicationReview(selection: selection, installed: [second, F.app])
        var review = original
        XCTAssertFalse(review.canExchange)
        review.groups[0].delivery = .system
        XCTAssertTrue(review.canExchange)
        let before = try review.rechecked(original, interfaceIndex: 7)
        XCTAssertEqual(before.rules.rules.map(\.applicationIdentifier), [second.id])
        XCTAssertEqual(before.applications.map(\.identifier), [F.id, second.id])
        review.exchangeGroups()
        XCTAssertEqual(review.groups.map(\.selected), original.groups.map(\.selected))
        XCTAssertEqual(try review.plan(interfaceIndex: 7).rules.rules.map(\.applicationIdentifier), [F.id])
        try review.remember(in: f.defaults)
        var loaded = original
        try loaded.restore(from: f.defaults)
        XCTAssertEqual(loaded.groups, review.groups)
        loaded.groups[0].delivery = .system
        XCTAssertFalse(loaded.ready)
        XCTAssertFalse(loaded.canExchange)
        XCTAssertThrowsError(try loaded.plan(interfaceIndex: 7))
    }

    @MainActor func testOldComponentHintsMigrateWithoutExposingNewAssignmentsToV4() throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        var original = try f.review
        let id = original.selection.list.uuidString
        let legacyKey = "applicationComponents.v1." + id
        let key = "applicationComponents.v2." + id
        var old = original.groups[0].remembered
        old.delivery = nil
        let legacy = try JSONEncoder().encode([old])
        f.defaults.set(legacy, forKey: legacyKey)
        original.groups[0].chosen.removeAll()
        try original.restore(from: f.defaults)
        XCTAssertTrue(original.ready)
        try original.remember(in: f.defaults)
        XCTAssertEqual(f.defaults.data(forKey: legacyKey), legacy)
        XCTAssertNotNil(f.defaults.data(forKey: key))
        f.defaults.set(legacy, forKey: key)
        try original.restore(from: f.defaults)
        XCTAssertFalse(original.ready)
        f.defaults.set(Data("bad".utf8), forKey: key)
        XCTAssertThrowsError(try original.restore(from: f.defaults))
    }

    @MainActor func testAChangedBuildCannotStart() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        var changed = ApplicationFixture.app
        changed.verifiedCode = Data(repeating: 17, count: 20)
        let stale = try ApplicationReview(selection: ApplicationSelection(f.document), installed: [changed])
        session.start(f.document, review: stale) { try ApplicationSelection(f.document) }
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.starts, 0)
        XCTAssertEqual(session.feedback, ApplicationSplitFailure.changed.message)
    }

    func testComponentDiscoveryFollowsOnlyCurrentAndRejectsEscapingLinks() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        let versions = app.appendingPathComponent("Contents/Frameworks/Custom.framework/Versions")
        let current = versions.appendingPathComponent("Current")
        for child in ["1/Helpers/Old.app", "2/Helpers/Network.app", "2/Helpers/Network.app/Contents/XPCServices/Nested.xpc"] {
            try manager.createDirectory(at: versions.appendingPathComponent(child), withIntermediateDirectories: true)
        }
        let outside = root.appendingPathComponent("External/Helpers/Other.app")
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        try manager.createDirectory(at: app.appendingPathComponent("Contents/Resources/tools/Service.app"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: current, withDestinationURL: versions.appendingPathComponent("2"))
        try manager.createSymbolicLink(at: versions.appendingPathComponent("2/Helpers/Escape.app"), withDestinationURL: outside)
        let selected = try ExternalApplicationCatalog.nestedBundles(in: app).map(\.lastPathComponent)
        XCTAssertEqual(Set(selected), ["Network.app", "Nested.xpc", "Service.app"])
        try manager.removeItem(at: current)
        try manager.createSymbolicLink(at: current, withDestinationURL: root.appendingPathComponent("External"))
        XCTAssertEqual(try ExternalApplicationCatalog.nestedBundles(in: app).map(\.lastPathComponent), ["Service.app"])
    }

    @MainActor func testRouteSamplesRequireBothHalvesAndIndependentSources() throws {
        let path = try ApplicationFixture.path()
        let lan = try IPv4Address("192.168.50.9").rawValue
        let vpn = try IPv4Address("10.20.0.2").rawValue
        var calls = 0
        try ApplicationDirectPath.verifyRoutes(path) { _, index in
            calls += 1
            if let index { XCTAssertEqual(index, 7); return lan }
            return vpn
        }
        XCTAssertEqual(calls, 4)
        try ApplicationDirectPath.verifyRoutes(path, scoped: true) { sample, index in
            XCTAssertEqual(sample, .upper)
            return index == nil ? vpn : lan
        }
        for sample in ApplicationDirectPath.samples {
            for bad in [nil, vpn] {
                XCTAssertThrowsError(try ApplicationDirectPath.verifyRoutes(path) { host, index in
                    if index == nil { return vpn }
                    return host == sample ? bad : lan
                })
            }
            XCTAssertThrowsError(try ApplicationDirectPath.verifyRoutes(path) { host, index in
                index == nil && host != sample ? vpn : lan
            })
        }
    }

    @MainActor func testSamplesInsideTheUsersSitesAreExpectedToLeaveDirectly() throws {
        let path = try ApplicationFixture.path(), sites = [try IPv4CIDR("223.5.5.0/24")]
        let lan = try IPv4Address("192.168.50.9").rawValue, vpn = try IPv4Address("10.20.0.2").rawValue
        try ApplicationDirectPath.verifyRoutes(path, scoped: true, sites: sites) { _, _ in lan }
        try ApplicationDirectPath.verifyRoutes(path, sites: sites) { $1 == nil && $0 == .lower ? vpn : lan }
        // Everything else must still use the original VPN.
        XCTAssertThrowsError(try ApplicationDirectPath.verifyRoutes(path, sites: sites) { _, _ in lan })
        XCTAssertThrowsError(try ApplicationDirectPath.verifyRoutes(path, sites: sites) { $1 == nil ? vpn : lan })
    }

    @MainActor func testApplicationRouteReadbackRequiresOnlyAcknowledgedScopedHosts() throws {
        let path = try ApplicationFixture.path()
        let address = try IPv4Address("223.5.5.5")
        let row = ExternalRoute(destination: try IPv4CIDR("223.5.5.5/32"),
                                gateway: path.physical.gateway.description, interface: path.link.name, flags: "UGHS2I")
        XCTAssertTrue(path.matches(path, hosts: [], sites: []))
        for flags in ["UGHS2I", "UGHS2", "UGHSI", "UGHS2IW"] {
            let next = ExternalRoute(destination: row.destination, gateway: row.gateway, interface: row.interface, flags: flags)
            let snapshot = try ExternalObservation(capturedAtUptime: 7, interfaces: [path.link, path.vpn],
                physicalPaths: [path.physical], routes: path.routes.union([next]), observedDNSServers: [])
            let actual = try ApplicationPath(snapshot, now: 7.1)
            XCTAssertEqual(actual.matches(path, hosts: [address.rawValue], sites: []), flags == "UGHS2I")
            XCTAssertEqual(actual.matches(path, hosts: [], sites: [row.destination]), flags == "UGHS2")
            XCTAssertFalse(actual.matches(path, hosts: [], sites: []))
            XCTAssertFalse(actual.matches(path, hosts: [address.rawValue + 1], sites: []))
            XCTAssertFalse(actual.matches(path, hosts: [address.rawValue], sites: [row.destination]))
        }
        XCTAssertFalse(path.matches(path, hosts: [address.rawValue], sites: []))
    }

    @MainActor func testBlockedRouteAndFailedHandshakeNeverCreateProxy() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        XCTAssertTrue(f.port.checks.isEmpty)
        for error: ApplicationSplitFailure in [.noDirectRoute, .handshake, .originalRoute] {
            f.port.pathFailure = error
            f.begin(session)
            try await f.wait(session, .idle)
            XCTAssertEqual(session.feedback, error.message)
            XCTAssertTrue(session.failed)
            XCTAssertEqual(f.port.starts, 0)
            XCTAssertEqual(f.port.stops, 0)
            XCTAssertNil(f.port.owner)
        }
        XCTAssertEqual(f.port.checks, [true, true, true])
    }

    @MainActor func testRouteLostBeforeCommitAndTrippedSessionAreRemoved() async throws {
        for lost in [true, false] {
            let f = ApplicationFixture()
            defer { f.cleanup() }
            let session = f.make()
            try await f.authorize(session)
            f.port.beforeStartReturns = { [weak f] in
                if lost { f?.port.pathFailure = .noDirectRoute } else { f?.port.trip = true }
            }
            f.begin(session)
            try await f.wait(session, .idle)
            XCTAssertEqual(f.port.checks, [true, false])
            XCTAssertEqual(f.port.starts, 1)
            XCTAssertEqual(f.port.calls, lost ? 0 : 1)
            XCTAssertEqual(f.port.stops, 1)
            XCTAssertNil(f.port.owner)
            XCTAssertEqual(session.feedback, (lost ? ApplicationSplitFailure.noDirectRoute : .repeatedFailures).message)
        }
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
        XCTAssertEqual(session.sourceHits, [1])
        XCTAssertEqual(session.components[ApplicationFixture.rule.id]?.first?.name, "Chat")
        session.stop()
        try await f.wait(session, .idle)
        XCTAssertEqual(f.port.stops, 1)
        XCTAssertTrue(session.sourceHits.isEmpty)
        XCTAssertTrue(session.components.isEmpty)
        XCTAssertNil(f.port.owner)
        XCTAssertEqual(f.make().phase, .idle)
    }

    // ADR-EX-INT-17
    @MainActor func testRunningSessionReadsTheNetworkOnlyAfterAChange() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        XCTAssertTrue(f.changes.runs.isEmpty)
        f.begin(session)
        try await f.wait(session, .running)
        let started = f.captures
        func round() async throws {
            let calls = f.port.calls
            for _ in 0..<700 where f.port.calls == calls { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(f.port.calls, calls + 1)
        }
        try await round()
        XCTAssertEqual(f.captures, started)
        XCTAssertEqual(f.port.checks.count, f.port.calls + 1) // The cheap path check still runs every round.
        f.changes.note()
        try await round()
        XCTAssertEqual(f.captures, started + 1)
        // A change that matters ends the session as before.
        f.index = 9
        f.changes.note()
        for _ in 0..<700 where session.phase != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.feedback, ApplicationSplitFailure.network.message)
        XCTAssertEqual(f.changes.runs, [true, false])
        XCTAssertNil(f.port.owner)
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

    // ADR-EX-FLOW-18
    @MainActor func testTheSystemsQuestionCanTakeLongerThanASilentServiceSession() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        f.network.needsService = true
        f.network.silence = .zero
        let session = f.make()
        try await f.authorize(session)
        let network = f.network
        func alive() -> Int { network.messages.count { $0 == "alive" } }
        var before = 0
        f.port.question = {
            before = alive()
            for _ in 0..<600 where alive() == before { try await Task.sleep(for: .milliseconds(5)) }
        }
        f.begin(session)
        for _ in 0..<800 where session.phase != .running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(session.phase, .running)
        XCTAssertGreaterThan(alive(), before)
        session.stop()
        try await f.wait(session, .idle)

        // After a stop the service may end the session by itself, also with the question open.
        var answer: CheckedContinuation<Void, Never>?
        f.port.question = { await withCheckedContinuation { answer = $0 } }
        f.begin(session)
        for _ in 0..<400 where answer == nil { try await Task.sleep(for: .milliseconds(5)) }
        session.stop()
        let stopped = alive()
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(alive(), stopped)
        XCTAssertEqual(session.phase, .stopping)
        answer?.resume()
        try await f.wait(session, .idle)
        XCTAssertNil(f.port.owner)
        XCTAssertFalse(network.marker)
    }

    // ADR-EX-FLOW-18
    @MainActor func testTheConfigurationStaysBetweenSessionsAndGoesWithAnUninstall() async throws {
        let f = ApplicationFixture()
        defer { f.cleanup() }
        let session = f.make()
        try await f.authorize(session)
        for run in 1...2 {
            f.begin(session)
            try await f.wait(session, .running)
            session.stop()
            try await f.wait(session, .idle)
            XCTAssertEqual(f.port.stops, run)
            XCTAssertNil(f.port.owner)
            XCTAssertTrue(f.port.configured)
        }
        try await session.removeConfiguration()
        XCTAssertFalse(f.port.configured)
        // A refused question ends the start and says what to do.
        f.port.question = { throw ApplicationSplitFailure.configurationRefused }
        f.begin(session)
        try await f.wait(session, .idle)
        XCTAssertEqual(session.feedback, ApplicationSplitFailure.configurationRefused.message)
        XCTAssertFalse(SplitSwitch.passing(ApplicationSplitFailure.configurationRefused))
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
        session.start(f.document, review: try f.review) { try ApplicationSelection(ApplicationFixture.saved([ApplicationFixture.rule])) }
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
