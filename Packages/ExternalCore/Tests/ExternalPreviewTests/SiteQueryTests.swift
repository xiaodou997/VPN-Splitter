// SPDX-License-Identifier: MIT
#if os(macOS)
import XCTest
import AppCore
@testable import ExternalCore
import PolicyCore
@testable import ExternalPreview
@testable import ProviderConfiguration

final class SiteAnswerTests: XCTestCase {
    private typealias Way = ExternalIPv4PathProbe.Way
    private let vpn = Way.tunnel("utun4"), wifi = Way.direct("en0")
    private func site(_ name: String, _ on: Bool = true) -> ExternalSavedRule { .init(kind: .domain, target: name, enabled: on) }
    private func net(_ text: String, _ on: Bool = true) -> ExternalSavedRule { .init(kind: .ipCIDR, target: text, enabled: on) }
    private func answer(_ target: String, _ ways: [(String, Way)], _ mode: SplitRuleMode, _ rules: [ExternalSavedRule], on: Bool = true,
                        routes: [String] = [], editable: Bool = true, proxy: Bool = false) throws -> SiteAnswer {
        try SiteAnswer(SiteAnswer.target(target), ways.map { (address: try IPv4Address($0.0), way: $0.1) }, .init(mode: mode, rules: rules, on: on,
            routes: routes.map { try IPv4CIDR($0) }, editable: editable, systemProxy: proxy))
    }

    func testWhatCanBeAsked() throws {
        for text in ["example.com", " Example.com. ", "https://example.com/a?b=c#d", "http://user@example.com:8080", "example.com/path", "example.com:443"] {
            let target = try SiteAnswer.target(text)
            XCTAssertEqual(target.kind, .domain, text); XCTAssertEqual(target.target, "example.com", text)
        }
        XCTAssertEqual(try SiteAnswer.target("https://例子.中国/").target, "xn--fsqu00a.xn--fiqs8s")
        XCTAssertEqual(try SiteAnswer.target("http://192.0.2.10:80/x").target, "192.0.2.10/32")
        func refuses(_ text: String, _ expected: String) {
            XCTAssertThrowsError(try SiteAnswer.target(text), text) { XCTAssertEqual(($0 as? SiteAnswer.Problem)?.message, expected, text) }
        }
        for text in ["", "hello", "two words.com", "1.2.3", "file:///etc/hosts", "999.1.1.1"] { refuses(text, SiteAnswer.Problem.invalid.message) }
        refuses("192.0.2.0/24", SiteAnswer.Problem.network.message)
        for text in ["2001:db8::1", "https://[2001:db8::1]/"] { refuses(text, SiteAnswer.Problem.ipv6.message) }
    }

    /// The title is always what the system does. A list that is not followed is said so.
    func testAListNextToAnExistingVPN() throws {
        let rules = [site("example.com"), site("off.example.org", false), net("8.8.4.0/24")]
        let good = try answer("example.com", [("93.184.216.34", wifi)], .external, rules, routes: ["93.184.216.34/32"])
        XCTAssertEqual(good.path, .direct); XCTAssertEqual(good.title, "直接连接"); XCTAssertFalse(good.differs || good.addable)
        XCTAssertEqual(good.reason, "它在清单里，已经生效。"); XCTAssertNil(good.later); XCTAssertEqual(good.list, "在清单里，要求直接连接")
        XCTAssertEqual(good.rows, [.init(address: "93.184.216.34", way: "直接连接（en0）")]); XCTAssertTrue(good.notes.isEmpty)

        let ignored = try answer("example.com", [("93.184.216.34", vpn)], .external, rules)
        XCTAssertEqual(ignored.title, "走原来的 VPN"); XCTAssertTrue(ignored.differs); XCTAssertTrue(ignored.reason.contains("没有生效"))
        let virtual = try answer("example.com", [("198.18.0.7", vpn)], .external, rules)
        XCTAssertTrue(virtual.differs); XCTAssertTrue(virtual.reason.contains("fake-ip"))

        let other = try answer("example.net", [("203.0.114.1", vpn)], .external, rules)
        XCTAssertFalse(other.differs); XCTAssertTrue(other.addable); XCTAssertTrue(other.reason.hasPrefix("它不在清单里，跟随原来的 VPN。"))
        let disabled = try answer("off.example.org", [("203.0.114.1", vpn)], .external, rules)
        XCTAssertFalse(disabled.addable); XCTAssertTrue(disabled.reason.hasPrefix("它在清单里，但开关关着"))
        let www = try answer("www.example.com", [("203.0.114.1", vpn)], .external, rules)
        XCTAssertEqual(www.notes, ["清单里有「example.com」，但每个域名要单独添加。"]); XCTAssertTrue(www.addable)
        XCTAssertFalse(try answer("example.com.evil.net", [("203.0.114.1", vpn)], .external, rules).notes.contains { $0.contains("清单里有") })

        // Direct without being in the list, for three different reasons.
        XCTAssertTrue(try answer("shared.example.net", [("93.184.216.34", wifi)], .external, rules, routes: ["93.184.216.34/32"]).reason.contains("同一个 IP"))
        XCTAssertTrue(try answer("dns.example.net", [("8.8.4.4", wifi)], .external, rules).reason.contains("8.8.4.0/24"))
        XCTAssertTrue(try answer("nas.example.net", [("192.168.1.9", wifi)], .external, rules).reason.contains("本地网络"))
        XCTAssertTrue(try answer("bank.example.net", [("203.0.114.1", wifi)], .external, rules).reason.contains("没有接管"))
        XCTAssertEqual(try answer("8.8.4.4", [("8.8.4.4", wifi)], .external, rules).reason, "它在清单里，已经生效。")
    }

