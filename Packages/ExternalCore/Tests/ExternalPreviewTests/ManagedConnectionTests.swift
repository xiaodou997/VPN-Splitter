// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import XCTest
import AppCore
import ExternalCore
@testable import ProviderConfiguration
@testable import ExternalPreview

final class SavedItems: ManagedConfigurationFileBackend, @unchecked Sendable {
    var items: [String: Data] = [:]
    func value(account: String) throws -> Data? { items[account] }
    func store(account: String, value: Data) throws { items[account] = value }
    func remove(account: String) throws { items[account] = nil }
    func removeConnections() throws { items = [:] }
}

@MainActor
final class ConnectionPort: ManagedConnectionPort {
    var selectedProfile: ManagedProfileDescriptor?
    var state = ManagedTunnelState.idle
    var changed: (@MainActor () -> Void)?
    var saves = 0, deliveries = 0, cancels = 0
    var saved: Data?
    var refreshError: ManagedTransferError?
    var deliveryError: ManagedTransferError?
    var beforeCommit: (() -> Void)?
    var answers = false, sites: [ManagedSiteState] = [], server: Int?, traffic = ManagedTraffic(), reports = 0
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
        try binding.check(CheckedManagedInput.prepare(binding.kind, configuration: configuration, policyArchive: policyArchive))
        saves += 1; saved = configuration; applications = selected
        selectedProfile = try ManagedProfileDescriptor(profileID: binding.draft, credentialID: UUID(),
            policyRevision: binding.revision, generation: UInt64(saves), kind: binding.kind)
    }
    func holds(_ configuration: Data) async -> Bool { saved == configuration }
    func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                 revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID {
        XCTAssertEqual(purpose, .run); XCTAssertTrue(binding.matches(selectedProfile))
        beforeCommit?()
        if let deliveryError { throw deliveryError }
        try await revalidate()
        deliveries += 1; state = .connecting
        return UUID()
    }
    func report() async throws -> ManagedRunReport {
        reports += 1
        guard state == .connected else { throw ManagedTransferError.connectionClosed }
        return .init(answered: answers, server: server, traffic: traffic, sites: sites)
    }
    func lastFailure() async -> ManagedRunFailure? { reason }
    func cancel() { cancels += 1; if state != .idle { become(.stopping) } }
    func become(_ next: ManagedTunnelState) { state = next; changed?() }
    var removals = 0
    var removeError: ManagedTransferError?
    func remove() async throws {
        if let removeError { throw removeError }
        XCTAssertEqual(state, .idle)
        removals += 1; selectedProfile = nil; saved = nil
    }
}

/// Saved connections with both lists, and what the window would connect with.
@MainActor
final class ConnectionDesk {
    let library: ConnectionLibrary
    let lists: SplitListModel
    var kind = ManagedProtocol.wireGuard
    var way = SplitWay.only
    init(_ root: URL, _ files: ManagedConfigurationFiles?, _ defaults: UserDefaults) {
        library = ConnectionLibrary(drafts: ConnectionDrafts(directory: root), files: files, defaults: defaults)
        lists = SplitListModel(store: SplitListStore(directory: root.appendingPathComponent("lists")))
    }
    var ready: Bool { !library.busy && !lists.busy && lists.lists != nil }
    var draft: ProfileDraft? { library.current(kind) }
    var editor: RuleListEditor { .init(lists: lists, way: way, source: .init(kind), metadata: draft.flatMap(ManagedConnectionMetadata.init)) }
    func run() throws -> ManagedRun { try ManagedRun(XCTUnwrap(draft), way, XCTUnwrap(lists.lists)) }
}
extension ManagedConnection {
    @MainActor func connect(_ desk: ConnectionDesk) {
        guard let run = try? desk.run() else { return XCTFail("The list cannot be used.") }
        connect(run) { guard try await desk.lists.confirmed()[run.way].rules == run.list?.list.rules ?? [] else { throw ManagedRun.Failure.changed } }
    }
}

