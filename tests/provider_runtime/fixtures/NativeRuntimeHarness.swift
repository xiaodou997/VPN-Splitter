// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
import PolicyCore
@testable import ProviderConfiguration
import ProviderSession
import WireGuardKit

@MainActor
private final class Run {
    let provider = NEPacketTunnelProvider(), broker = ManagedDeliveryBroker(), connection = UUID()
    let session: ManagedPacketFlowSession
    var result: Result<Void, ProviderSessionFailure>?

    init(server: String = "203.0.113.9:51820", rules: String = "10.77.0.0/24", scope: ManagedTrafficScope = .listed, dns: String = "1.1.1.1",
         separates: NETunnelProviderRoutingMethod = .destinationIP) throws {
        provider.routingMethod = separates
        let key = Data(repeating: 9, count: 32).base64EncodedString()
        let text = """
        [Interface]
        PrivateKey = \(key)
        Address = 10.77.0.2/24
        DNS = \(dns)
        [Peer]
        PublicKey = \(key)
        Endpoint = \(server)
        AllowedIPs = 0.0.0.0/0, ::/0
        """
        let material = try ManagedCredentialMaterial(configuration: Data(text.utf8), policyArchive: ManagedWireGuardInput.encodePolicy(rules, scope: scope))
        let profile = try ManagedProfileDescriptor(profileID: UUID(), credentialID: UUID(), policyRevision: UUID(), generation: 1)
        let handle = try ManagedCredentialHandle(profile: profile, ownerUID: 501, persistentReference: Data([1]))
        let grant = ManagedDeliveryAuthorization(id: UUID(), handle: handle, request: .init(profile: profile))
        let challenge = try broker.open(connection: connection, kernelUID: 501)
        try broker.stage(ManagedDeliveryEnvelope(challenge: challenge, grant: grant, material: material, purpose: .run)
            .encodedForAuthenticatedXPC(), connection: connection)
        let launch = try ManagedLaunchContract.check(providerBundleIdentifier: "p", expectedProviderBundleIdentifier: "p",
            providerConfiguration: ManagedLaunchContract.providerConfiguration(for: profile), passwordReference: Data([1]),
            options: ManagedLaunchContract.startOptions(for: grant.request))
        let received = try broker.consume(launch, ownerUID: 501)
        let input = try received.material.withContents { try ManagedWireGuardInput.prepare(configuration: $0, policyArchive: $1) }
        session = try ManagedPacketFlowSession.make(provider: provider, input: input, received: received,
            event: { Trace.shared.record($0) })
        session.start { self.result = $0 }
    }
    func connected() async { await wait { result != nil }; guard case .success = result else { fatalError("\(result!) \(String(describing: session.reason))") } }
    func stop() { session.stop { _ in } }
}
@MainActor private func wait(_ test: () -> Bool) async {
    for _ in 0..<600 {
        if test() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    fatalError("runtime harness timed out: \(Trace.shared.read())")
}
private func count(_ prefix: String) -> Int { Trace.shared.read().filter { $0.hasPrefix(prefix) }.count }
private func index(_ prefix: String) -> Int { Trace.shared.read().firstIndex { $0.hasPrefix(prefix) }! }

private func applied() -> String { String(Trace.shared.read().last { $0.hasPrefix("apply") }!.dropFirst(6)) }

@main struct NativeRuntimeHarness {
    @MainActor static func main() async throws {
        var scenarios = 0
        /// Every run ends with the engine stopped before the settings are removed.
        func finished(engine: Bool = true, settings: Bool = true) async {
            await wait { count("finishRun") > 0 }
            precondition(count("engineStart") == (engine ? 1 : 0) && count("clear") == (settings ? 1 : 0))
            if engine { precondition(index("apply") < index("engineStart") && index("engineStop") < index("clear")) }
            precondition(count("backend_quiescent_network_restore_NOT_OBSERVED") == 1)
            Trace.shared.reset(); ManagedUnderlayMonitor.first = .success(.init()); scenarios += 1
        }
        // Start and stop. The Mac's own tunnel address is not routed into the tunnel.
        var run = try Run(); await run.connected()
        precondition(Trace.shared.read().first { $0.hasPrefix("apply") }!.hasPrefix("apply 10.77.0.0,10.77.0.3,"))
        run.stop(); await finished()
        // Stop while the system still applies the settings: no engine, settings removed.
        Trace.shared.holdsSettings = true
        run = try Run(); await wait { count("apply") == 1 }
        run.stop(); await wait { run.result != nil }
        precondition(count("clear") == 0); Trace.shared.release(); await finished(engine: false)
        // The app is gone.
        run = try Run(); await run.connected()
        run.broker.close(run.connection); await finished()
        // The system refuses the settings.
        Trace.shared.refusesSettings = true
        run = try Run(); await wait { run.result != nil }
        precondition(run.session.reason == .settings); await finished(engine: false)
        // The engine ends by itself.
        run = try Run(); await run.connected()
        SplitterPacketFlowBackend.break_?(); await wait { count("cancel 7") == 1 }; await finished()

        // Another network with the same routes, waking up, no network and back.
        run = try Run(); await run.connected()
        let network = ManagedUnderlayMonitor.latest!
        network.become(.success(.init(gateway: "172.16.5.1", lan: "172.16.5.0/24")))
        await wait { count("network_followed") == 1 }
        run.session.woke(); await wait { count("network_followed") == 2 }
        precondition(count("engineRefresh 203.0.113.9:51820") == 2 && count("apply") == 1 && count("reasserting=true") == 0)
        network.become(.failure(.network)); await wait { run.provider.reasserting }
        network.become(.success(.init())); await wait { !run.provider.reasserting }
        // The local network lies inside the rule: new routes without it, same engine.
        network.become(.success(.init(gateway: "10.77.0.129", lan: "10.77.0.128/25")))
        await wait { count("apply") == 2 && count("network_followed") == 4 }
        precondition(!Trace.shared.read().last { $0.hasPrefix("apply") }!.contains("10.77.0.128"))
        // A network that makes the rule impossible ends the run and says why.
        network.become(.success(.init(gateway: "10.0.0.1", lan: "10.0.0.0/8")))
        await wait { count("cancel 6") == 1 }; await finished()

        // Everything through the VPN except the rules: the file's resolvers, the local network,
        // the server and the rules stay direct and follow the network.
        run = try Run(rules: "198.51.100.0/24", scope: .unlisted); await run.connected()
        precondition(applied() == "0.0.0.0 - 192.168.1.0,198.51.100.0,203.0.113.9 dns 1.1.1.1", applied())
        ManagedUnderlayMonitor.latest!.become(.success(.init(gateway: "172.16.5.1", lan: "172.16.5.0/24")))
        await wait { count("network_followed") == 1 }
        precondition(applied() == "0.0.0.0 - 172.16.5.0,198.51.100.0,203.0.113.9 dns 1.1.1.1", applied())
        run.stop(); await wait { count("finishRun") > 0 }; Trace.shared.reset()
        // A resolver on the local network is reached directly, so the system's choice stays.
        run = try Run(rules: "", scope: .unlisted, dns: "192.168.1.1"); await run.connected()
        precondition(applied() == "0.0.0.0 - 192.168.1.0,203.0.113.9 dns", applied())
        run.stop(); await finished()

        // Selected applications: everything they send may enter, and the system tells them apart.
        run = try Run(rules: "", scope: .applications, separates: .sourceApplication); await run.connected()
        precondition(applied() == "0.0.0.0 - 192.168.1.0,203.0.113.9 dns 1.1.1.1", applied())
        run.stop(); await finished()
        // A system configuration that works another way than the rules mean starts nothing.
        for (scope, separates) in [(ManagedTrafficScope.applications, NETunnelProviderRoutingMethod.destinationIP),
                                   (.unlisted, .sourceApplication)] {
            do { _ = try Run(rules: "", scope: scope, separates: separates); fatalError("started") }
            catch { precondition(error as? ManagedRunFailure == .routing) }
            precondition(Trace.shared.read().isEmpty); scenarios += 1
        }

        // Reasons found before anything is changed.
        for (first, server, rules, reason) in [
            (.failure(.network), "203.0.113.9:51820", "10.77.0.0/24", .network),
            (.failure(.otherVPN), "203.0.113.9:51820", "10.77.0.0/24", .otherVPN),
            (.success(.init()), "missing.invalid:51820", "10.77.0.0/24", .serverName),
            (.success(.init()), "203.0.113.9:51820", "192.168.1.0/25", .ruleConflict)
        ] as [(ManagedUnderlayMonitor.State, String, String, ManagedRunFailure)] {
            ManagedUnderlayMonitor.first = first
            run = try Run(server: server, rules: rules)
            await wait { run.result != nil }
            precondition(run.session.reason == reason, "\(String(describing: run.session.reason)) instead of \(reason)")
            await finished(engine: false, settings: false)
        }
        print("runtime-host=PASS scenarios=\(scenarios) session_controller_planning_delivery=ACTUAL system_network_engine=TEST_DOUBLES network=NOT_APPLIED")
    }
}