    func testBeforeTheSwitchIsOnItSaysWhatWillChange() throws {
        let rules = [site("example.com"), site("off.example.org", false)]
        func later(_ target: String, _ way: Way, _ mode: SplitRuleMode) throws -> String? { try answer(target, [("93.184.216.34", way)], mode, rules, on: false).later }
        XCTAssertEqual(try later("example.com", vpn, .external), "开启后，它会直接连接。")
        XCTAssertEqual(try later("example.net", vpn, .external), "开启后不变，它不在清单里。")
        XCTAssertEqual(try later("off.example.org", vpn, .external), "它在清单里，但开关关着。开启后不变。")
        XCTAssertEqual(try later("example.com", wifi, .wireGuard), "连接后，它会走 VPN。")
        XCTAssertEqual(try later("example.net", wifi, .wireGuard), "连接后不变，它不在清单里。")
        XCTAssertEqual(try later("example.com", wifi, .wireGuardBypass), "连接后不变。")
        XCTAssertEqual(try later("example.net", wifi, .wireGuardBypass), "连接后，它会走 VPN。")
        let now = try answer("example.com", [("93.184.216.34", wifi)], .wireGuard, rules, on: false)
        XCTAssertEqual(now.title, "直接连接"); XCTAssertEqual(now.reason, "VPN 还没有连接。"); XCTAssertFalse(now.differs)
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", vpn)], .wireGuard, rules, on: false).reason.contains("其他 VPN"))
    }

    func testAListOfAConnection() throws {
        let rules = [site("example.com"), net("10.20.0.0/16")]
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", vpn)], .wireGuard, rules).reason, "它在清单里，已经生效。")
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", vpn)], .wireGuard, rules).title, "走 VPN")
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", wifi)], .wireGuard, rules).differs)
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", wifi)], .wireGuard, rules).reason, "它不在清单里，所以直接连接。")
        let shared = try answer("example.net", [("203.0.114.1", vpn)], .wireGuard, rules)
        XCTAssertFalse(shared.differs); XCTAssertTrue(shared.reason.contains("可能和清单里的某个网站用着同一个 IP"))
        XCTAssertTrue(try answer("wiki.example.net", [("10.20.1.1", vpn)], .wireGuard, rules).reason.contains("10.20.0.0/16"))
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", vpn)], .wireGuardBypass, rules).reason, "它不在清单里，所以走 VPN。")
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", vpn)], .wireGuardBypass, rules).differs)
        XCTAssertTrue(try answer("printer.example.net", [("192.168.1.9", wifi)], .wireGuardBypass, rules).reason.contains("本地网络"))
    }

    func testNoAnswerIsNotTurnedIntoOne() throws {
        let rules = [site("example.com")]
        let mixed = try answer("example.com", [("93.184.216.34", wifi), ("93.184.216.35", vpn)], .external, rules)
        XCTAssertEqual(mixed.path, .unclear); XCTAssertEqual(mixed.title, "不确定"); XCTAssertTrue(mixed.differs); XCTAssertEqual(mixed.rows.count, 2)
        XCTAssertFalse(try answer("example.net", [("93.184.216.34", wifi), ("93.184.216.35", vpn)], .external, rules).differs)
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", .unknown)], .external, rules).title, "不确定")
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", .none)], .external, rules).title, "现在连不上")
    }

    func testApplicationsDecideOrAreMentioned() throws {
        let app = ExternalSavedRule(kind: .application, target: "Mail", applicationIdentifier: "org.example.Mail")
        let on = try answer("example.com", [("93.184.216.34", wifi)], .wireGuardApplications, [app])
        XCTAssertEqual(on.title, "看由哪个应用打开"); XCTAssertEqual(on.path, .unclear); XCTAssertFalse(on.addable || on.differs)
        let off = try answer("example.com", [("93.184.216.34", wifi)], .wireGuardApplications, [app], on: false)
        XCTAssertEqual(off.title, "直接连接"); XCTAssertEqual(off.later, "连接后，选中的应用打开它时走 VPN，其他应用直接连接。")
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", vpn)], .external, [app]).notes, ["清单里的应用打开它时直接连接，和这里的结果无关。"])
        XCTAssertTrue(try answer("example.net", [("203.0.114.1", vpn)], .external, [], proxy: true).notes[0].contains("系统代理"))
        XCTAssertFalse(try answer("example.net", [("203.0.114.1", vpn)], .external, [], editable: false).addable)
    }
}

