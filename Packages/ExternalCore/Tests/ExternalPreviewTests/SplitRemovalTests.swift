// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import AppCore
import ExternalCore
@testable import ExternalPreview
@testable import ProviderConfiguration

/// A whole product on synthetic parts, with data in a folder of its own. Nothing here can
/// reach the system, the Keychain or the saved data of an installed app.
@MainActor private final class Installed {
    let base = ApplicationFixture()
    let root: URL
    let secrets = SavedItems(), own = SavedItems(), port = ConnectionPort()
    let product: SplitProduct
    let folders: [URL]
    private(set) var serviceRemovals = 0
    var serviceError: (any Error)?
    let connection: ProfileDraft
    let items = LoginItems()

    init() async throws {
        root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        folders = ["Lists", "Drafts"].map { [root] in root.appendingPathComponent(SplitData.prefix + $0, isDirectory: true) }
        let lists = SplitListModel(store: SplitListStore(directory: folders[0]))
        var environment = base.network.environment
        var removal: (() throws -> Void)?
        environment.remove = { try removal?() }
        let routes = RouteSession(environment)
        let split = ApplicationSplit(port: base.port, defaults: base.defaults, changes: nil, routes: routes,
                                     resolve: { try ApplicationReview(selection: $0, installed: [ApplicationFixture.app]) })
        let sites = SiteSplit(routes: routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let pace = SplitSwitch.Pace(retries: [.milliseconds(20)], settle: .milliseconds(1), look: .milliseconds(50),
                                    approval: .milliseconds(5), approvalLimit: .milliseconds(200))
        let power = SplitSwitch(split: split, sites: sites, pace: pace, workspace: { try await lists.confirmed(.except) }, watch: { _ in })
        let files = ManagedConfigurationFiles(backend: secrets, own: own), port = port
        let tunnel = ManagedConnection(enabled: true, files: files, openPort: { port }, otherVPN: { false }, allowExtension: { _ in }, defaults: base.defaults)
        let connections = ConnectionLibrary(drafts: ConnectionDrafts(directory: folders[1]), files: files, defaults: base.defaults)
        product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel, connections: connections, lists: lists,
                               data: .init(folders: folders + [root.appendingPathComponent(SplitData.prefix + "Never")], defaults: base.defaults, domain: base.suite),
                               login: LoginStart(items.system, defaults: base.defaults), defaults: base.defaults)
        let config = """
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = vpn.example.com:51820
        AllowedIPs = 0.0.0.0/0
        """
        var draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try ManagedWireGuardInput.inspectConfiguration(Data(config.utf8))
        connection = draft
        removal = { [unowned self] in
            if let serviceError { throw serviceError }
            serviceRemovals += 1
        }
        try await until { !lists.busy && lists.lists != nil && !connections.busy }
        try await connections.add(draft, file: Data(config.utf8))
        try product.editor.add([ApplicationFixture.app]); try await until { !lists.busy }
        try product.editor.add("9.9.9.9"); try await until { !lists.busy }
        base.defaults.set("kept by the app", forKey: "anything")
    }
    func cleanup() { base.cleanup(); try? FileManager.default.removeItem(at: root) }
    func until(_ line: UInt = #line, _ done: () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), product.summary.title, line: line)
    }
    func remove(erasing: Bool, _ line: UInt = #line) async throws {
        product.removal.start(erasing: erasing)
        XCTAssertTrue(product.removal.locked, line: line)
        try await until(line) { product.removal.phase != .running }
    }
    var saved: [Bool] { folders.map { FileManager.default.fileExists(atPath: $0.path) } }
}

