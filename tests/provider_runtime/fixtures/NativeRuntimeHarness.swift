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

    init(server: String = "203.0.113.9:51820", rules: String = "10.77.0.0/24", scope: ManagedTrafficScope = .listed, dns: String = "1.1.1.1", address: String = "10.77.0.2/24",
         separates: NETunnelProviderRoutingMethod = .destinationIP) throws {
        provider.routingMethod = separates
        let key = Data(repeating: 9, count: 32).base64EncodedString()
        let text = """
        [Interface]
        PrivateKey = \(key)
        Address = \(address)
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

private func applied6() -> String { String(Trace.shared.read().last { $0.hasPrefix("six ") }!.dropFirst(4)) }

@main struct NativeRuntimeHarness {
    @MainActor static func main() async throws {
        var scenarios = 0
        /// Every run ends with the engine stopped before the settings are removed.
        func finished(engine: Bool = true, settings: Bool = true) async {
            await wait { count("finishRun") > 0 }
            precondition(count("engineStart") == (engine ? 1 : 0) && count("clear") == (settings ? 1 : 0))
            if engine { precondition(index("apply") < index("engineStart") && index("engineStop") < index("clear")) }
            precondition(count("backend_quiescent_network_restore_NOT_OBSERVED") == 1)
            Trace.shared.reset(); ManagedUnderlayMonitor.first = .success(.init()); ManagedSiteLookup.become(); scenarios += 1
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
        // The app can ask for the traffic. It says nothing about the server, which may be several.
        func report() -> ManagedRunReport? { try? run.broker.report(connection: run.connection) }
        SplitterPacketFlowBackend.counts!(1200, 60); SplitterPacketFlowBackend.counts!(0, 40)
        precondition(report()?.traffic == .init(sent: 1200, received: 100) && report()?.server == nil)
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

        // Websites of a list that uses the VPN. Its resolver answers for them alone and is reached
        // through the tunnel; their addresses follow. Nothing of that restarts the engine.
        func sites(_ run: Run) -> [ManagedSiteState]? { try? run.broker.report(connection: run.connection).sites }
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20"]], system: ["a.invalid": ["198.51.100.66"], "b.invalid": ["198.51.100.67"]])
        run = try Run(rules: "a.invalid\n192.0.2.0/24\nb.invalid"); await run.connected()
        precondition(Trace.shared.read().first { $0.hasPrefix("apply") } == "apply 1.1.1.1,192.0.2.0 dns 1.1.1.1 for a.invalid,b.invalid", "\(Trace.shared.read())")
        await wait { sites(run) == [.used(1), .unanswered] }
        precondition(applied() == "1.1.1.1,192.0.2.0,198.51.100.20 dns 1.1.1.1 for a.invalid,b.invalid", applied())
        // A new address comes next to the old one. No answer changes nothing.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.21"], "b.invalid": ["10.1.2.3"]])
        await wait { sites(run) == [.used(2), .used(1)] }
        precondition(applied() == "1.1.1.1,10.1.2.3,192.0.2.0,198.51.100.20 dns 1.1.1.1 for a.invalid,b.invalid", applied()) // Two neighbours are one route.
        let applications = count("apply")
        ManagedSiteLookup.become(); try await Task.sleep(for: .milliseconds(120))
        precondition(count("apply") == applications && count("reasserting") == 0 && count("engineRefresh") == 0 && sites(run) == [.used(2), .used(1)])
        // On a network that has the address itself, only that website stops working.
        ManagedUnderlayMonitor.latest!.become(.success(.init(gateway: "10.1.2.1", lan: "10.1.2.0/24")))
        await wait { count("network_followed") == 1 }
        await wait { sites(run) == [.used(2), .unusable] }
        precondition(!applied().contains("10.1.2.3") && count("cancel") == 0)
        run.stop(); await finished()
        // Without a resolver of the VPN the system's answers count. With nothing else to route they come first.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.66"]], system: ["a.invalid": ["198.51.100.20", "198.18.0.7"]])
        run = try Run(rules: "a.invalid", dns: "192.168.1.1"); await run.connected()
        precondition(count("apply") == 1 && applied() == "198.51.100.20" && sites(run) == [.used(1)], "\(Trace.shared.read())")
        run.stop(); await finished()
        // Only the VPN's resolver to route yet: connected at once, and the website is still looked for.
        run = try Run(rules: "a.invalid"); await run.connected()
        await wait { sites(run) == [.unanswered] }
        precondition(applied() == "1.1.1.1 dns 1.1.1.1 for a.invalid", applied())
        run.stop(); await finished()
        // Nothing of the list could ever use the VPN: no address, or only that of the server.
        for known in [[:], ["a.invalid": ["203.0.113.9"]]] {
            ManagedSiteLookup.become(system: known)
            run = try Run(rules: "a.invalid", dns: "192.168.1.1"); await wait { run.result != nil }
            precondition(run.session.reason == .siteName, "\(String(describing: run.session.reason))")
            await finished(engine: false, settings: false)
        }
        // Stopped while the start waits for the first answer: it ends at once.
        ManagedSiteLookup.become(silent: true)
        run = try Run(rules: "a.invalid", dns: "192.168.1.1"); try await Task.sleep(for: .milliseconds(200))
        precondition(run.result == nil && count("apply") == 0)
        run.stop(); await wait { run.result != nil }; await finished(engine: false, settings: false)
        // Everything but the websites. One with the address of the resolver in use stays on the VPN.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20"], "dns.invalid": ["1.1.1.1"]])
        run = try Run(rules: "a.invalid\ndns.invalid", scope: .unlisted); await run.connected()
        await wait { sites(run) == [.used(1), .unusable] }
        precondition(applied() == "0.0.0.0 - 192.168.1.0,198.51.100.20,203.0.113.9 dns 1.1.1.1", applied())
        run.stop(); await finished()

        // IPv6 follows the list. The file has no address for it: a private one takes it into the
        // tunnel, the engine refuses it, and only IPv4 makes a website work.
        let ip6 = { (last: UInt8) -> Data in
            Data([0x60, 0, 0, 0, 0, 8, 17, 64, 0xFD] + [UInt8](repeating: 0, count: 14) + [1, 0x20, 1, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [last] + [0, 1, 0, 2, 0, 8, 0, 0])
        }
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::1"], "six.invalid": ["2001:db8::2"]])
        run = try Run(rules: "a.invalid\nsix.invalid"); await run.connected()
        precondition(Trace.shared.read().first { $0.hasPrefix("six ") } == "six none" && count("ranges 0.0.0.0/0") == 1)
        await wait { sites(run) == [.used(1), .unusable] }
        precondition(applied6() == "fd5b:7c1e:9a42::1 2001:db8::1/128,2001:db8::2/128 - ", applied6())
        precondition(SplitterPacketFlowBackend.refuses!(ip6(1)))
        // Another address of a website changes the system's routes alone.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::9"], "six.invalid": ["2001:db8::2"]])
        let before = count("apply"); await wait { applied6().contains("2001:db8::9/128") }
        precondition(count("apply") == before + 1 && count("engineRefresh") == 0 && count("reasserting") == 0)
        run.stop(); await finished()
        // With an address the peers carry it, and the website that has nothing else works too.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::1"], "six.invalid": ["2001:db8::2"]])
        run = try Run(rules: "a.invalid\nsix.invalid", address: "10.77.0.2/24, fd00::2/64"); await run.connected()
        await wait { sites(run) == [.used(2), .used(1)] }
        precondition(applied6() == "fd00::2 2001:db8::1/128,2001:db8::2/128 - " && count("ranges 0.0.0.0/0,::/0") == 1, "\(Trace.shared.read())")
        precondition(!SplitterPacketFlowBackend.refuses!(ip6(1)))
        run.stop(); await finished()
        // Everything but the websites, and selected applications.
        run = try { ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::1"]]); return try Run(rules: "a.invalid", scope: .unlisted) }(); await run.connected()
        precondition(Trace.shared.read().first { $0.hasPrefix("six ") } == "six fd5b:7c1e:9a42::1 ::/0 - ") // From the first moment on.
        await wait { sites(run) == [.used(2)] }
        precondition(applied6() == "fd5b:7c1e:9a42::1 ::/0 - 2001:db8::1/128", applied6())
        // A network with a smaller size has no IPv6 in any tunnel, and the next one has it again.
        ManagedUnderlayMonitor.latest!.become(.success(.init(mtu: 1300))); await wait { count("network_followed") == 1 }
        precondition(applied6() == "none" && count("cancel") == 0)
        ManagedUnderlayMonitor.latest!.become(.success(.init())); await wait { count("network_followed") == 2 }
        precondition(applied6() == "fd5b:7c1e:9a42::1 ::/0 - 2001:db8::1/128", applied6())
        run.stop(); await finished()
        run = try Run(rules: "", scope: .applications, separates: .sourceApplication); await run.connected()
        precondition(applied6() == "fd5b:7c1e:9a42::1 ::/0 - ", applied6())
        run.stop(); await finished()

        // Everything below a name. Its addresses are only known once a program asks, and the program
        // hears of them after the system has their routes. Nothing else of the VPN's resolver is touched.
        func ask(_ name: String, _ kind: UInt8 = 1, to server: String = "1.1.1.1", id: UInt16 = 77) -> Bool {
            SplitterPacketFlowBackend.refuses!(Asking.packet(name, kind, to: server, id: id))
        }
        ManagedSiteLookup.become(vpn: ["www.e.invalid": ["198.51.100.20", "198.51.100.40", "198.51.100.60", "198.51.100.80", "198.51.100.90"], "lan.e.invalid": ["192.168.1.7"],
                                       "e.invalid": ["198.51.100.20"], "six.e.invalid": ["2001:db8::1"]])
        run = try Run(rules: "*.e.invalid"); await run.connected()
        precondition(applied() == "1.1.1.1 dns 1.1.1.1 for e.invalid" && sites(run) == [.looking], "\(Trace.shared.read())")
        precondition(!ask("www.other.invalid") && !ask("www.e.invalid", 15) && !ask("www.e.invalid", to: "1.0.0.1")) // Not for here.
        precondition(ask("www.e.invalid") && ask("www.e.invalid", 28, id: 78))
        await wait { run.provider.packetFlow.received.count == 2 }
        precondition(Asking.replies(run.provider, "www.e.invalid") == ["198.51.100.20,198.51.100.40,198.51.100.60,198.51.100.80"]) // A few are enough.
        precondition(Asking.replies(run.provider, "www.e.invalid", .ipv6, id: 78) == [""])
        precondition(applied() == "1.1.1.1,198.51.100.20,198.51.100.40,198.51.100.60,198.51.100.80 dns 1.1.1.1 for e.invalid" && count("apply") == 2, "\(Trace.shared.read())")
        precondition(sites(run) == [.used(1)] && count("reasserting") == 0 && count("engineRefresh") == 0)
        // Known addresses need no new settings. One that cannot use the VPN is told as it is.
        precondition(ask("www.e.invalid", id: 79) && ask("lan.e.invalid")); await wait { run.provider.packetFlow.received.count == 4 }
        precondition(Asking.replies(run.provider, "lan.e.invalid") == ["192.168.1.7"] && !applied().contains("192.168.1.7"), applied())
        precondition(ask("e.invalid") && ask("six.e.invalid", 28)); await wait { run.provider.packetFlow.received.count == 6 }
        // Refused by the engine, because the file has no IPv6, and so it does not count.
        precondition(Asking.replies(run.provider, "six.e.invalid", .ipv6) == ["2001:db8::1"] && applied6().contains("2001:db8::1/128") && sites(run) == [.used(2)], "\(sites(run)!)")
        // Another network keeps what programs use.
        ManagedUnderlayMonitor.latest!.become(.success(.init(gateway: "10.1.2.1", lan: "10.1.2.0/24"))); await wait { count("network_followed") == 1 }
        precondition(applied().contains("198.51.100.20") && sites(run) == [.used(2)])
        run.stop(); await wait { run.provider.packetFlow.received.count == 6 }; await finished()
        // The VPN has no resolver: this program is the server for these names, and for nothing else.
        for (scope, first, second) in [
            (.listed, "192.0.2.53 dns 192.0.2.53 for e.invalid", "192.0.2.53,198.51.100.20 dns 192.0.2.53 for e.invalid"),
            (.unlisted, "0.0.0.0,192.0.2.53 - 192.168.1.0,203.0.113.9 dns 192.0.2.53 for e.invalid", "0.0.0.0,192.0.2.53 - 192.168.1.0,198.51.100.20,203.0.113.9 dns 192.0.2.53 for e.invalid")
        ] as [(ManagedTrafficScope, String, String)] {
            ManagedSiteLookup.become(vpn: ["www.e.invalid": ["198.51.100.66"]], system: ["www.e.invalid": ["198.51.100.20"], "fake.e.invalid": ["198.18.0.9"]])
            run = try Run(rules: "*.e.invalid", scope: scope, dns: "192.168.1.1"); await run.connected()
            precondition(applied() == first, applied())
            // Non-DNS packets addressed to our fake server must never escape.
            // Use a slice whose address and start index are not aligned.
            var other = Data([0, 0x45] + [UInt8](repeating: 0, count: 15) + [192, 0, 2, 53])
            other[10] = 6
            precondition(SplitterPacketFlowBackend.refuses!(other.dropFirst()))
            other[20] = 54
            precondition(!SplitterPacketFlowBackend.refuses!(other.dropFirst()))
            precondition(!ask("www.e.invalid", to: "192.0.2.54"))
            precondition(ask("fake.e.invalid", to: "192.0.2.53", id: 80)); await wait { sites(run) == [.unusable] }
            await wait { Asking.replies(run.provider, "fake.e.invalid", id: 80) == ["198.18.0.9"] }
            precondition(ask("www.e.invalid", to: "192.0.2.53")); await wait { run.provider.packetFlow.received.count == 2 }
            precondition(applied() == second && Asking.replies(run.provider, "www.e.invalid") == ["198.51.100.20"] && sites(run) == [.used(1)], applied())
            precondition(ask("mail.e.invalid", 15, to: "192.0.2.53") && ask("www.other.invalid", to: "192.0.2.53")); await wait { run.provider.packetFlow.received.count == 4 }
            precondition(Asking.replies(run.provider, "www.other.invalid") == ["refused"])
            run.stop(); await finished()
        }

        // The part for selected applications hears where the tunnel runs once it works, about every
        // other network, and at the end first of all.
        ToldPaths.listen()
        run = try Run(rules: "", scope: .unlisted); precondition(ToldPaths.take() == []); await run.connected()
        precondition(ToldPaths.take() == ["en0 0.0.0.0/0"])
        ManagedUnderlayMonitor.latest!.become(.failure(.network)); await wait { count("network_waiting") == 1 }
        precondition(ToldPaths.take() == ["- 0.0.0.0/0"])
        ManagedUnderlayMonitor.latest!.become(.success(.init(gateway: "10.1.2.1", lan: "10.1.2.0/24", interface: "en7"))); await wait { count("network_followed") == 1 }
        precondition(ToldPaths.take() == ["en7 0.0.0.0/0"])
        run.stop(); precondition(ToldPaths.take() == ["end"]); await finished(); precondition(ToldPaths.take() == [])
        // A list of countries alone: the tunnel is there, takes nothing by its address and leaves the
        // resolvers of the Mac as they are. The other part passes in what belongs there (ADR-RULE-GEO-01).
        run = try Run(rules: "", scope: .relayed); await run.connected()
        precondition(applied() == "192.0.2.53" && applied6() == "none" && sites(run) == [], applied())
        precondition(ToldPaths.listed == "192.0.2.53/32"); precondition(ToldPaths.take() == ["en0 0.0.0.0/0"])
        run.stop(); await finished(); precondition(ToldPaths.take() == ["end"])
        // What the list names is told with every change.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20"]])
        run = try Run(rules: "a.invalid\n10.77.0.0/24"); await run.connected(); await wait { sites(run) == [.used(1)] }
        precondition(ToldPaths.listed.contains("198.51.100.20/32") && ToldPaths.listed.contains("10.77.0.128/25"), ToldPaths.listed)
        run.stop(); await finished(); _ = ToldPaths.take()
        ManagedTunnelPaths.changed = nil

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