@MainActor
final class SiteQueryTests: XCTestCase {
    private func until(_ query: SiteQuery, _ line: UInt = #line, _ done: (SiteQuery.State) -> Bool) async throws {
        for _ in 0..<800 where !done(query.state) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(query.state), "\(query.state)", line: line)
    }
    private func house() async throws -> (SplitProduct, () -> Void) {
        let base = ApplicationFixture(), root = FileManager.default.temporaryDirectory.appendingPathComponent("split-query-" + UUID().uuidString)
        let lists = ExternalProfilesModel(store: ExternalProfileStore(directory: root)), split = base.make()
        let sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let power = SplitSwitch(split: split, sites: sites, workspace: { try await lists.confirmedWorkspace() }, watch: { _ in })
        let tunnel = ManagedConnection(enabled: false, files: nil, openPort: { throw ManagedTransferError.unavailable }, otherVPN: { false },
                                       allowExtension: { _ in }, defaults: base.defaults)
        let product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel,
            connections: ConnectionSelection(drafts: ConnectionDrafts(directory: root.appendingPathComponent("drafts")), defaults: base.defaults), external: lists)
        for _ in 0..<400 where lists.busy || !lists.editor.loaded { try await Task.sleep(for: .milliseconds(5)) }
        return (product, { base.cleanup(); try? FileManager.default.removeItem(at: root) })
    }

    func testANameIsLookedUpOnceAndAnAddressNotAtAll() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let asked = Asked()
        let query = SiteQuery(resolve: { asked.note($0); return [IPv4Address(rawValue: 0x5DB8_D822), IPv4Address(rawValue: 0x5DB8_D822)] },
                              ways: { $0.map { _ in .tunnel("utun4") } }, systemProxy: { false })
        query.ask("https://example.com/private?secret", product); XCTAssertEqual(query.state, .looking)
        try await until(query) { if case .answered = $0 { true } else { false } }
        guard case .answered(let target, let answer) = query.state else { return XCTFail() }
        XCTAssertEqual(target.target, "example.com"); XCTAssertEqual(asked.names, ["example.com"]); XCTAssertEqual(answer.rows.count, 1)
        XCTAssertEqual(answer.title, "走原来的 VPN"); XCTAssertTrue(answer.addable)
        query.ask("192.0.2.10", product)
        try await until(query) { if case .answered(let target, _) = $0 { target.kind == .ipCIDR } else { false } }
        XCTAssertEqual(asked.names, ["example.com"])
        query.ask("nonsense", product); XCTAssertEqual(query.state, .failed(SiteAnswer.Problem.invalid.message))
        query.forget(); XCTAssertEqual(query.state, .idle)
        // A question changes nothing that is saved.
        XCTAssertTrue(product.rules.isEmpty); XCTAssertFalse(product.active)
    }

    func testAMissingOrSlowAnswerAndAClosedWindow() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let none = SiteQuery(resolve: { _ in throw ExternalError.domainResolutionFailed }, ways: { _ in XCTFail(); return [] }, systemProxy: { false })
        none.ask("typo.example.com", product)
        try await until(none) { $0 == .failed(SiteAnswer.Problem.unanswered("typo.example.com").message) }
        let slow = SiteQuery(resolve: { _ in Thread.sleep(forTimeInterval: 0.6); return [] }, ways: { _ in [] }, systemProxy: { false }, patience: 2)
        slow.ask("slow.example.com", product)
        try await until(slow) { $0 == .failed(SiteAnswer.Problem.slow.message) }
        slow.ask("slow.example.com", product); slow.forget()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(slow.state, .idle)
    }

    /// The real question to this Mac, about addresses that need no network and send nothing.
    func testTheSystemIsAskedWithoutSending() throws {
        let local = ExternalIPv4PathProbe.ways([try IPv4Address("127.0.0.1")])
        XCTAssertEqual(local, [.direct("lo0")])
        XCTAssertEqual(ExternalIPv4PathProbe.ways([]), [])
        XCTAssertEqual(ExternalIPv4PathProbe.way([.tunnel("utun4")]), .tunnel("utun4"))
        // Two interfaces with the same address, or one that is gone already.
        XCTAssertEqual(ExternalIPv4PathProbe.way([.tunnel("utun4"), .direct("en0")]), .unknown)
        XCTAssertEqual(ExternalIPv4PathProbe.way([]), .unknown)
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var names: [String] { lock.withLock { list } }
    func note(_ name: String) { lock.withLock { list.append(name) } }
}
#endif
