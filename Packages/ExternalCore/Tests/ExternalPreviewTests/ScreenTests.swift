// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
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

    private func draw(_ name: String, _ view: some View, width: CGFloat, height: CGFloat? = nil) async throws {
        for (scheme, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: view.background(SplitStyle.background).foregroundStyle(SplitStyle.ink))
            host.appearance = NSAppearance(named: look)
            let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: width, height: height ?? 100), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = host.appearance
            window.contentView = host
            window.setContentSize(.init(width: width, height: height ?? host.fittingSize.height))
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(350))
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

        let base = ApplicationFixture(); defer { base.cleanup() }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpn-splitter-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let lists = ExternalProfilesModel(store: ExternalProfileStore(directory: root.appendingPathComponent("lists")))
        let split = base.make(), sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let pace = SplitSwitch.Pace(retries: [.milliseconds(20)], settle: .milliseconds(1), look: .milliseconds(50), approval: .milliseconds(5), approvalLimit: .milliseconds(200))
        let power = SplitSwitch(split: split, sites: sites, pace: pace, workspace: { try await lists.confirmedWorkspace() }, watch: { _ in })
        let files = ManagedConfigurationFiles(backend: SavedItems(), own: SavedItems()), port = ConnectionPort()
        let tunnel = ManagedConnection(enabled: true, files: files, openPort: { port }, otherVPN: { false }, allowExtension: { _ in },
            programs: { _ in [ManagedApplicationRule(identifier: "org.example.Mail", requirement: "identifier Mail")!] },
            network: { .init(interface: "en0") }, defaults: base.defaults)
        let connections = ConnectionSelection(drafts: ConnectionDrafts(directory: root.appendingPathComponent("drafts")), files: files, defaults: base.defaults)
        let items = LoginItems()
        let product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel, connections: connections, external: lists,
                                   login: LoginStart(items.system, defaults: base.defaults))
        let preferences = ConsumerPreferences(store: base.defaults)
        func idle() async throws {
            for _ in 0..<400 where product.list.busy || connections.locked { try await Task.sleep(for: .milliseconds(5)) }
        }
        func home(_ name: String) async throws { try await draw(name, SplitHome(product: product, preferences: preferences), width: 700, height: 680) }

        try await idle()
        try await home("1-welcome")
        preferences.welcomed = true
        try await home("2-empty")
        let apps = [("Safari", "com.apple.Safari", true), ("地图", "com.apple.Maps", true), ("音乐", "com.apple.Music", false)].map {
            ExternalSavedRule(kind: .application, target: $0.0, applicationIdentifier: $0.1, enabled: $0.2)
        }
        try lists.insert(apps + [.init(kind: .domain, target: "example.com"), .init(kind: .ipCIDR, target: "192.0.2.10/32")])
        try await idle()
        try await home("3-list")
        try lists.insert([ApplicationFixture.rule], asNew: "上网") // The application that the synthetic system knows.
        try await idle()
        product.press()
        for _ in 0..<400 where power.state != .on { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(power.state, .on)
        try await home("3-on")
        product.press()
        for _ in 0..<400 where product.active { try await Task.sleep(for: .milliseconds(5)) }

        let ovpn = root.appendingPathComponent("公司网络.ovpn")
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
        try await draw("4-import-wanted", ConnectionImportSheet(connections: connections, locked: false, wanted: .wireGuardApplications, takesOpenVPN: true) {}, width: 480)
        try await draw("4-import", ConnectionImportSheet(connections: connections, locked: false, takesOpenVPN: true) {}, width: 480)
        try await draw("5-import-account", ConnectionImportSheet(connections: connections, locked: false, dropped: ovpn, takesOpenVPN: true) {}, width: 480, height: 700)
        let parts = root.appendingPathComponent("分开的文件.ovpn")
        try Data("client\nremote vpn.example.com 1194\nca ca.crt\ncert client.crt\nkey client.key\n".utf8).write(to: parts)
        try await draw("6-import-files", ConnectionImportSheet(connections: connections, locked: false, dropped: parts, takesOpenVPN: true) {}, width: 480, height: 420)

        let (draft, bytes) = try ConnectionImport.read(ovpn).connection(named: "公司网络", username: "tester", password: "synthetic", keyPassword: "")
        _ = try await connections.add(draft, file: bytes, mode: .wireGuardApplications)
        try await idle()
        try await home("7-vpn-empty")
        try product.list.insert(Array(apps.prefix(2)))
        try await idle()
        try await home("8-vpn-list")
        try await draw("9-account", ConnectionAccountSheet(connections: connections, draft: draft, connect: {}), width: 420, height: 400)
        try await draw("10-manage", ConnectionManager(connections: connections, locked: false), width: 500, height: 330)
        // Written by tools/external/licenses.py; without it the row is not there, as in a development build.
        let licenses = OpenSourceComponent.read(ProcessInfo.processInfo.environment["VPNSPLITTER_LICENSES"].map { URL(fileURLWithPath: $0) })
        if let core = licenses.first(where: { $0.license == "MPL-2.0" }) {
            try await draw("22-licenses", OpenSourceSheet(components: licenses), width: 640, height: 490)
            try await draw("23-license", OpenSourceSheet(components: licenses, shown: core), width: 640, height: 490)
        }
        for tab in SplitSettingsTab.allCases {
            UserDefaults.standard.set(tab.rawValue, forKey: "splitSettingsTab")
            try await draw("11-settings-\(tab)", SplitSettings(product: product, preferences: preferences, components: licenses), width: 580, height: 520)
        }
        UserDefaults.standard.removeObject(forKey: "splitSettingsTab")
        items.status = .requiresApproval; product.login.refresh()
        try await draw("11-settings-login-denied", SplitSettings(product: product, preferences: preferences, components: licenses), width: 580, height: 520)
        items.status = .enabled; product.login.refresh()
        try await draw("11-settings-login-on", SplitSettings(product: product, preferences: preferences, components: licenses), width: 580, height: 520)
        try await draw("12-help", SplitHelp(product: product), width: 500, height: 470)
        try await draw("13-scope", SplitScope(mode: product.mode), width: 450)
        product.press()
        for _ in 0..<400 where port.deliveries == 0 { try await Task.sleep(for: .milliseconds(5)) }
        port.answers = true; port.traffic = .init(sent: 35_400_000, received: 1_234_567_890); port.become(.connected)
        for _ in 0..<400 where !tunnel.answered { try await Task.sleep(for: .milliseconds(5)) }
        try await home("14-connected")
        product.press(); port.become(.idle)
        for _ in 0..<400 where product.active { try await Task.sleep(for: .milliseconds(5)) }
        port.reason = .credentials; product.press()
        for _ in 0..<400 where port.deliveries < 2 { try await Task.sleep(for: .milliseconds(5)) }
        port.become(.idle)
        for _ in 0..<400 where product.notice == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(product.notice?.action, .account)
        try await home("15-password")

        // Websites in a list of the connection, in every state that a row can have.
        connections.choose(.wireGuard); try await idle()
        try await home("16-sites-empty")
        try product.editor.add("intranet.example.com\nwiki.example.com\ntypo.example.com\nnew.example.com\n10.20.0.0/16"); try await idle()
        try await home("17-sites-list")
        port.reason = nil; product.press()
        for _ in 0..<400 where port.deliveries < 3 { try await Task.sleep(for: .milliseconds(5)) }
        port.sites = [.used(2), .unusable, .unanswered, .looking]; port.become(.connected)
        for _ in 0..<400 where tunnel.sites.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await home("18-sites-connected")
        try await draw("19-sites-help", SplitHelp(product: product), width: 500, height: 560)
        try await draw("20-sites-scope", SplitScope(mode: .wireGuard), width: 450)
        try await draw("21-bypass-scope", SplitScope(mode: .wireGuardBypass), width: 450)
        // One question about a website, with answers that need no network.
        func question(_ name: String, _ text: String, _ addresses: [UInt32], _ way: ExternalIPv4PathProbe.Way) async throws {
            let query = SiteQuery(resolve: { _ in addresses.map(IPv4Address.init(rawValue:)) }, ways: { $0.map { _ in way } }, systemProxy: { false })
            try await draw(name, SiteQuerySheet(product: product, text: text, query: query), width: 480, height: 470)
        }
        try await question("24-query-list", "intranet.example.com", [0x5DB8_D822], .tunnel("utun4"))
        try await question("25-query-differs", "https://wiki.example.com/start", [0x5DB8_D823, 0x5DB8_D824], .direct("en0"))
        try await question("26-query-problem", "typo", [], .none)
        product.press(); port.become(.idle)
        for _ in 0..<400 where product.active { try await Task.sleep(for: .milliseconds(5)) }
        try await question("27-query-off", "www.example.net", [0xCB00_7201], .direct("en0"))
        // The uninstall, on parts that do nothing.
        try await draw("28-remove", SplitRemovalSheet(removal: SplitRemoval { _ in false }, offersConnections: true), width: 480)
        let half = SplitRemoval { step in
            if step == .configurations { throw SplitRemoval.Failure.data }
            return step == .networkExtension
        }
        half.start(erasing: true)
        for _ in 0..<400 where half.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
        try await draw("29-remove-half", SplitRemovalSheet(removal: half, offersConnections: true), width: 480)
        let whole = SplitRemoval { $0 == .networkExtension }
        whole.start(erasing: false)
        for _ in 0..<400 where whole.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
        try await draw("30-remove-done", SplitRemovalSheet(removal: whole, offersConnections: true), width: 480)
    }
}
#endif
