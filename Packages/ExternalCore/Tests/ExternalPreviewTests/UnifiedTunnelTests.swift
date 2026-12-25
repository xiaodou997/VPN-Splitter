// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import XCTest
import AppCore
import ExternalCore
import PolicyCore
import ProviderConfiguration
@testable import ExternalPreview

@MainActor
private final class TestTunnelPort: TunnelPort {
    var selectedProfile: ManagedProfileDescriptor?
    var pendingDelivery = false
    var publicationUnconfirmed = false
    var state = ManagedTunnelState.idle
    var deliveries: [ManagedDeliveryPurpose] = []
    var beforeCommit: (() -> Void)?
    var cancelled = false
    var handshakes = 0
    func observe() async throws -> ManagedTunnelState { state }
    func refresh() async throws {}
    func save(configuration: Data, policyArchive: Data, binding: ManagedDraftBinding?) async throws {
        let binding = try XCTUnwrap(binding)
        try binding.check(CheckedManagedInput.prepare(.wireGuard, configuration: configuration, policyArchive: policyArchive))
        selectedProfile = try ManagedProfileDescriptor(profileID: binding.draft, credentialID: UUID(),
            policyRevision: binding.revision, generation: 1)
    }
    func deliver(_ purpose: ManagedDeliveryPurpose, binding: ManagedDraftBinding,
                 revalidate: @escaping @MainActor () async throws -> Void) async throws -> UUID {
        beforeCommit?()
        try await revalidate()
        deliveries.append(purpose)
        if purpose == .run { state = .connected }
        return UUID()
    }
    func report() async throws -> ManagedRunReport { handshakes += 1; return .init(answered: true) }
    func cancel() { cancelled = true; state = .idle }
}

@MainActor
final class UnifiedTunnelTests: XCTestCase {
    private func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ManagedTransferError.expired
    }

    func testBaselineRejectsTunnelAndDistinguishesRouteAndDNSChanges() throws {
        let router = try IPv4Address("192.168.1.1")
        let network = try IPv4CIDR("192.168.1.0/24")
        func snapshot(tunnel: Bool = false, dns: Bool = false, extra: String? = nil) throws -> ExternalObservation {
            var interfaces = [ExternalInterface(name: "en0", isUp: true, isTunnelCandidate: false,
                                                  addresses: [try IPv4Address("192.168.1.2")])]
            if tunnel {
                interfaces.append(ExternalInterface(name: "utun2", isUp: true, isTunnelCandidate: true,
                                                    addresses: [try IPv4Address("10.0.0.2")]))
            }
            var rows: Set<ExternalRoute> = [.init(destination: try IPv4CIDR("0.0.0.0/0"), gateway: router.description,
                                                 interface: "en0", flags: "UGS")]
            if let extra {
                rows.insert(.init(destination: try IPv4CIDR("10.0.0.8/32"), gateway: router.description,
                                  interface: "en0", flags: extra))
            }
            return try ExternalObservation(capturedAtUptime: 2, interfaces: interfaces,
                physicalPaths: [.init(service: "s", interface: "en0", gateway: router, networks: [network])],
                routes: rows, observedDNSServers: dns ? [router] : [])
        }
        let before = try TunnelBaseline.digest(snapshot())
        XCTAssertThrowsError(try TunnelBaseline.digest(snapshot(tunnel: true)))
        XCTAssertEqual(before, try TunnelBaseline.digest(snapshot(extra: "UHLWI")))
        XCTAssertNotEqual(before, try TunnelBaseline.digest(snapshot(extra: "UGHLSW")))
        XCTAssertNotEqual(before, try TunnelBaseline.digest(snapshot(dns: true)))
    }

    func testSyntheticSaveCheckRunStopAndRecovery() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vpn-splitter-test-" + suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let config = Data("""
        [Interface]
        PrivateKey = \(Data(repeating: 1, count: 32).base64EncodedString())
        Address = 10.250.0.2/32
        [Peer]
        PublicKey = \(Data(repeating: 2, count: 32).base64EncodedString())
        Endpoint = 198.51.100.9:51820
        AllowedIPs = 10.20.0.0/16
        """.utf8)
        let file = root.appendingPathComponent("test.conf")
        try config.write(to: file)
        let source = ConnectionSelection(drafts: ConnectionDrafts(directory: root), defaults: defaults)
        var draft = ProfileDraft(name: "Synthetic")
        draft.wireGuard = try WireGuardImport.parse(config)
        _ = try await source.add(draft)
        try await wait { !source.locked }
        let rules = try XCTUnwrap(source.selected?.rules)
        try rules.insert([ExternalRuleTransfer.target("10.20.1.8")])
        try await wait { !source.locked }
        let helper = ExternalHelperModel()
        let port = TestTunnelPort()
        var snapshot = Data([1])
        var helperBlocked = false
        func controller() -> UnifiedTunnel {
            UnifiedTunnel(integrated: true, trial: true, defaults: defaults, openPort: { port },
                verifyHelper: { if helperBlocked { throw UnifiedFailure.helperBusy } }, capture: { snapshot })
        }
        let session = controller()
        func run(_ action: UnifiedTunnel.Action) async throws {
            session.perform(action, source: source, helper: helper)
            try await wait { !session.working }
        }
        try await run(.reload)
        try await run(.connect)
        XCTAssertTrue(port.deliveries.isEmpty)
        try await run(.save(file))
        XCTAssertTrue(session.matches(source))
        XCTAssertTrue(port.deliveries.isEmpty)
        helperBlocked = true
        try await run(.connect)
        XCTAssertTrue(port.deliveries.isEmpty)
        helperBlocked = false
        port.beforeCommit = { snapshot = Data([2]) }
        try await run(.connect)
        XCTAssertTrue(port.deliveries.isEmpty)
        port.beforeCommit = nil
        try await run(.check)
        try await wait { !session.submitted }
        XCTAssertFalse(session.recovery)
        try await run(.connect)
        try await run(.connect)
        XCTAssertEqual(port.deliveries, [.check, .run])
        XCTAssertTrue(session.recovery)
        XCTAssertTrue(controller().recovery)
        do { try await session.verifyExternal(); XCTFail("overlap") } catch ManagedTransferError.busy {}
        try await wait { port.handshakes > 0 }
        XCTAssertEqual(session.status, "已观察到握手")
        session.stop()
        try await wait { !session.submitted }
        XCTAssertTrue(port.cancelled)
        XCTAssertTrue(session.recovery)
        snapshot = Data([3])
        try await run(.recover)
        XCTAssertTrue(session.recovery)
        snapshot = Data([2])
        try await run(.recover)
        XCTAssertFalse(session.recovery)
        try await session.verifyExternal()
        port.state = .connected
        do { try await session.verifyExternal(); XCTFail("foreign session") } catch ManagedTransferError.busy {}
        port.state = .idle
        try rules.insert([ExternalRuleTransfer.target("10.20.1.9")])
        try await wait { !source.locked }
        XCTAssertFalse(session.matches(source))
        try await run(.connect)
        XCTAssertEqual(port.deliveries.count, 2)
    }
}
#endif