@MainActor
final class SplitRemovalTests: XCTestCase {
    func testARunningSplitIsEndedFirstAndTheListStays() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        let product = mac.product
        product.login.set(true); XCTAssertEqual(mac.items.status, .enabled)
        product.turn(.except)
        try await mac.until { product.power.state == .on && product.sites.phase == .running }
        XCTAssertTrue(mac.base.network.marker)
        try await mac.remove(erasing: false)
        XCTAssertEqual(product.removal.phase, .finished)
        XCTAssertEqual(product.removal.states, [.session: .done, .configurations: .done, .networkExtension: .done, .service: .done, .data: .kept])
        XCTAssertFalse(mac.base.network.marker); XCTAssertNil(mac.base.port.owner); XCTAssertFalse(mac.base.port.configured)
        XCTAssertEqual(mac.port.removals, 1); XCTAssertEqual(mac.serviceRemovals, 1)
        XCTAssertEqual(mac.items.status, .notRegistered); XCTAssertFalse(product.login.isOn) // Nothing opens it after the next login.
        XCTAssertEqual(product.split.extensionStatus, .missing)
        XCTAssertEqual(mac.saved, [true, true]); XCTAssertEqual(mac.secrets.items.count, 1)
        // The window cannot bring anything back; leaving works.
        XCTAssertEqual(product.summary.title, "已卸载"); XCTAssertFalse(product.switchable)
        XCTAssertFalse(product.editable || product.switchable)
        product.turn(.except); XCTAssertNil(product.current)
        product.removal.start(erasing: true); XCTAssertEqual(product.removal.phase, .finished)
        XCTAssertEqual(product.mayQuit(ask: { XCTFail(); return false }, go: {}), .terminateNow)
    }

    func testAConnectionIsEndedAndEverythingSavedCanGo() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        let product = mac.product
        product.look(at: .wireGuard)
        product.turn(.except)
        try await mac.until { mac.port.deliveries == 1 }
        mac.port.become(.connected)
        product.removal.start(erasing: true)
        try await mac.until { mac.port.cancels > 0 }
        XCTAssertEqual(mac.port.removals, 0) // Not before the system reports the end.
        XCTAssertEqual(mac.saved, [true, true])
        mac.port.become(.idle)
        try await mac.until { product.removal.phase != .running }
        XCTAssertEqual(product.removal.phase, .finished); XCTAssertEqual(product.removal.states[.data], .done)
        XCTAssertEqual(mac.port.removals, 1)
        XCTAssertEqual(mac.saved, [false, false]); XCTAssertTrue(mac.secrets.items.isEmpty)
        XCTAssertNil(mac.base.defaults.string(forKey: "anything"))
    }

    /// The service is the only one that can undo a route, so it is not taken away.
    func testWithoutAConfirmedEndNothingElseIsTouched() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        let product = mac.product
        mac.base.network.keepsRowsAtTheEnd = true
        product.turn(.except)
        try await mac.until { product.power.state == .on && product.sites.phase == .running }
        mac.base.network.auditFails = true
        try await mac.remove(erasing: true)
        XCTAssertEqual(product.removal.phase, .stopped)
        guard case .failed(let reason) = product.removal.states[.session] else { return XCTFail() }
        XCTAssertTrue(reason.contains("都没有动"))
        XCTAssertEqual(SplitRemoval.Step.allCases.dropFirst().map { product.removal.states[$0] }, Array(repeating: .waiting, count: 4))
        XCTAssertEqual(mac.serviceRemovals, 0); XCTAssertEqual(mac.saved, [true, true]); XCTAssertEqual(mac.secrets.items.count, 1)
        // The app is still there and shows what is left.
        XCTAssertFalse(product.removal.locked); XCTAssertTrue(product.summary.recovers)
        mac.base.network.auditFails = false
        try await mac.remove(erasing: true)
        XCTAssertEqual(product.removal.phase, .finished); XCTAssertEqual(mac.saved, [false, false])
    }

    func testARefusalStopsAndTheAppGoesOn() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        let product = mac.product
        mac.base.port.onDeactivate = { throw ApplicationSplitFailure.cancelled }
        try await mac.remove(erasing: true)
        XCTAssertEqual(product.removal.phase, .stopped)
        XCTAssertEqual(product.removal.states[.service], .waiting); XCTAssertEqual(product.removal.states[.data], .waiting)
        XCTAssertEqual(mac.serviceRemovals, 0); XCTAssertEqual(mac.saved, [true, true])
        product.removal.reset(); XCTAssertEqual(product.removal.phase, .idle)
        product.turn(.except)
        try await mac.until { product.power.state == .on }
        product.turn(.off)
        try await mac.until { product.current == nil }
    }

    /// Other problems do not keep the rest, but what cannot be undone waits for all of it.
    func testAPartThatStaysIsNamedAndTheDataWaits() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        let product = mac.product
        mac.port.removeError = .publicationUnconfirmed
        mac.base.port.owner = UUID() // A configuration of this app that no session remembers.
        mac.base.port.onDeactivate = { true }
        try await mac.remove(erasing: true)
        XCTAssertEqual(product.removal.phase, .stopped); XCTAssertNil(mac.base.port.owner)
        guard case .failed(let reason) = product.removal.states[.configurations] else { return XCTFail() }
        XCTAssertTrue(reason.contains("系统设置 → VPN"))
        XCTAssertEqual(product.removal.states[.networkExtension], .afterRestart); XCTAssertEqual(product.removal.states[.service], .done)
        XCTAssertEqual(product.removal.states[.data], .waiting); XCTAssertEqual(mac.saved, [true, true])
        mac.port.removeError = nil
        try await mac.remove(erasing: true)
        XCTAssertEqual(product.removal.phase, .finished); XCTAssertTrue(product.removal.needsRestart); XCTAssertFalse(product.removal.keepsData)
        XCTAssertEqual(mac.saved, [false, false])
    }

    func testAServiceThatStaysIsReportedAndAnotherAppIsNamed() async throws {
        let mac = try await Installed(); defer { mac.cleanup() }
        mac.serviceError = RouteServiceErrorForTests.value
        mac.items.status = .enabled
        try await mac.remove(erasing: false)
        XCTAssertEqual(mac.items.status, .notRegistered) // One that stays does not keep the other.
        guard case .failed(let reason) = mac.product.removal.states[.service] else { return XCTFail() }
        XCTAssertTrue(reason.contains("登录项与扩展")); XCTAssertTrue(mac.product.removal.keepsData)
        XCTAssertTrue(SplitRemoval.message(.configurations, ManagedTransferError.busy).contains("另一个 VPN Splitter"))
        mac.serviceError = nil; mac.items.status = .enabled; mac.items.error = RouteServiceErrorForTests.value
        try await mac.remove(erasing: false)
        XCTAssertEqual(mac.product.removal.phase, .stopped); XCTAssertEqual(mac.serviceRemovals, 1)
        mac.items.error = nil
        try await mac.remove(erasing: false)
        XCTAssertEqual(mac.product.removal.phase, .finished); XCTAssertEqual(mac.items.status, .notRegistered)
        for step in SplitRemoval.Step.allCases { XCTAssertFalse(SplitRemoval.message(step, RouteServiceErrorForTests.value).isEmpty) }
    }

    func testOnlyRealFoldersOfThisAppAreDeleted() async throws {
        let manager = FileManager.default, root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let mine = root.appendingPathComponent(SplitData.prefix + "Lists"), other = root.appendingPathComponent("Other")
        for folder in [mine, other] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("file"))
        }
        let link = root.appendingPathComponent(SplitData.prefix + "Link"), file = root.appendingPathComponent(SplitData.prefix + "File")
        try manager.createSymbolicLink(at: link, withDestinationURL: other); try Data().write(to: file)
        let suite = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "kept")
        defaults.set(false, forKey: "splitWebRecognition")
        for folder in [link, other, file] {
            do { try await SplitData(folders: [folder], defaults: defaults, domain: suite).remove(nil); XCTFail(folder.lastPathComponent) }
            catch { XCTAssertEqual(error as? SplitRemoval.Failure, .data) }
        }
        XCTAssertTrue(manager.fileExists(atPath: other.appendingPathComponent("file").path)); XCTAssertTrue(defaults.bool(forKey: "kept"))
        // A link inside a folder of ours goes, what it points to does not.
        try manager.createSymbolicLink(at: mine.appendingPathComponent("link"), withDestinationURL: other)
        try await SplitData(folders: [mine, root.appendingPathComponent(SplitData.prefix + "Missing")], defaults: defaults, domain: suite).remove(nil)
        XCTAssertFalse(manager.fileExists(atPath: mine.path)); XCTAssertFalse(defaults.bool(forKey: "kept"))
        XCTAssertNil(defaults.object(forKey: "splitWebRecognition"))
        XCTAssertTrue(manager.fileExists(atPath: other.appendingPathComponent("file").path))
    }

    /// Fixed names only: what a development build saved under another one is not listed.
    func testTheFoldersOfTheProduct() {
        XCTAssertEqual(ManagedAppFolder.names("io.github.xiaodou997.VPNSplitter.FlowProbe"),
                       ["io.github.xiaodou997.VPNSplitter.FlowProbe.openvpn", "io.github.xiaodou997.VPNSplitter.FlowProbe.managed"])
        XCTAssertEqual(SplitData.lists(product: true)?.lastPathComponent, SplitData.prefix + "ExternalProfiles")
        XCTAssertEqual(SplitData.drafts(product: true)?.lastPathComponent, SplitData.prefix + "ConnectionDrafts")
        // A development build has no access to them.
        XCTAssertEqual(SplitData.lists()?.lastPathComponent, SplitData.prefix + "Preview.ExternalProfiles")
        XCTAssertEqual(SplitData.drafts()?.lastPathComponent, SplitData.prefix + "Preview.ConnectionDrafts")
    }
}

private enum RouteServiceErrorForTests: Error { case value }
#endif

#if os(macOS)
extension SplitRemovalTests {
    @MainActor func testGuardRemovalFailurePreservesExtensionAndRecoveryData() async throws {
        var seen: [SplitRemoval.Step] = []
        let removal = SplitRemoval { step in
            seen.append(step)
            if step == .configurations { throw SplitRemoval.Failure.guardConfiguration }
            return false
        }
        removal.start(erasing: true)
        for _ in 0..<100 where removal.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(seen, [.session, .configurations])
        XCTAssertTrue(removal.phase == .stopped)
    }
}
#endif
