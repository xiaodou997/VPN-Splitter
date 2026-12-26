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

@MainActor
final class ManagedConnectionTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var source: ConnectionSelection!
    private var draft: ProfileDraft!
    private let items = SavedItems(), own = SavedItems()
    private let port = ConnectionPort()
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
        source = ConnectionSelection(drafts: ConnectionDrafts(directory: root), files: files, defaults: defaults)
        draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try ManagedWireGuardInput.inspectConfiguration(Data(config.utf8))
        _ = try await source.add(draft, file: keepingFile ? Data(config.utf8) : nil)
        try await wait { !self.source.locked }
        try await addRule("10.20.1.8")
        return open()
    }
    private func open() -> ManagedConnection {
        ManagedConnection(enabled: true, files: source.files, openPort: { self.port }, otherVPN: { self.otherVPN }, allowExtension: { asking in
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
        port.become(.waiting); XCTAssertTrue(link.running); XCTAssertEqual(link.status, "正在重新连接")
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
        XCTAssertEqual(details.summary(at: .init(timeIntervalSince1970: 3900)), "1 小时 5 分钟 · 下载 1.23 GB · 上传 35.4 MB")
        XCTAssertTrue(ConnectionDetails(server: nil, since: .now, traffic: .init(sent: .max)).summary(at: .now).contains("下载 0"))
    }

    func testWebsitesOfTheListSayHowTheyAreDoing() async throws {
        let link = try await prepare(); defer { clean() }
        try await addRule("shop.example.com"); try await addRule("example.org")
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertTrue(link.sites.isEmpty)
        port.answers = true; port.sites = [.used(2), .looking]
        port.become(.connected)
        try await wait { link.answered && link.sites == ["shop.example.com": .used(2), "example.org": .looking] }
        port.sites = [.used(3), .unanswered] // It goes on after the server has answered.
        try await wait { link.sites["example.org"] == .unanswered }
        port.sites = [.looking] // Of another list: not a state of these.
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertEqual(link.sites, ["shop.example.com": .used(3), "example.org": .unanswered])
        link.stop(); port.become(.idle)
        XCTAssertTrue(link.sites.isEmpty)
        // Nothing of the list could be used: said in words that name the websites.
        port.reason = .siteName
        link.connect(source); try await wait { link.phase == .connecting }
        port.become(.idle); try await wait { link.feedback != nil }
        XCTAssertTrue(try XCTUnwrap(link.feedback).contains("网站"))
    }
    func testAListHoldsAtMostThirtyTwoWebsitesThatAreOn() async throws {
        _ = try await prepare(); defer { clean() }
        let rules = try XCTUnwrap(source.selected?.rules), editor = RuleListEditor(profiles: rules, metadata: source.selected?.metadata)
        func settled() async throws { try await wait { !self.source.locked && self.source.canReview } }
        try editor.add((1...31).map { "s\($0).example.com" }.joined(separator: "\n")); try await settled()
        XCTAssertThrowsError(try editor.add("a.example.org\nb.example.org")) { XCTAssertEqual($0 as? ManagedWireGuardInputError, .siteLimit) }
        try editor.add("a.example.org"); try await settled()
        XCTAssertThrowsError(try editor.add("b.example.org"))
        let last = try XCTUnwrap(rules.editor.draft?.rules.last)
        try editor.edit(last, "b.example.org"); try await settled() // The same number as before.
        try editor.enable(try XCTUnwrap(rules.editor.draft?.rules.last), false); try await settled()
        try editor.add("c.example.org"); try await settled()
        XCTAssertThrowsError(try editor.enable(try XCTUnwrap(rules.editor.draft?.rules.first { $0.target == "b.example.org" }), true))
        try editor.add("10.20.9.0/24"); try await settled() // Addresses have a limit of their own.
        XCTAssertEqual(rules.editor.draft?.rules.count, 35)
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
        link.supply(wrong, source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.differentFile.message); XCTAssertTrue(items.items.isEmpty)
        link.supply(right, source); try await wait { link.phase == .connecting }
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
        XCTAssertEqual(item.modes, [.wireGuardApplications, .wireGuardBypass, .wireGuard]); XCTAssertEqual(item.notes.count, 2)
        let account = ConnectionAccount(username: "tester")
        XCTAssertFalse(account.complete(item.openVPN?.profile?.metadata))
        let (saved, bytes) = try item.connection(named: "Office", username: "tester", password: "first", keyPassword: "")
        _ = try await source.add(saved, file: bytes, mode: .wireGuardBypass)
        try await wait { !self.source.locked && self.source.canReview }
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
        let old = try await source.openVPNFile(saved.id)
        XCTAssertEqual(old.username, "tester")
        try await source.save(.init(profile: old.profile, username: "tester", password: "second", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertNil(link.needs); XCTAssertEqual(try ManagedOpenVPNFile(XCTUnwrap(port.saved)).password, "second")
        port.become(.connected); link.stop(); port.become(.idle)
        // Only a changed file is delivered again.
        let saves = port.saves
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, saves)
        port.become(.connected); link.stop(); port.become(.idle)
        try await source.save(.init(profile: old.profile, username: "tester", password: "third", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { link.phase == .connecting }
        XCTAssertEqual(port.saves, saves + 1)
        port.become(.connected); link.stop(); port.become(.idle)

        own.items = [:]
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.feedback, ManagedConnection.Failure.lost.message); XCTAssertNil(link.needs)
        try await source.save(.init(profile: old.profile, username: "tester", password: "", keyPassword: ""), for: saved.id)
        link.connect(source); try await wait { !link.locked }
        XCTAssertEqual(link.needs, .account)
        _ = try await source.remove(saved.id)
        XCTAssertTrue(own.items.isEmpty); XCTAssertEqual(items.items.count, 1)
    }

    func testAFileThatOnlyReachesSomeAddressesOffersOnlyThatChoice() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Office.conf")
        try Data(config.utf8).write(to: url)
        var item = try ConnectionImport.read(url)
        XCTAssertEqual(item.kind, .wireGuard); XCTAssertEqual(item.modes.count, 3)
        XCTAssertTrue(ConnectionAccount().complete(item.openVPN?.profile?.metadata))
        try Data(config.replacingOccurrences(of: "0.0.0.0/0, ::/0", with: "10.20.0.0/16").utf8).write(to: url)
        item = try ConnectionImport.read(url)
        XCTAssertEqual(item.modes, [.wireGuard])
        try Data("hello".utf8).write(to: url)
        XCTAssertThrowsError(try ConnectionImport.read(url)) { XCTAssertFalse(ConnectionImport.message($0).isEmpty) }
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