@MainActor
final class ManagedConnectionTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var source: ConnectionDesk!
    private var draft: ProfileDraft!
    private let items = SavedItems(), own = SavedItems()
    private let port = ConnectionPort()
    private let programs = FakeApplicationPort()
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
    private func prepare(keepingFile: Bool = true) async throws -> ManagedConnection {
        // WorkspaceLease deliberately rejects symlink ancestors such as /var.
        root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        suite = UUID().uuidString
        let files = ManagedConfigurationFiles(backend: items, own: own)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        source = ConnectionDesk(root, files, defaults)
        try await wait { self.source.ready }
        draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try ManagedWireGuardInput.inspectConfiguration(Data(config.utf8))
        try await source.library.add(draft, file: keepingFile ? Data(config.utf8) : nil)
        try await addRule("10.20.1.8")
        return open()
    }
    private func open() -> ManagedConnection {
        ManagedConnection(enabled: true, files: source.library.files, openPort: { self.port }, otherVPN: { self.otherVPN }, allowExtension: { asking in
            if self.extensionAsks { asking() }
            if let error = self.extensionError { throw error }
            if self.extensionAsks { try await Task.sleep(for: .milliseconds(100)) }
        }, installed: { list in
            try list.enabledRules.map {
                if $0.target == "Unsigned" { throw ApplicationSplitFailure.missing }
                return try XCTUnwrap(ManagedApplicationRule(identifier: $0.applicationIdentifier!, requirement: "identifier \($0.target)"))
            }
        }, programs: TunnelApplications(port: programs, defaults: defaults, pace: .init(retries: [.milliseconds(20)]), beat: .milliseconds(5)) {
            try ApplicationReview(selection: $0, installed: [ApplicationFixture.app])
        }, network: { self.network }, defaults: defaults)
    }
    private func addRule(_ target: String) async throws {
        try source.editor.add(target)
        try await wait { self.source.ready }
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
        XCTAssertEqual(link.phase, .connected)
        port.answers = true
        try await wait { link.answered }
        // A lost network is not an end, and coming back needs nothing from the user.
        port.become(.waiting); XCTAssertTrue(link.running)
        port.become(.connected)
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

    func testTheDetailsStartWithTheFirstAnswerAndAreOnlyFollowedWhileSeen() async throws {
        let link = try await prepare(); defer { clean() }
        link.connect(source); try await wait { link.phase == .connecting }
        port.traffic = .init(sent: 148); port.become(.connected)
        try await wait { self.port.reports > 0 }
        XCTAssertNil(link.details) // Not connected before the server has answered.
        port.answers = true; port.traffic = .init(sent: 300, received: 92)
        try await wait { link.details != nil }
        let first = try XCTUnwrap(link.details)
        XCTAssertEqual(first.server, "vpn.example.com"); XCTAssertEqual(first.traffic, .init(sent: 300, received: 92))
        // Nobody looks: nothing is asked.
        port.traffic = .init(sent: 500, received: 5000); let asked = port.reports
        try await Task.sleep(for: .milliseconds(1200)); XCTAssertEqual(port.reports, asked); XCTAssertEqual(link.details, first)
        link.watched = true
        try await wait { link.details?.traffic.received == 5000 }
        // Lost and back: the numbers stay meanwhile, and the time goes on.
        port.become(.waiting); XCTAssertEqual(link.details?.traffic.sent, 500)
        port.traffic = .init(sent: 501, received: 5001); port.become(.connected)
        try await wait { link.details?.traffic.received == 5001 }
        XCTAssertEqual(link.details?.since, first.since)
        link.watched = false; try await Task.sleep(for: .milliseconds(2200))
        let last = port.reports
        try await Task.sleep(for: .milliseconds(2200)); XCTAssertEqual(port.reports, last)
        link.stop(); port.become(.idle); XCTAssertNil(link.details)
        link.watched = true; try await Task.sleep(for: .milliseconds(50)); XCTAssertEqual(port.reports, last)
        // The next one starts again.
        port.traffic = .init(); link.connect(source); try await wait { link.phase == .connecting }
        port.become(.connected); try await wait { link.details != nil }
        XCTAssertGreaterThan(try XCTUnwrap(link.details).since, first.since); XCTAssertEqual(link.details?.traffic, .init())
    }
    func testTheServerIsNamedOnlyWhereItIsKnown() throws {
        func openVPN(_ hosts: String...) throws -> ProfileDraft {
            let text = "client\nauth-user-pass\n<ca>\n-----BEGIN CERTIFICATE-----\nU1lOVEhFVElD\n-----END CERTIFICATE-----\n</ca>\n" +
                hosts.map { "remote \($0) 1194\n" }.joined()
            var draft = ProfileDraft(name: "x"); draft.openVPN = try XCTUnwrap(OpenVPNImport.read(Data(text.utf8)).profile).metadata
            return draft
        }
        let several = try openVPN("a.example.com", "b.example.com")
        XCTAssertEqual(ConnectionDetails.server(several, place: 1), "b.example.com")
        XCTAssertNil(ConnectionDetails.server(several, place: 2)); XCTAssertNil(ConnectionDetails.server(several, place: nil))
        XCTAssertEqual(ConnectionDetails.server(try openVPN("a.example.com"), place: nil), "a.example.com")
        var draft = ProfileDraft(name: "x")
        XCTAssertNil(ConnectionDetails.server(draft, place: nil))
        func peer(_ byte: UInt8, _ host: String, _ range: String) -> String {
            "[Peer]\nPublicKey = \(Data(repeating: byte, count: 32).base64EncodedString())\nEndpoint = \(host):51820\nAllowedIPs = \(range)\n"
        }
        func wireGuard(_ peers: String...) throws -> ProfileDraft {
            draft.wireGuard = try ManagedWireGuardInput.inspectConfiguration(Data((config.components(separatedBy: "[Peer]")[0] + peers.joined()).utf8))
            return draft
        }
        let one = peer(2, "a.example.com", "10.1.0.0/16")
        XCTAssertEqual(ConnectionDetails.server(try wireGuard(one, peer(3, "b.example.com", "fd00::/64")), place: nil), "a.example.com") // The other is not used.
        XCTAssertEqual(ConnectionDetails.server(try wireGuard(one, peer(3, "b.example.com", "10.2.0.0/16")), place: nil), "a.example.com 等 2 台")
    }
    func testTheDetailsReadLikeASentence() {
        for (seconds, text) in [(-5, "不到 1 分钟"), (59, "不到 1 分钟"), (60, "1 分钟"), (3599, "59 分钟"), (3600, "1 小时"), (3900, "1 小时 5 分钟"),
                                (86_399, "23 小时 59 分钟"), (86_400, "1 天"), (270_000, "3 天 3 小时")] as [(TimeInterval, String)] {
            XCTAssertEqual(ConnectionDetails.duration(seconds), text)
        }
        let details = ConnectionDetails(server: nil, since: .init(timeIntervalSince1970: 0), traffic: .init(sent: 35_400_000, received: 1_234_567_890))
        XCTAssertEqual(details.duration(at: .init(timeIntervalSince1970: 3900)) + " " + details.amount, "1 小时 5 分钟 下载 1.23 GB · 上传 35.4 MB")
        XCTAssertTrue(ConnectionDetails(server: nil, since: .now, traffic: .init(sent: .max)).amount.contains("下载 0"))
    }

    func testWebsitesOfTheListSayHowTheyAreDoing() async throws {
        let link = try await prepare(); defer { clean() }
        try await addRule("example.org"); try await addRule("shop.example.com")
        XCTAssertEqual(source.lists.rules(.only).filter { $0.kind == .domain }.map(\.target), ["example.org", "shop.example.com"])
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertTrue(link.sites.isEmpty)
        port.answers = true; port.sites = [.used(2), .looking]
        port.become(.connected)
        try await wait { link.answered && link.sites == ["example.org": .used(2), "shop.example.com": .looking] }
        port.sites = [.used(3), .unanswered] // It goes on after the server has answered.
        try await wait { link.sites["shop.example.com"] == .unanswered }
        port.sites = [.looking] // Of another list: not a state of these.
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertEqual(link.sites, ["example.org": .used(3), "shop.example.com": .unanswered])
        link.stop(); port.become(.idle)
        XCTAssertTrue(link.sites.isEmpty)
        // Nothing of the list could be used: said in words that name the websites.
        port.reason = .siteName
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertTrue(try XCTUnwrap(link.feedback).contains("网站"))
    }
    /// The list may be longer: it is shared, and not everything has to be on.
    func testAConnectionTakesAtMostThirtyTwoWebsites() async throws {
        _ = try await prepare(); defer { clean() }
        try source.editor.add((1...32).map { "s\($0).example.com" }.joined(separator: "\n")); try await wait { self.source.ready }
        XCTAssertNoThrow(try source.run())
        try source.editor.add("more.example.org"); try await wait { self.source.ready }
        XCTAssertThrowsError(try source.run()) { XCTAssertEqual($0 as? ManagedWireGuardInputError, .siteLimit) }
        let extra = try XCTUnwrap(source.lists.rules(.only).last)
        XCTAssertEqual(extra.target, "more.example.org")
        try source.editor.enable(extra, false)
        XCTAssertNoThrow(try source.run()); XCTAssertEqual(source.lists.rules(.only).count, 34)
    }

    func testNothingStartsNextToAnotherVPN() async throws {
        let link = try await prepare(); defer { clean() }
        otherVPN = true
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.otherVPN.message)
        XCTAssertEqual(port.saves, 0)
        // It appears at the last moment.
        otherVPN = false; port.beforeCommit = { self.otherVPN = true }
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.otherVPN.message)
        XCTAssertEqual(port.deliveries, 0)
    }

    func testAnOlderConnectionAsksForItsFileOnceAndRefusesAnother() async throws {
        let link = try await prepare(keepingFile: false); defer { clean() }
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.needs, .file); XCTAssertEqual(port.saves, 0)
        let wrong = root.appendingPathComponent("wrong.conf"), right = root.appendingPathComponent("right.conf")
        try Data(config.replacingOccurrences(of: "10.250.0.2", with: "10.250.0.3").utf8).write(to: wrong)
        try Data(config.utf8).write(to: right)
        link.supply(wrong, for: draft) { XCTFail() }; try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.differentFile.message); XCTAssertTrue(items.items.isEmpty)
        link.supply(right, for: draft) { link.connect(self.source) }; try await wait { link.phase == .connecting }
        XCTAssertEqual(items.items[draft.id.uuidString], Data(config.utf8)); XCTAssertNil(link.needs)
    }

    func testReasonsReachTheUserAndAFailedStartWritesTheCopyAgain() async throws {
        let link = try await prepare(); defer { clean() }
        port.reason = .serverName
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertEqual(link.feedback, ManagedConnection.message(.serverName)); XCTAssertTrue(link.failed)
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
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.foreign.message)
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
        source.way = .except
        try await wait { self.source.ready }
        XCTAssertTrue(source.lists.rules(.except).isEmpty)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 1)
        port.become(.connected); link.stop(); port.become(.idle)
        try await addRule("192.0.2.9")
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 2)
        port.become(.connected); link.stop(); port.become(.idle)
        source.way = .only
        XCTAssertEqual(source.lists.lists?.only.enabledRules.map(\.target), ["10.20.1.8/32"])
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, 3)
    }

    func testAnImportSaysWhatOfIPv6IsNotUsed() async throws {
        _ = try await prepare(); defer { clean() }
        func notes(_ size: String, _ last: String = "") throws -> [String] {
            func key(_ byte: UInt8) -> String { Data(repeating: byte, count: 32).base64EncodedString() }
            let file = root.appendingPathComponent("six.conf")
            try Data("""
            [Interface]
            PrivateKey = \(key(1))
            Address = 10.250.0.2/32, fd00::2/128
            \(size)
            [Peer]
            PublicKey = \(key(2))
            Endpoint = 198.51.100.9:51820
            AllowedIPs = 0.0.0.0/0, ::/0
            \(last.isEmpty ? "" : "[Peer]\nPublicKey = \(key(3))\nEndpoint = 198.51.100.10:51820\nAllowedIPs = \(last)")
            """.utf8).write(to: file)
            return try ConnectionImport.read(file).notes
        }
        XCTAssertEqual(try notes(""), []); XCTAssertEqual(try notes("MTU = 1280"), [])
        XCTAssertTrue(try notes("MTU = 1200").first?.contains("IPv6 不能走 VPN") == true)
        XCTAssertEqual(try notes("", "fd00:9::/64"), ["已跳过只提供 IPv6 地址的服务器。"])
    }

    /// An OpenVPN file with an account, from the import to a refused and a corrected password.
    func testAnOpenVPNConnectionKeepsItsAccountInTheOwnFolderAndAsksAgain() async throws {
        let link = try await prepare(); defer { clean() }
        let file = root.appendingPathComponent("Office.ovpn"), authority = root.appendingPathComponent("ca.crt")
        try Data("client\nremote vpn.example.com 1194\nauth-user-pass\nca keys/ca.crt\nup /bin/true\nredirect-gateway def1\n".utf8).write(to: file)
        try Data("-----BEGIN CERTIFICATE-----\nU1lOVEhFVElD\n-----END CERTIFICATE-----\n".utf8).write(to: authority)
        var item = try ConnectionImport.read(file)
        XCTAssertEqual(item.kind, .openVPN); XCTAssertEqual(item.name, "Office"); XCTAssertEqual(item.missing, ["ca.crt"])
        XCTAssertThrowsError(try item.connection(named: "x", username: "", password: "", keyPassword: ""))
        item = try item.adding([file]); XCTAssertEqual(item.missing, ["ca.crt"]) // Not the file that was asked for.
        item = try item.adding([authority]); XCTAssertEqual(item.missing, [])
        XCTAssertTrue(item.takesEverything); XCTAssertEqual(item.notes.count, 2)
        let account = ConnectionAccount(username: "tester")
        XCTAssertFalse(account.complete(item.openVPN?.profile?.metadata))
        let (saved, bytes) = try item.connection(named: "Office", username: "tester", password: "first", keyPassword: "")
        try await source.library.add(saved, file: bytes); source.kind = .openVPN; source.way = .except
        try await wait { self.source.ready }
        XCTAssertEqual(Array(own.items.keys), [saved.id.uuidString]); XCTAssertEqual(Array(items.items.keys), [draft.id.uuidString])
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".json") {
            XCTAssertFalse(try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8).contains("first"))
        }

        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saved, bytes); XCTAssertEqual(port.selectedProfile?.kind, .openVPN)
        port.reason = .credentials
        port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertEqual(link.needs, .account); XCTAssertEqual(link.feedback, ManagedConnection.message(.credentials))
        port.reason = nil
        let old = try await source.library.openVPNFile(saved.id)
        XCTAssertEqual(old.username, "tester")
        try await source.library.save(.init(profile: old.profile, username: "tester", password: "second", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertNil(link.needs); XCTAssertEqual(try ManagedOpenVPNFile(XCTUnwrap(port.saved)).password, "second")
        port.become(.connected); link.stop(); port.become(.idle)
        // Only a changed file is delivered again.
        let saves = port.saves
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, saves)
        port.become(.connected); link.stop(); port.become(.idle)
        try await source.library.save(.init(profile: old.profile, username: "tester", password: "third", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, saves + 1)
        port.become(.connected); link.stop(); port.become(.idle)

        own.items = [:]
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.lost.message); XCTAssertNil(link.needs)
        try await source.library.save(.init(profile: old.profile, username: "tester", password: "", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.needs, .account)
        try await source.library.remove(saved.id)
        XCTAssertTrue(own.items.isEmpty); XCTAssertEqual(items.items.count, 1)
    }

    func testAFileThatOnlyReachesSomeAddressesOffersOnlyThatChoice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Office.conf")
        try Data(config.utf8).write(to: url)
        var item = try ConnectionImport.read(url)
        XCTAssertEqual(item.kind, .wireGuard); XCTAssertTrue(item.takesEverything)
        XCTAssertTrue(ConnectionAccount().complete(item.openVPN?.profile?.metadata))
        try Data(config.replacingOccurrences(of: "0.0.0.0/0, ::/0", with: "10.20.0.0/16").utf8).write(to: url)
        item = try ConnectionImport.read(url)
        XCTAssertFalse(item.takesEverything)
        try Data("hello".utf8).write(to: url)
        XCTAssertThrowsError(try ConnectionImport.read(url)) { XCTAssertFalse(ConnectionImport.message($0).isEmpty) }
    }

    private func chooseApplications(_ names: String...) async throws {
        // Together with an address, the relay would take care of them.
        try source.lists.edit(.only) { for i in $0.indices { $0[i].enabled = false } }
        try source.editor.add(names.map {
            ExternalSavedRule(kind: .application, target: $0, applicationIdentifier: "com.example." + $0)
        })
        try await wait { self.source.ready }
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
        source.way = .only; try source.lists.edit(.only) { for i in $0.indices { $0[i].enabled = $0[i].kind != .application } }; try await wait { self.source.ready }
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.applications, []); XCTAssertEqual(port.saves, 2)
        port.become(.connected); link.stop(); port.become(.idle)
        XCTAssertEqual(link.phase, .idle); XCTAssertEqual(port.releases, 2)
    }

    /// Applications that the tunnel cannot tell apart itself (ADR-MG-APP-01).
    func testApplicationsNextToTheTunnelBeginAndEndWithIt() async throws {
        let link = try await prepare(); defer { clean() }
        // Out of the VPN that everything else uses.
        source.way = .except
        try source.editor.add([ApplicationFixture.app]); try source.editor.add("10.9.0.0/16"); try await wait { self.source.ready }
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(link.run?.scope, .unlisted); XCTAssertEqual(port.applications, []); XCTAssertEqual(programs.starts, 0)
        port.become(.connected); try await wait { link.programs.phase == .on }
        XCTAssertTrue(programs.beside); XCTAssertEqual(programs.plan?.tunnel, .around)
        port.become(.waiting); port.become(.connected); XCTAssertEqual(link.programs.phase, .on) // A lost session of the VPN changes nothing here.
        programs.stuck = true
        link.stop(); port.become(.idle); XCTAssertEqual(link.phase, .stopping)
        var left = false
        XCTAssertTrue(link.stop(beforeQuitting: { left = true })); XCTAssertFalse(link.stop(beforeQuitting: {}))
        try await Task.sleep(for: .milliseconds(30)); XCTAssertFalse(left)
        programs.stuck = false; try await wait { left }
        XCTAssertEqual(link.phase, .idle); XCTAssertNil(programs.owner); XCTAssertEqual(programs.stops, 1); XCTAssertEqual(port.releases, 0)
        // Into the VPN, together with an address. Applications alone are for the system.
        source.way = .only
        try source.lists.edit(.only) { $0 = [] }
        try source.editor.add([ApplicationFixture.app]); try source.editor.add("10.9.0.0/16"); try await wait { self.source.ready }
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(link.run?.scope, .listed); XCTAssertEqual(link.run?.effect.key, [["IP-CIDR", "10.9.0.0/16"]])
        port.become(.connected); try await wait { link.programs.phase == .on }
        XCTAssertEqual(programs.plan?.tunnel, .through)
        // The VPN ends by itself, and this part with it.
        port.become(.idle); try await wait { !link.locked }
        XCTAssertNil(programs.owner); XCTAssertEqual(link.programs.phase, .off)
        try source.lists.edit(.only) { $0.removeAll { $0.kind != .application } }; try await wait { self.source.ready }
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.connected); try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(link.run?.scope, .applications); XCTAssertEqual(programs.starts, 2); XCTAssertEqual(link.programs.phase, .off)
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
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.held.message)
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
            XCTAssertEqual(link.feedback, ManagedConnection.Failure.everyone.message); XCTAssertTrue(link.failed)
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
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.applications.message)
        XCTAssertEqual(port.saves, 0); XCTAssertEqual(port.releases, 0)
    }

    func testRemovingAConnectionRemovesItsKeys() async throws {
        _ = try await prepare(); defer { clean() }
        XCTAssertEqual(items.items.count, 1)
        var second = ProfileDraft(name: "Second")
        second.wireGuard = draft.wireGuard
        try await source.library.add(second, file: Data(config.utf8))
        try await wait { self.source.ready }
        XCTAssertEqual(items.items.count, 2)
        try await source.library.remove(second.id)
        XCTAssertEqual(Array(items.items.keys), [draft.id.uuidString])
        XCTAssertEqual(source.draft?.id, draft.id); XCTAssertEqual(source.lists.rules(.only).count, 1) // The lists belong to all of them.
    }

    func testTheOneThatWasUsedIsFoundAgain() async throws {
        _ = try await prepare(); defer { clean() }
        var second = ProfileDraft(name: "Second"); second.wireGuard = draft.wireGuard
        try await source.library.add(second, file: Data(config.utf8))
        XCTAssertEqual(source.draft, second) // What was added last.
        source.library.choose(draft); XCTAssertEqual(source.draft, draft); XCTAssertNil(source.library.current(.openVPN))
        let again = ConnectionDesk(root, nil, defaults)
        try await wait { again.ready }
        XCTAssertEqual(again.draft, draft); XCTAssertEqual(again.library.all(.wireGuard), [draft, second])
    }
}
#endif
