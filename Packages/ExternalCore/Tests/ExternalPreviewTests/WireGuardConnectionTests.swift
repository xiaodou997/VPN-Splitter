// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import XCTest
import AppCore
import ExternalCore
@testable import ProviderConfiguration
@testable import ExternalPreview

private final class Items: ManagedConfigurationFileBackend, @unchecked Sendable {
    var items: [String: Data] = [:]
    func value(account: String) throws -> Data? { items[account] }
    func store(account: String, value: Data) throws { items[account] = value }
    func remove(account: String) throws { items[account] = nil }
}

@MainActor
private final class Port: WireGuardPort {
    var selectedProfile: ManagedProfileDescriptor?
    var state = ManagedTunnelState.idle
    var changed: (@MainActor () -> Void)?
    var saves = 0, deliveries = 0, cancels = 0
    var saved: Data?
    var refreshError: ManagedTransferError?
    var deliveryError: ManagedTransferError?
    var beforeCommit: (() -> Void)?
    var answers = false
    var reason: ManagedRunFailure?
    var applications: [ManagedApplicationRule] = [], selected: [ManagedApplicationRule] = []
    var releases = 0
    var releaseError: ManagedTransferError?
    func select(_ applications: [ManagedApplicationRule]) -> Bool {
        selected = applications
        return selectedProfile != nil && applications == self.applications
    }
    func releaseApplications() async throws {
        if let releaseError { throw releaseError }
        releases += 1
    }
    func refresh() async throws { if let refreshError { throw refreshError } }
    func save(configuration: Data, policyArchive: Data, binding: ManagedDraftBinding?) async throws {
        let binding = try XCTUnwrap(binding)
        try binding.check(ManagedWireGuardInput.prepare(configuration: configuration, policyArchive: policyArchive))
        saves += 1; saved = configuration; applications = selected
        selectedProfile = try ManagedProfileDescriptor(profileID: binding.draft, credentialID: UUID(),
            policyRevision: binding.revision, generation: UInt64(saves))
    }
    func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                 revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID {
        XCTAssertEqual(purpose, .run); XCTAssertTrue(binding.matches(selectedProfile))
        beforeCommit?()
        if let deliveryError { throw deliveryError }
        try await revalidate()
        deliveries += 1; state = .connecting
        return UUID()
    }
    func handshakeObserved() async throws -> Bool { answers }
    func lastFailure() async -> ManagedRunFailure? { reason }
    func cancel() { cancels += 1; if state != .idle { become(.stopping) } }
    func become(_ next: ManagedTunnelState) { state = next; changed?() }
}

