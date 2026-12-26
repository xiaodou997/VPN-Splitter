// SPDX-License-Identifier: MIT
import Foundation
import NetworkExtension
@testable import ProviderConfiguration

private func profile(_ servers: String...) -> Data {
    let lines = servers.map { "remote \($0) 1194" }.joined(separator: "\n")
    return Data("client\n\(lines)\nauth-user-pass\n<ca>\n-----BEGIN CERTIFICATE-----\nU1lOVEhFVElD\n-----END CERTIFICATE-----\n</ca>".utf8)
}

@main struct OpenVPNSessionHarness {
    @MainActor static func main() async throws {
        var scenarios = 0
        var engine: OpenVPNEngine { OpenVPNEngine.latest }
        /// The engine always ends before the settings are removed, and what was never asked for is not removed.
        func finished(started: Bool = true, settings: Bool = true) async {
            await wait { count("finishRun") > 0 }
            precondition(count("engineStop") == (started ? 1 : 0) && count("clear") == (settings ? 1 : 0), "\(Trace.shared.read())")
            if settings { precondition(index("engineStop") < index("clear")) }
            precondition(count("backend_quiescent_network_restore_NOT_OBSERVED") == 1)
            Trace.shared.reset(); ManagedUnderlayMonitor.first = .success(.init()); ManagedServerNames.become([:]); ManagedSiteLookup.become(); scenarios += 1
        }
        func running(_ data: Data = profile("203.0.113.9"), rules: String = "10.77.0.0/24", scope: ManagedTrafficScope = .listed,
                     separates: NETunnelProviderRoutingMethod = .destinationIP, dns: [String] = [], mtu: Int = 0,
                     address6: String? = nil, routes6: [String] = []) async throws -> Run {
            let run = try Run(data, rules: rules, scope: scope, separates: separates)
            await wait { count("engineStart") == 1 }
            engine.assign(mtu: mtu, dns: dns, address6: address6, routes6: routes6)
            await run.connected()
            precondition(index("engineStart") < index("apply") && index("apply") < index("engineOpen"))
            return run
        }

        // The server assigns, the system takes the settings, then packets pass. The proposed
        // routes and resolvers change nothing for listed targets.
        var run = try await running(dns: ["10.77.0.53"])
        precondition(applied().hasPrefix("10.77.0.0,10.77.0.3,") && !applied().contains("dns 10"), applied())
        precondition(count("assigned routes=2 default=1 dns=1 mtu=0 ipv6=0 routes6=0") == 1 && count("reasserting") == 0)
        run.stop(); await finished()
        // Everything but the rules: every server, the local network and the rules stay direct.
        run = try await running(profile("203.0.113.9", "203.0.113.10"), rules: "198.51.100.0/24", scope: .unlisted, dns: ["10.8.0.1", "198.51.100.7", "10.8.0.1"])
        precondition(applied() == "0.0.0.0 - 192.168.1.0,198.51.100.0,203.0.113.9,203.0.113.10 dns 10.8.0.1", applied())
        run.stop(); await finished()
        // Selected applications.
        run = try await running(rules: "", scope: .applications, separates: .sourceApplication)
        run.stop(); await finished()
        for (scope, separates) in [(ManagedTrafficScope.applications, NETunnelProviderRoutingMethod.destinationIP), (.unlisted, .sourceApplication)] {
            do { _ = try Run(profile("203.0.113.9"), rules: "", scope: scope, separates: separates); fatalError("started") }
            catch { precondition(error as? ManagedRunFailure == .routing) }
            precondition(Trace.shared.read().isEmpty); scenarios += 1
        }

        // Every reason of the server or the core reaches the app before anything was changed.
        for reason in [ManagedRunFailure.credentials, .oneTimeCode, .serverIdentity, .clientIdentity, .refused, .keyPassword, .noAddress, .encryption, .engine] {
            run = try Run(profile("203.0.113.9")); await wait { count("engineStart") == 1 }
            engine.say(.ended(reason)); await wait { run.result != nil }
            precondition(run.session.reason == reason && count("cancel") == 0); await finished(settings: false)
        }
        // The server says nothing in the time of a start (the harness shortens nothing: stopped by the user here).
        run = try Run(profile("203.0.113.9")); await wait { count("engineStart") == 1 }
        run.stop(); await wait { run.result != nil }; await finished(settings: false)
        // Stopped while the system still applies the settings: removed after it answered, nothing passes.
        Trace.shared.holdsSettings = true
        run = try Run(profile("203.0.113.9")); await wait { count("engineStart") == 1 }
        engine.assign(); await wait { count("apply") == 1 }
        run.stop(); await wait { run.result != nil }
        precondition(count("clear") == 0 && count("engineOpen") == 0); Trace.shared.release(); await finished()
        // The system refuses the settings.
        Trace.shared.refusesSettings = true
        run = try Run(profile("203.0.113.9")); await wait { count("engineStart") == 1 }
        engine.assign(); await wait { run.result != nil }
        precondition(run.session.reason == .settings && count("engineOpen") == 0); await finished()
        // The server assigns an address that cannot be used, or one inside its own way out.
        for address in ["127.0.0.1", "0.0.0.0"] {
            run = try Run(profile("203.0.113.9")); await wait { count("engineStart") == 1 }
            engine.assign(address); await wait { run.result != nil }
            precondition(run.session.reason == .noAddress, "\(String(describing: run.session.reason))"); await finished(settings: false)
        }
        // The app is gone; the server ends a running session.
        run = try await running(); run.broker.close(run.connection); await finished()
        run = try await running(); engine.say(.ended(.refused)); await wait { count("cancel 15") == 1 }; await finished()

        // The core lost the server: routes stay, nothing passes, the same assignment needs no new settings.
        run = try await running()
        engine.say(.reconnecting); await wait { run.provider.reasserting }
        precondition(count("engineOpen") == 1)
        engine.assign(); await wait { !run.provider.reasserting && count("engineOpen 2") == 1 }
        precondition(count("apply") == 1 && count("resumed") == 1)
        // Another address needs them. A session lost meanwhile is not opened.
        Trace.shared.holdsSettings = true
        engine.say(.reconnecting); engine.assign("10.77.0.9"); await wait { count("apply") == 2 }
        engine.say(.reconnecting); await wait { count("reconnecting") == 3 }
        Trace.shared.holdsSettings = false; Trace.shared.release()
        try await Task.sleep(for: .milliseconds(50))
        precondition(count("engineOpen") == 2 && run.provider.reasserting)
        engine.assign("10.77.0.9"); await wait { count("engineOpen 4") == 1 && !run.provider.reasserting }
        // Another network: settings for it first, then a new session. No network: no attempts.
        let network = ManagedUnderlayMonitor.latest!
        network.become(.success(.init(gateway: "10.77.0.129", lan: "10.77.0.128/25")))
        await wait { count("engineReconnect") == 1 }
        precondition(count("apply") == 3 && !applied().contains("10.77.0.128") && run.provider.reasserting)
        engine.assign("10.77.0.9"); await wait { !run.provider.reasserting }
        network.become(.failure(.network)); await wait { count("enginePause") == 1 && run.provider.reasserting }
        network.become(.success(.init())); await wait { count("engineReconnect") == 2 }
        engine.assign("10.77.0.9"); await wait { !run.provider.reasserting }
        run.session.woke(); await wait { count("engineReconnect") == 3 }
        engine.assign("10.77.0.9"); await wait { !run.provider.reasserting }
        // A network that makes the rule impossible ends the run and says why.
        network.become(.success(.init(gateway: "10.0.0.1", lan: "10.0.0.0/8")))
        await wait { count("cancel 6") == 1 }; await finished()

        // Names: the server moved while the session was lost. A late word of the old core is ignored.
        ManagedServerNames.become(["a.invalid": "203.0.113.9", "b.invalid": "203.0.113.10"])
        run = try await running(profile("a.invalid", "gone.invalid", "b.invalid"))
        precondition(count("engineStart 203.0.113.9,203.0.113.10") == 1)
        // Which server of the file it is, never where. The traffic goes on over a new core.
        var report: ManagedRunReport { run.authorization!.current }
        engine.count(900, 0); engine.count(0, 70)
        precondition(report.server == 0 && report.traffic == .init(sent: 900, received: 70))
        ManagedServerNames.become(["a.invalid": "203.0.113.77"])
        engine.say(.reconnecting); await wait { count("engineStart 203.0.113.77,203.0.113.10") == 1 }
        engine.say(.ended(.credentials), run: 1); engine.assign(run: 1)
        engine.assign(server: "203.0.113.77"); await wait { !run.provider.reasserting }
        precondition(count("engineOpen") == 2 && count("cancel") == 0)
        engine.count(100, 0)
        precondition(report.server == 0 && report.traffic == .init(sent: 1000, received: 70))
        for (server, place) in [("203.0.113.10", 2), ("203.0.113.9", nil)] as [(String, Int?)] { // The old address is not in the file any more.
            engine.say(.reconnecting); await wait { run.provider.reasserting }
            engine.assign(server: server); await wait { !run.provider.reasserting }
            precondition(report.server == place)
        }
        run.stop(); await finished()

        // Websites, with the resolver that the server assigned: it answers for them alone.
        func sites(_ run: Run) -> [ManagedSiteState]? { run.authorization?.current.sites }
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20"]], system: ["a.invalid": ["198.51.100.66"]])
        run = try await running(rules: "a.invalid", dns: ["10.8.0.1"])
        await wait { sites(run) == [.used(1)] }
        precondition(applied() == "10.8.0.1,198.51.100.20 dns 10.8.0.1 for a.invalid" && count("apply") == 2, "\(Trace.shared.read())")
        precondition(count("reasserting") == 0 && count("engineOpen") == 1 && count("engineReconnect") == 0)
        // New addresses while the session is lost wait for the next one, which may bring another resolver.
        engine.say(.reconnecting); await wait { run.provider.reasserting }
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.21"]])
        try await Task.sleep(for: .milliseconds(100))
        precondition(count("apply") == 2)
        engine.assign(dns: ["10.8.0.2"]); await wait { !run.provider.reasserting }
        await wait { sites(run) == [.used(2)] }
        precondition(applied() == "10.8.0.2,198.51.100.20 dns 10.8.0.2 for a.invalid", applied()) // Two neighbours are one route.
        run.stop(); await finished()
        // No resolver of the VPN and nothing else to route: the system's answers come before the settings.
        ManagedSiteLookup.become(system: ["a.invalid": ["198.51.100.20"]])
        run = try await running(rules: "a.invalid")
        precondition(count("apply") == 1 && applied() == "198.51.100.20" && sites(run) == [.used(1)], "\(Trace.shared.read())")
        run.stop(); await finished()
        run = try Run(profile("203.0.113.9"), rules: "a.invalid"); await wait { count("engineStart") == 1 }
        engine.assign(); await wait(8) { run.result != nil }
        precondition(run.session.reason == .siteName); await finished(settings: false)
        ManagedSiteLookup.become(silent: true)
        run = try Run(profile("203.0.113.9"), rules: "a.invalid"); await wait { count("engineStart") == 1 }
        engine.assign(); try await Task.sleep(for: .milliseconds(200))
        precondition(run.result == nil && count("apply") == 0)
        run.stop(); await wait(2) { run.result != nil }; await finished(settings: false)
        // Everything but the websites.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20"]])
        run = try await running(rules: "a.invalid", scope: .unlisted, dns: ["10.8.0.1"])
        await wait { sites(run) == [.used(1)] }
        precondition(applied() == "0.0.0.0 - 192.168.1.0,198.51.100.20,203.0.113.9 dns 10.8.0.1", applied())
        run.stop(); await finished()

        // Everything below a name, asked for by programs. After a lost session they go on with
        // the same addresses, and the next resolver is asked.
        ManagedSiteLookup.become(vpn: ["www.e.invalid": ["198.51.100.20"], "cdn.e.invalid": ["198.51.100.40"]])
        run = try await running(rules: "*.e.invalid", dns: ["10.8.0.1"])
        precondition(applied() == "10.8.0.1 dns 10.8.0.1 for e.invalid" && sites(run) == [.looking], applied())
        precondition(engine.takes(Asking.packet("www.e.invalid", to: "10.8.0.1")) && !engine.takes(Asking.packet("www.e.invalid", to: "10.8.0.2")))
        await wait { Asking.replies(run.provider, "www.e.invalid") == ["198.51.100.20"] }
        precondition(applied() == "10.8.0.1,198.51.100.20 dns 10.8.0.1 for e.invalid" && sites(run) == [.used(1)] && count("reasserting") == 0, applied())
        engine.say(.reconnecting); await wait { run.provider.reasserting }
        engine.assign(dns: ["10.8.0.2"]); await wait { !run.provider.reasserting }
        precondition(applied() == "10.8.0.2,198.51.100.20 dns 10.8.0.2 for e.invalid", applied())
        precondition(engine.takes(Asking.packet("cdn.e.invalid", to: "10.8.0.2")))
        await wait { Asking.replies(run.provider, "cdn.e.invalid") == ["198.51.100.40"] }
        precondition(sites(run) == [.used(2)] && applied().contains("198.51.100.40"), applied())
        run.stop(); await finished()
        // The server assigned no resolver, and everything but the list uses the VPN.
        ManagedSiteLookup.become(system: ["www.e.invalid": ["198.51.100.20"]])
        run = try await running(rules: "*.e.invalid", scope: .unlisted)
        precondition(applied() == "0.0.0.0,192.0.2.53 - 192.168.1.0,203.0.113.9 dns 192.0.2.53 for e.invalid", applied())
        precondition(engine.takes(Asking.packet("www.e.invalid", to: "192.0.2.53")))
        await wait { Asking.replies(run.provider, "www.e.invalid") == ["198.51.100.20"] }
        precondition(applied().contains("- 192.168.1.0,198.51.100.20,203.0.113.9"), applied())
        run.stop(); await finished()

        // The part for selected applications hears where the tunnel runs. A lost session keeps it.
        ToldPaths.listen()
        run = try await running(rules: "", scope: .unlisted)
        precondition(ToldPaths.take() == ["en0 -"])
        engine.say(.reconnecting); await wait { run.provider.reasserting }
        engine.assign(); await wait { !run.provider.reasserting }
        precondition(ToldPaths.take() == [])
        ManagedUnderlayMonitor.latest!.become(.failure(.network)); await wait { count("network_waiting") == 1 }
        precondition(ToldPaths.take() == ["- -"])
        ManagedUnderlayMonitor.latest!.become(.success(.init(interface: "en7"))); await wait { count("network_changed") == 1 }
        engine.assign(); await wait { !run.provider.reasserting }
        precondition(ToldPaths.take() == ["en7 -"])
        run.stop(); precondition(ToldPaths.take() == ["end"]); await finished()
        // A list of countries alone: a tunnel that takes nothing by its address, whatever the server
        // proposes, and the resolvers of the Mac stay (ADR-RULE-GEO-01).
        run = try await running(rules: "", scope: .relayed, dns: ["10.8.0.1"])
        precondition(applied() == "192.0.2.53" && applied6() == "none" && ToldPaths.listed == "192.0.2.53/32", applied())
        run.stop(); await finished(); _ = ToldPaths.take()
        run = try await running(rules: "198.51.100.0/24", scope: .unlisted)
        precondition(ToldPaths.listed.contains("198.51.100.0/24"), ToldPaths.listed)
        run.stop(); await finished(); _ = ToldPaths.take()
        ManagedTunnelPaths.changed = nil

        // IPv6 follows the list, whether the server carries it or not.
        ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::1"]])
        run = try await running(rules: "a.invalid", dns: ["10.8.0.1"])
        precondition(Trace.shared.read().first { $0.hasPrefix("six ") } == "six none")
        await wait { sites(run) == [.used(1)] }
        precondition(applied6() == "fd5b:7c1e:9a42::1 2001:db8::1/128 - " && count("ranges ") == 1, "\(Trace.shared.read())")
        // The next session has IPv6: its address and its ranges, and the website works with both.
        engine.say(.reconnecting); await wait { run.provider.reasserting }
        engine.assign(dns: ["10.8.0.1"], address6: "fd00::2", routes6: ["fd00::/64", "2001:db8::/32", "nonsense"])
        await wait { !run.provider.reasserting && sites(run) == [.used(2)] }
        precondition(applied6() == "fd00::2 2001:db8::1/128 - " && count("ranges fd00::/64,2001:db8::/32") == 1, "\(Trace.shared.read())")
        run.stop(); await finished()
        // Everything but the website. A size below IPv6's own leaves it alone.
        for (mtu, expected) in [(0, "fd5b:7c1e:9a42::1 ::/0 - 2001:db8::1/128"), (1279, "none")] {
            ManagedSiteLookup.become(vpn: ["a.invalid": ["198.51.100.20", "2001:db8::1"]])
            run = try await running(rules: "a.invalid", scope: .unlisted, dns: ["10.8.0.1"], mtu: mtu)
            await wait { sites(run) == [.used(2)] }
            precondition(applied6() == expected && count("ranges ") == 1, applied6())
            run.stop(); await finished()
        }
        // Without an address of its own the server's routes mean nothing. A link-local one is none.
        for address6 in [nil, "fe80::2"] {
            run = try await running(rules: "", scope: .applications, separates: .sourceApplication, address6: address6, routes6: ["::/0"])
            precondition(applied6() == "fd5b:7c1e:9a42::1 ::/0 - " && Trace.shared.read().contains("ranges "), "\(Trace.shared.read())")
            run.stop(); await finished()
        }

        // Reasons found before the core exists.
        for (first, server, rules, reason) in [
            (.failure(.network), "203.0.113.9", "10.77.0.0/24", .network), (.failure(.otherVPN), "203.0.113.9", "10.77.0.0/24", .otherVPN),
            (.success(.init()), "missing.invalid", "10.77.0.0/24", .serverName)
        ] as [(ManagedUnderlayMonitor.State, String, String, ManagedRunFailure)] {
            ManagedUnderlayMonitor.first = first
            run = try Run(profile(server), rules: rules); await wait { run.result != nil }
            precondition(run.session.reason == reason); await finished(started: false, settings: false)
        }
        // The rule lies inside the local network.
        run = try Run(profile("203.0.113.9"), rules: "192.168.1.0/25"); await wait { count("engineStart") == 1 }
        engine.assign(); await wait { run.result != nil }
        precondition(run.session.reason == .ruleConflict); await finished(settings: false)
        print("openvpn-session=PASS scenarios=\(scenarios) session_controller_planning_delivery=ACTUAL system_network_engine=TEST_DOUBLES network=NOT_APPLIED")
    }
}
