// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
import ExternalFlowWire
import PolicyCore
import SwiftUI
import XCTest
@testable import ExternalPreview
@testable import ProviderConfiguration

/// Draws the screens of the product into image files, to look at them without a signed build:
/// VPNSPLITTER_SCREENS=/some/folder swift test --filter ScreenTests
/// Only synthetic data, no system changes. Without the folder nothing is drawn.
@MainActor
final class ScreenTests: XCTestCase {
    private var folder: URL!

    /// Only the screens whose name starts like this, when it is set.
    private let only = ProcessInfo.processInfo.environment["VPNSPLITTER_SCREENS_ONLY"] ?? ""

    private func draw(_ name: String, _ view: some View, width: CGFloat, height: CGFloat? = nil) async throws {
        guard name.hasPrefix(only) else { return }
        let windows = [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)].map { scheme, look in
            let host = NSHostingView(rootView: AnyView(view.background(SplitStyle.background).foregroundStyle(SplitStyle.ink)))
            host.appearance = NSAppearance(named: look)
            let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: width, height: height ?? 100), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = host.appearance
            window.contentView = host
            window.setContentSize(.init(width: width, height: height ?? host.fittingSize.height))
            window.orderBack(nil)
            return (scheme, window, host)
        }
        try await Task.sleep(for: .milliseconds(350))
        for (scheme, window, host) in windows {
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name)-\(scheme).png"))
            window.close()
        }
    }

    func testDrawEveryScreen() async throws {
        guard let path = ProcessInfo.processInfo.environment["VPNSPLITTER_SCREENS"] else { throw XCTSkip("No folder for the images.") }
        folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let owl = NSImage(contentsOf: repository.appendingPathComponent("assets/branding/mascot-owl.webp"))
        owl?.setName("mascot-owl")

        let forkApps = ["Google Chrome", "ssh", "音乐"].enumerated().map { i, name in
            ExternalInstalledApplication(displayName: name, signingIdentifier: "org.example.demo\(i)",
                bundleIdentifier: nil, location: URL(fileURLWithPath: "/synthetic/app\(i).app"),
                verifiedCode: Data(repeating: UInt8(i+1), count: 20))
        }
        let house = try House(guardStore: only == "guard-", externalApps: only == "29-" ? forkApps : [ApplicationFixture.app]); defer { house.cleanup() }
        let product = house.product, port = house.vpn, power = product.power
        let preferences = SplitPreferences(store: house.base.defaults)
        try await house.saved()
        func home(_ name: String, _ kind: SplitKind = .application) async throws {
            try await draw(name, SplitHome(product: product), width: 860, height: 752)
        }
        func menu(_ name: String) async throws { try await draw(name, SplitMenu(product: product), width: 352) }
        func off() async throws {
            product.turn(.off); port.become(.idle)
            try await house.until { product.current == nil && !product.tunnel.locked && power.state == .off }
        }

        if only == "guard-" {
            product.protection.automatic = true
            try product.editor.add([.init(target: "203.0.113.0/24", routing: .init(.vpn))])
            product.protection.automatic = false
            try product.editor.add([.init(target: "192.0.2.4/32", routing: .init(.vpn)), .init(target: "198.51.100.0/24"),
                                    .init(kind: .domain, target: "example.org", routing: .init(.vpn))])
            try await house.saved()
            try await draw("guard-home", SplitHome(product: product), width: 880, height: 610)
            try await draw("guard-settings", SplitSettings(product: product, preferences: preferences), width: 580, height: 520)
            return
        }
        if only == "dns-" || only == "diagnosis-" {
            if only == "diagnosis-" {
                var report = try WebsiteReport("www.bilibili.com", list: .init())
                let samples = ["www.bilibili.com", "video.bilivideo.com", "images.hdslb.com"].map {
                    LiveConnection(source: "org.example.Browser", hostname: $0, region: "AU",
                                   udp: true, ipv6: false, rule: nil, uncertain: false, udp443: true)
                }
                report.receive(samples)
                try await draw("diagnosis-findings", WebsiteDiagnosisPanel(text: .constant(report.host), report: report,
                    supported: true, editable: true, remaining: nil, error: nil, begin: {}, stop: {}, review: {}), width: 650)
            }
            let group = ExternalSavedRule(kind: .geoSite, target: "bilibili-v1")
            try product.editor.add([group])
            try await house.saved()
            let list = try XCTUnwrap(product.lists.currentList(.except, source: .app))
            try product.split.chooseDNS(["bilivideo.com", "hdslb.com"], for: list)
            try await draw(only + "chooser", DNSChooser(product: product, list: list), width: 500)
            return
        }
        if only == "geosite-" {
            var draft = RuleDraft(original: nil, kind: .geoSite, way: .except)
            draft.group = "bilibili-v1"
            try await draw("geosite-editor", OrderedRuleEditor(product: product, original: nil, kind: .geoSite, suggestion: draft) {}, width: 523)
            try product.editor.add(draft.rows(for: .except))
            try await house.saved()
            try await home("geosite-home")
            return
        }
        if only == "live-" {
            var row = LiveConnection(source: "org.example.Browser", hostname: "video.example.org", region: "CN",
                                     udp: false, ipv6: false, rule: nil, uncertain: true)
            row.path = .direct
            row.bytes = 2345678
            let other = LiveConnection(source: "org.example.Browser", hostname: "images.example.org", region: "AU",
                                       udp: true, ipv6: false, rule: nil, uncertain: false, udp443: true)
            var six = LiveConnection(source: "org.example.Browser", hostname: "cdn.example.org", region: "CN",
                                     udp: true, ipv6: true, rule: nil, uncertain: true, udp443: true)
            six.ipv6PathUnavailable = true
            try await draw("live-connections", LiveConnectionsPanel(product: product, split: product.split,
                           connections: [row, other, six], speeds: LiveRates(), failed: false, draft: .constant(nil)),
                           width: 870, height: 540)
            return
        }
        if only == "29-" {
            let site = ExternalSavedRule(kind: .domainSuffix, target: "github.com", routing: .init(.vpn))
            try product.editor.add([site])
            try product.editor.add(forkApps)
            try product.editor.set(.vpn, for: product.rules[2])
            try product.editor.enable(product.rules[3], false)
            try product.editor.add("203.0.113.0/24")
            try product.editor.add(regions: ["CN"])
            try product.editor.move(product.rules[3].id, to: product.rules[5].id)
            try await house.saved()
            try await draw("29-off", SplitHome(product: product), width: 780, height: 600)
            house.base.port.orderedHits = [128, 342, 6, 41, 905]
            product.turn(.except)
            try await house.until { power.state == .on }
            try await draw("29-home", SplitHome(product: product), width: 960, height: 650)
            try await menu("29-menu")
            let input = SimulationInput(application: forkApps[0].id, host: "api.github.com")
            let trace = try RuleTest(product, input: input)
            let first = try RuleTest(product, input: input, prefer: product.rules[1].id)
            try await draw("29-run", RuleSimulation(product: product, input: input, result: trace), width: 710)
            try await draw("29-alt", RuleSimulation(product: product, input: input, result: first), width: 710)
            try await draw("29-add", OrderedRuleEditor(product: product, original: nil, kind: .site) {}, width: 523)
            try await off()
            try product.editor.add("a-long-hostname.for-layout-testing.example.org")
            try product.editor.move(product.rules[6].id, to: site.id)
            try await house.saved()
            try await draw("29-narrow", SplitHome(product: product), width: 780, height: 600)
            return
        }
        if only == "28-" {
            let fixture = ProductVersion(info: ["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "20261229.0000"])
            let view = SplitHome(product: product, version: fixture)
            let apps = ["Calendar", "Notes", "Mail", "Preview"]
            let examples = apps.enumerated().map { index, title in
                ExternalInstalledApplication(displayName: title, signingIdentifier: "org.example.demo\(index)",
                    bundleIdentifier: nil, location: URL(fileURLWithPath: "/synthetic/app\(index).app"),
                    verifiedCode: Data(repeating: UInt8(index + 1), count: 20))
            }
            house.installed = examples
            try product.editor.add(examples)
            try product.editor.add("example.com\n*.example.org")
            try product.editor.add(regions: ["JP"])
            try await house.saved()
            await product.checkApplications()
            try await draw("28-home", view, width: 860, height: 752)
            try await draw("28-compact", view, width: 780, height: 600)
            return
        }
        if only == "27-" {
            let cli = ExternalInstalledApplication(displayName: "Claude Code（命令行）", signingIdentifier: "com.anthropic.claude-code",
                bundleIdentifier: nil, location: URL(fileURLWithPath: "/synthetic/cli"), verifiedCode: Data(repeating: 1, count: 20),
                team: "Example", command: true)
            house.installed.append(cli)
            let handler = RuleApplication(name: "Claude Code URL Handler", identifier: cli.id)
            try product.editor.add([ApplicationFixture.rule, handler.rule(UUID()), ApplicationFixture.region])
            try await house.saved()
            await product.checkApplications()
            let audit = try XCTUnwrap(product.applicationAudit)
            try await home("27-issue")
            try await draw("27-details", ApplicationIssuesPanel(product: product, audit: audit, locate: { _ in }), width: 609)
            return
        }

        // MARK: Next to the VPN of another application
        try await home("01-empty")
        let example = RuleApplication(name: "Chat", identifier: ApplicationFixture.id)
        let scoped = ExternalSavedRule(kind: .domainSuffix, target: "example.com", routing: .init(.vpn, application: example))
        let shared = ExternalSavedRule(kind: .domainSuffix, target: "github.com", routing: .init(.vpn))
        try product.editor.save(shared, replacing: nil)
        try product.editor.add([ApplicationFixture.app])
        try product.editor.save(ApplicationFixture.region, replacing: nil)
        try await house.saved()
        try await home("26-order-off")
        try await draw("26-order-editor", OrderedRuleEditor(product: product, original: shared, kind: .site) {}, width: 490)
        try await draw("26-order-add", OrderedRuleEditor(product: product, original: nil, kind: .site) {}, width: 490)
        try await draw("26-order-legacy", OrderedRuleEditor(product: product, original: scoped, kind: .site) {}, width: 490)
        try await draw("26-order-simulation", RuleSimulation(product: product, input: .init(application: ApplicationFixture.id, host: "api.github.com", address: "1.2.3.4")), width: 710)
        try await draw("26-order-plans", RulePlanManager(product: product), width: 534)
        try await draw("26-order-regions", OrderedRuleEditor(product: product, original: nil, kind: .region) {}, width: 490)
        try await draw("26-order-overview", RuleOverview(product: product), width: 468)
        product.turn(.except)
        try await house.until { power.state == .on }
        try await home("26-order-running")
        try await menu("26-order-menu")
        try await off()
        try product.lists.edit(.except) { $0 = [] }
        try await house.saved()
        house.base.network.tunnelIndex = 42
        product.tryIPv6 = true
        try product.editor.add([ApplicationFixture.app])
        house.base.port.ipv6Match = true
        try product.editor.add("2600:1::/64")
        try product.editor.add(regions: ["CN"])
        try await house.saved()
        UserDefaults.standard.set(SplitSettingsTab.advanced.rawValue, forKey: "splitSettingsTab")
        try await draw("25-ipv6-settings", SplitSettings(product: product, preferences: preferences), width: 580, height: 520)
        UserDefaults.standard.removeObject(forKey: "splitSettingsTab")
        product.turn(.except)
        try await house.until { power.state == .on && product.ipv6Active }
        try await home("25-ipv6-applications")
        try await home("25-ipv6-addresses", .address)
        try await home("25-ipv6-regions", .region)
        try await off()
        house.base.port.ipv6Match = false
        product.tryIPv6 = false
        try product.lists.edit(.except) { $0 = [] }
        try await house.saved()
        let apps = [("Safari", "com.apple.Safari", true), ("地图", "com.apple.Maps", true), ("音乐", "com.apple.Music", false)].map {
            ExternalSavedRule(kind: .application, target: $0.0, applicationIdentifier: $0.1, enabled: $0.2)
        }
        try product.editor.add("example.com\n*.example.org\n203.0.113.0/24\n192.0.2.10"); try product.editor.add(apps)
        try await house.saved()
        try await home("02-off"); try await home("02-off-sites", .site)
        try await home("02-off-regions-empty", .region)
        try product.editor.add(regions: ["CN", "HK", "MO"]); try await house.saved(); try await home("02-off-regions", .region)
        try await draw("24-regions", RegionPicker(catalog: product.regions, saved: ["HK"], chosen: ["CN", "JP"]) { _ in }, width: 470, height: 520)
        try await draw("24-regions-search", RegionPicker(catalog: product.regions, saved: [], query: "岛") { _ in }, width: 470, height: 520)
        try await draw("24-regions-missing", RegionPicker(catalog: nil, saved: []) { _ in }, width: 470, height: 520)
        product.turn(.only); try await home("02-off-only-explained")
        product.dismissNotice()
        try product.lists.edit(.except) { $0 = [ApplicationFixture.rule] + $0.filter { $0.kind == .ipCIDR || $0.kind == .region } } // What the synthetic system knows.
        try await house.saved()
        product.turn(.except); try await house.until { power.state == .on && product.sites.phase == .running }
        try await home("03-on"); try await home("03-on-addresses", .address); try await home("03-on-regions", .region); try await menu("03-on-menu")
        let dual = SiteQuery(resolve: { _ in [try IPv4Address("203.0.114.42")] }, ways: { _ in [.tunnel("utun4")] },
                             resolve6: { _ in [try IPv6Address("2001:db8::42")] }, ways6: { _ in [.direct("en0")] }, systemProxy: { false })
        try await draw("20-query-dual", SiteQuerySheet(product: product, text: "example.net", query: dual), width: 520, height: 600)
        house.base.network.vpn = false; house.base.changes.note(); try await house.until { power.state == .paused(.vpn) }
        try await home("04-waits")
        house.base.network.vpn = true
        try await off()

        // MARK: A VPN from a file
        product.look(at: .wireGuard)
        try await home("05-no-file"); try await menu("05-no-file-menu")
        let ovpn = house.root.appendingPathComponent("公司网络.ovpn")
        try Data("""
        client
        remote vpn.example.com 1194
        auth-user-pass
        up /bin/true
        redirect-gateway def1
        <ca>
        -----BEGIN CERTIFICATE-----
        U1lOVEhFVElD
        -----END CERTIFICATE-----
        </ca>
        """.utf8).write(to: ovpn)
        try await draw("06-import", ConnectionImportSheet(product: product), width: 480)
        try await draw("06-import-account", ConnectionImportSheet(product: product, dropped: ovpn), width: 480, height: 640)
        let parts = house.root.appendingPathComponent("分开的文件.ovpn")
        try Data("client\nremote vpn.example.com 1194\nca ca.crt\ncert client.crt\nkey client.key\n".utf8).write(to: parts)
        try await draw("06-import-files", ConnectionImportSheet(product: product, dropped: parts), width: 480, height: 420)
        for name in ["备用网络", "公司网络"] {
            let (draft, bytes) = try ConnectionImport.read(ovpn).connection(named: name, username: "tester", password: "synthetic", keyPassword: "")
            try await product.connections.add(draft, file: bytes)
        }
        house.installed = apps.enumerated().map { index, rule in
            .init(displayName: rule.target, signingIdentifier: rule.applicationIdentifier!, bundleIdentifier: rule.applicationIdentifier!,
                  location: URL(fileURLWithPath: "/synthetic/\(rule.target).app"), verifiedCode: Data(repeating: UInt8(index + 1), count: 20))
        }
        house.base.port.answers = 1
        product.look(at: .openVPN); product.show(.only)
        let draft = try XCTUnwrap(product.connection)
        try await home("07-only-empty"); try await home("07-only-empty-sites", .site)
        try product.editor.add(Array(apps.prefix(2)))
        try product.editor.add("intranet.example.com\nwiki.example.com\ntypo.example.com\nnew.example.com\n*.corp.example.com\n10.20.0.0/16")
        try await house.saved()
        product.turn(.only); try await house.until { product.tunnel.phase == .connecting }
        try await home("08-connecting", .site)
        port.sites = [.used(2), .unusable, .unanswered, .looking, .used(3)]; port.traffic = .init(sent: 35_400_000, received: 1_234_567_890)
        try await house.answer()
        try await house.until { product.tunnel.sites.count == 5 && product.tunnel.details?.traffic.received ?? 0 > 0 }
        try await house.until { !product.tunnel.programs.traffic.isEmpty }
        try await home("09-only", .site); try await home("09-only-apps"); try await menu("09-only-menu")
        try await draw("09-card", ConnectionCard(product: product, draft: draft) { _ in }, width: 292)
        // One question about a website, with answers that need no network.
        func question(_ name: String, _ text: String, _ addresses: [UInt32], _ way: ExternalIPv4PathProbe.Way) async throws {
            let query = SiteQuery(resolve: { _ in addresses.map(IPv4Address.init(rawValue:)) }, ways: { $0.map { _ in way } }, systemProxy: { false })
            try await draw(name, SiteQuerySheet(product: product, text: text, query: query), width: 520, height: 590)
        }
        try await question("20-query-list", "intranet.example.com", [0x5DB8_D822], .tunnel("utun4"))
        try await question("20-query-differs", "https://wiki.example.com/start", [0x5DB8_D823, 0x5DB8_D824], .direct("en0"))
        try await question("20-query-problem", "typo", [], .none)
        try product.editor.add("late.example.com"); try await house.saved()
        try await home("10-changed", .site)
        try await draw("21-help", SplitHelp(product: product), width: 500, height: 560)
        try await off()
        try await question("20-query-off", "www.example.net", [0xCB00_7201], .direct("en0"))
        port.reason = .credentials; product.turn(.only); try await house.until { product.tunnel.phase == .connecting }
        port.become(.idle); try await house.until { product.notice?.action == .account }
        try await home("11-password", .site)
        try await draw("12-account", ConnectionAccountSheet(connections: product.connections, draft: draft, connect: {}), width: 420, height: 400)
        try await draw("13-manage", ConnectionManager(product: product), width: 500, height: 330)
        port.reason = nil; product.dismissNotice()
        product.turn(.except); try await house.answer()
        try await home("14-everything")
        try product.lists.edit(.except) { $0 = apps + $0.filter { $0.kind == .ipCIDR } }
        try await house.until { product.tunnel.programs.traffic.count == 2 }
        try await home("16-except-apps")
        house.base.port.question = { throw ApplicationSplitFailure.configurationRefused }
        try product.lists.edit(.except) { $0[2].enabled = true }
        try await house.until { product.tunnel.programs.phase == .failed }
        try await home("16-except-apps-refused")
        house.base.port.question = nil
        try await off()
        try await draw("15-list", RuleImportSheet(product: product, incoming: .init(way: .except, rules: apps + [.init(kind: .domain, target: "example.com")])), width: 430)

        // MARK: Settings
        // Written by tools/external/licenses.py; without it the row is not there, as in a development build.
        let licenses = OpenSourceComponent.read(ProcessInfo.processInfo.environment["VPNSPLITTER_LICENSES"].map { URL(fileURLWithPath: $0) })
        if let core = licenses.first(where: { $0.license == "MPL-2.0" }) {
            try await draw("33-licenses", OpenSourceSheet(components: licenses), width: 640, height: 490)
            try await draw("33-license", OpenSourceSheet(components: licenses, shown: core), width: 640, height: 490)
        }
        for tab in SplitSettingsTab.allCases {
            UserDefaults.standard.set(tab.rawValue, forKey: "splitSettingsTab")
            try await draw("30-settings-\(tab)", SplitSettings(product: product, preferences: preferences, components: licenses), width: 580, height: 520)
        }
        UserDefaults.standard.removeObject(forKey: "splitSettingsTab")
        house.items.status = .requiresApproval; product.login.refresh()
        house.notes.status = .denied; await product.alerts.refresh()
        try await draw("30-settings-login-denied", SplitSettings(product: product, preferences: preferences, components: licenses), width: 580, height: 520)
        // The uninstall, on parts that do nothing.
        try await draw("31-remove", SplitRemovalSheet(removal: SplitRemoval { _ in false }, offersConnections: true), width: 480)
        let half = SplitRemoval { step in
            if step == .configurations { throw SplitRemoval.Failure.data }
            return step == .networkExtension
        }
        half.start(erasing: true)
        for _ in 0..<400 where half.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
        try await draw("31-remove-half", SplitRemovalSheet(removal: half, offersConnections: true), width: 480)
        let whole = SplitRemoval { $0 == .networkExtension }
        whole.start(erasing: false)
        for _ in 0..<400 where whole.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
        try await draw("31-remove-done", SplitRemovalSheet(removal: whole, offersConnections: true), width: 480)
    }
}
#endif