@MainActor
final class WireGuardConnectionTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var source: ConnectionSelection!
    private var draft: ProfileDraft!
    private let items = Items()
    private let port = Port()
    private var otherVPN = false
    private var extensionAsks = false
    private var extensionError: (any Error)?
    private var defaults: UserDefaults!
    private var network = NetworkDefaults(interface: "en0", resolvers: ["192.0.2.1"])
    private let config = """
    [Interface]
    PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
    Address = 10.250.0.2/32
    DNS = 192.0.2.55
    [Peer]
    PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
    Endpoint = vpn.example.com:51820
    AllowedIPs = 0.0.0.0/0, ::/0
    """

    private func wait(_ what: String = #function, _ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out: \(what)")
        throw ManagedTransferError.expired
    }
    private func prepare(keepingFile: Bool = true) async throws -> WireGuardConnection {
        // WorkspaceLease deliberately rejects symlink ancestors such as /var.
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        suite = UUID().uuidString
        let files = ManagedConfigurationFiles(backend: items)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        source = ConnectionSelection(drafts: ConnectionDrafts(directory: root), files: files, defaults: defaults)
        draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try ManagedWireGuardInput.inspectConfiguration(Data(config.utf8))
        _ = try await source.add(draft, file: keepingFile ? Data(config.utf8) : nil)
        try await wait { !self.source.locked }
        try await addRule("10.20.1.8")
        return open()
    }
    private func open() -> WireGuardConnection {
        WireGuardConnection(enabled: true, files: source.files, openPort: { self.port }, otherVPN: { self.otherVPN }, allowExtension: { asking in
            if self.extensionAsks { asking() }
            if let error = self.extensionError { throw error }
            if self.extensionAsks { try await Task.sleep(for: .milliseconds(100)) }
        }, programs: { workspace in
            try XCTUnwrap(workspace.selected).enabledRules.map {
                if $0.target == "Unsigned" { throw ApplicationSplitFailure.missing }
                return try XCTUnwrap(ManagedApplicationRule(identifier: $0.applicationIdentifier!, requirement: "identifier \($0.target)"))
            }
        }, network: { self.network }, defaults: defaults)
    }
    private func addRule(_ target: String) async throws {
        try XCTUnwrap(source.selected?.rules).insert([ExternalRuleTransfer.target(target)])
        try await wait { !self.source.locked && self.source.canReview }
    }
    private func clean() {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testOnePressConnectsAndOneDisconnects() async throws {
        let link = try await prepare(); defer { clean() }
        extensionAsks = true
        link.connect(source)
        XCTAssertTrue(link.locked)
        try await wait { link.phase == .authorizing }
        try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saved, Data(config.utf8)); XCTAssertEqual(port.saves, 1)
        port.become(.connected)
        XCTAssertEqual(link.phase, .connected); XCTAssertEqual(link.status, "等待服务器回应")
        port.answers = true
        try await wait { link.answered }
        XCTAssertEqual(link.status, "已连接")
        // A lost network is not an end, and coming back needs nothing from the user.
        port.become(.waiting); XCTAssertTrue(link.running); XCTAssertEqual(link.status, "网络中断，恢复后自动继续")
        port.become(.connected); XCTAssertEqual(link.status, "已连接")
        link.stop(); link.stop()
        XCTAssertEqual(port.cancels, 1); XCTAssertEqual(link.phase, .stopping)
        port.become(.idle)
        XCTAssertEqual(link.phase, .idle)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(link.feedback)
        // Unchanged rules are not written again; changed ones are, without the original file.
        extensionAsks = false
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 1)
        port.become(.connected); link.stop(); port.become(.idle)
        try await addRule("10.20.2.0/24")
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 2); XCTAssertEqual(port.deliveries, 3)
    }

    func testNothingStartsNextToAnotherVPN() async throws {
        let link = try await prepare(); defer { clean() }
        otherVPN = true
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.otherVPN.message)
        XCTAssertEqual(port.saves, 0)
        // It appears at the last moment.
        otherVPN = false; port.beforeCommit = { self.otherVPN = true }
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.otherVPN.message)
        XCTAssertEqual(port.deliveries, 0)
    }

    func testAnOlderConnectionAsksForItsFileOnceAndRefusesAnother() async throws {
        let link = try await prepare(keepingFile: false); defer { clean() }
        link.connect(source); try await wait { !link.locked }
        XCTAssertTrue(link.needsFile); XCTAssertEqual(port.saves, 0)
        let wrong = root.appendingPathComponent("wrong.conf"), right = root.appendingPathComponent("right.conf")
        try Data(config.replacingOccurrences(of: "10.250.0.2", with: "10.250.0.3").utf8).write(to: wrong)
        try Data(config.utf8).write(to: right)
        link.supply(wrong, source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.differentFile.message); XCTAssertTrue(items.items.isEmpty)
        link.supply(right, source); try await wait { link.phase == .connecting }
        XCTAssertEqual(items.items[draft.id.uuidString], Data(config.utf8)); XCTAssertFalse(link.needsFile)
    }

    func testReasonsReachTheUserAndAFailedStartWritesTheCopyAgain() async throws {
        let link = try await prepare(); defer { clean() }
        port.reason = .serverName
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertEqual(link.feedback, WireGuardConnection.message(.serverName)); XCTAssertTrue(link.failed)
        port.reason = nil
        link.connect(source); XCTAssertNil(link.feedback); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 2)
        port.become(.connected); port.become(.stopping); port.become(.idle)
        try await wait { link.feedback != nil }
        XCTAssertFalse(link.failed) // Ended from System Settings, not an error.
        port.deliveryError = .connectionClosed
        link.connect(source); try await wait { !link.locked }
        XCTAssertTrue(link.failed)
        port.deliveryError = nil; port.refreshError = .selectionChanged
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.foreign.message)
        extensionError = ApplicationSplitFailure.restart
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ApplicationSplitFailure.restart.message)
    }

    func testCancellingBeforeTheSystemStartsLeavesNothingBehind() async throws {
        let link = try await prepare(); defer { clean() }
        extensionAsks = true
        link.connect(source); try await wait { link.phase == .authorizing }
        link.stop(); try await wait { !link.locked }
        XCTAssertNil(link.feedback); XCTAssertEqual(port.saves, 0); XCTAssertEqual(port.cancels, 0)
        extensionAsks = false; port.beforeCommit = { link.stop() }
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(port.deliveries, 0); XCTAssertNil(link.feedback)
    }

    func testTheOtherDirectionKeepsBothListsAndNeedsNoRule() async throws {
        let link = try await prepare(); defer { clean() }
        source.choose(.wireGuardBypass)
        try await wait { !self.source.locked && self.source.canReview }
        XCTAssertEqual(source.selected?.rules.mode, .wireGuardBypass)
        XCTAssertTrue(try XCTUnwrap(source.selected?.rules).editor.workspace.profiles.isEmpty)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 1)
        port.become(.connected); link.stop(); port.become(.idle)
        try await addRule("192.0.2.9")
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 2)
        port.become(.connected); link.stop(); port.become(.idle)
        source.choose(.wireGuard)
        try await wait { !self.source.locked && self.source.canReview }
        XCTAssertEqual(source.selected?.rules.editor.draft?.enabledRules.map(\.target), ["10.20.1.8/32"])
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 3)
    }

    private func chooseApplications(_ names: String...) async throws {
        source.choose(.wireGuardApplications)
        try await wait { !self.source.locked }
        try XCTUnwrap(source.selected?.rules).insert(names.map {
            ExternalSavedRule(kind: .application, target: $0, applicationIdentifier: "com.example." + $0)
        })
        try await wait { !self.source.locked && self.source.canReview }
    }

    func testSelectedApplicationsAreHandedOverAndReleasedWithTheTunnel() async throws {
        let link = try await prepare(); defer { clean() }
        try await chooseApplications("Mail", "Browser")
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.applications.map(\.identifier), ["com.example.Mail", "com.example.Browser"])
        port.become(.connected); XCTAssertEqual(link.phase, .connected)
        link.stop(); port.become(.idle)
        XCTAssertEqual(link.phase, .stopping) // The applications are still held back.
        try await wait { !link.locked }
        XCTAssertEqual(port.releases, 1); XCTAssertNil(link.feedback)
        // An unchanged list is not written again. Addresses never need a release.
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 1)
        port.become(.connected); port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertEqual(port.releases, 2); XCTAssertFalse(link.failed)
        source.choose(.wireGuard); try await wait { !self.source.locked && self.source.canReview }
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.applications, []); XCTAssertEqual(port.saves, 2)
        port.become(.connected); link.stop(); port.become(.idle)
        XCTAssertEqual(link.phase, .idle); XCTAssertEqual(port.releases, 2)
    }

    func testApplicationsAreReleasedAfterAFailedStartACrashAndWhenQuitting() async throws {
        var link = try await prepare(); defer { clean() }
        try await chooseApplications("Mail")
        port.deliveryError = .connectionClosed
        link.connect(source); try await wait { !link.locked }
        XCTAssertTrue(link.failed); XCTAssertEqual(port.releases, 1)
        port.deliveryError = nil
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.connected)
        port.state = .idle // This app ended without seeing it.
        link = open()
        XCTAssertFalse(link.phase == .idle)
        try await wait { !link.locked }
        XCTAssertEqual(port.releases, 2); XCTAssertNil(link.feedback)
        link = open(); XCTAssertEqual(link.phase, .idle)

        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.connected)
        var left = 0
        XCTAssertTrue(link.stop { left += 1 }); XCTAssertEqual(left, 0)
        port.releaseError = .publicationUnconfirmed
        port.become(.idle); try await wait { left == 1 }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.held.message)
        XCTAssertFalse(link.stop { left += 1 }) // The app may leave now, and tries again next time.
        port.releaseError = nil; link = open()
        try await wait { !link.locked }
        XCTAssertEqual(port.releases, 3)
    }

    func testATunnelForApplicationsThatTakesEverythingIsEnded() async throws {
        let link = try await prepare(); defer { clean() }
        try await chooseApplications("Mail")
        for taken in [NetworkDefaults(interface: "utun7", resolvers: network.resolvers),
                      NetworkDefaults(interface: "en0", resolvers: ["192.0.2.55"])] {
            let own = network
            link.connect(source); try await wait { link.phase == .connecting }
            network = taken
            port.become(.connected)
            XCTAssertEqual(link.phase, .stopping)
            port.become(.idle); try await wait { !link.locked }
            XCTAssertEqual(link.feedback, WireGuardConnection.Failure.everyone.message); XCTAssertTrue(link.failed)
            network = own
        }
        XCTAssertEqual(port.cancels, 2); XCTAssertEqual(port.releases, 2)
        // Another Wi-Fi in the same moment is not that.
        link.connect(source); try await wait { link.phase == .connecting }
        network = .init(interface: "en1", resolvers: ["192.0.2.2"])
        port.become(.connected); XCTAssertEqual(link.phase, .connected)
    }

    func testAnApplicationWithoutAProvenIdentityStartsNothing() async throws {
        let link = try await prepare(); defer { clean() }
        try await chooseApplications("Unsigned")
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, WireGuardConnection.Failure.applications.message)
        XCTAssertEqual(port.saves, 0); XCTAssertEqual(port.releases, 0)
    }

    func testRemovingAConnectionRemovesItsKeys() async throws {
        _ = try await prepare(); defer { clean() }
        XCTAssertEqual(items.items.count, 1)
        let rules = try XCTUnwrap(source.selected?.rules)
        XCTAssertFalse(rules.editor.workspace.profiles.isEmpty)
        var second = ProfileDraft(name: "Second")
        second.wireGuard = draft.wireGuard
        _ = try await source.add(second, file: Data(config.utf8))
        try await wait { !self.source.locked }
        XCTAssertEqual(items.items.count, 2)
        _ = try await source.remove(second.id)
        XCTAssertEqual(Array(items.items.keys), [draft.id.uuidString])
    }
}
#endif
