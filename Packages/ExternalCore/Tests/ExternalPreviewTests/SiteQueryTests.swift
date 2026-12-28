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
    private enum Mode { case app, only, except }
    private func answer(_ target: String, _ ways: [(String, Way)], _ mode: Mode, _ rules: [ExternalSavedRule], on: Bool = true,
                        routes: [String] = [], editable: Bool = true, proxy: Bool = false, relays: Bool = true) throws -> SiteAnswer {
        try SiteAnswer(XCTUnwrap(SiteTarget(target).rule), ways.map { (address: try IPv4Address($0.0), way: $0.1) }, .init(source: mode == .app ? .app : .openVPN, way: mode == .only ? .only : .except, rules: rules, on: on,
            routes: routes.map { try IPv4CIDR($0) }, editable: editable, systemProxy: proxy,
            relays: relays, region: { $0.rawValue >> 24 == 1 ? "CN" : $0.rawValue >> 24 == 2 ? "JP" : nil }))
    }

    func testWhatCanBeAsked() throws {
        for text in ["example.com", " Example.com. ", "https://example.com/a?b=c#d", "http://user@example.com:8080", "example.com/path", "example.com:443"] {
            let target = try XCTUnwrap(SiteTarget(text).rule)
            XCTAssertEqual(target.kind, .domain, text); XCTAssertEqual(target.target, "example.com", text)
        }
        XCTAssertEqual(try SiteTarget("https://例子.中国/").rule?.target, "xn--fsqu00a.xn--fiqs8s")
        XCTAssertEqual(try SiteTarget("http://192.0.2.10:80/x").rule?.target, "192.0.2.10/32")
        func refuses(_ text: String, _ expected: String) {
            XCTAssertThrowsError(try SiteTarget(text), text) { XCTAssertEqual(($0 as? SiteAnswer.Problem)?.message, expected, text) }
        }
        for text in ["", "hello", "two words.com", "1.2.3", "file:///etc/hosts", "999.1.1.1"] { refuses(text, SiteAnswer.Problem.invalid.message) }
        refuses("192.0.2.0/24", SiteAnswer.Problem.network.message)
        for text in ["2001:db8::1", "https://[2001:db8::1]/", "[2001:db8::1]:443"] {
            XCTAssertEqual(try SiteTarget(text), .v6(try IPv6Address("2001:db8::1")))
            XCTAssertNil(try SiteTarget(text).rule)
        }
        refuses("2001:db8::1/64", SiteAnswer.Problem.network.message)
        for value in ["::", "ff02::1", "fe80::1", "::ffff:192.0.2.1"] { refuses(value, SiteAnswer.Problem.unsupported.message) }
    }

    /// The title is always what the system does. A list that is not followed is said so.
    func testAListNextToAnExistingVPN() throws {
        let rules = [site("example.com"), site("off.example.org", false), net("8.8.4.0/24")]
        let good = try answer("example.com", [("93.184.216.34", wifi)], .app, rules, routes: ["93.184.216.34/32"])
        XCTAssertEqual(good.path, .direct); XCTAssertEqual(good.title, "直接连接"); XCTAssertFalse(good.differs || good.addable)
        XCTAssertEqual(good.reason, "它在清单里，已经生效。"); XCTAssertNil(good.later); XCTAssertEqual(good.list, "在清单里，要求直接连接")
        XCTAssertEqual(good.rows, [.init(address: "93.184.216.34", way: "直接连接（en0）")]); XCTAssertTrue(good.notes.isEmpty)

        let ignored = try answer("example.com", [("93.184.216.34", vpn)], .app, rules)
        XCTAssertEqual(ignored.title, "走原来的 VPN"); XCTAssertTrue(ignored.differs); XCTAssertTrue(ignored.reason.contains("没有生效"))
        let virtual = try answer("example.com", [("198.18.0.7", vpn)], .app, rules)
        XCTAssertTrue(virtual.differs); XCTAssertTrue(virtual.reason.contains("fake-ip"))

        let other = try answer("example.net", [("203.0.114.1", vpn)], .app, rules)
        XCTAssertFalse(other.differs); XCTAssertTrue(other.addable); XCTAssertTrue(other.reason.hasPrefix("它不在清单里，跟随原来的 VPN。"))
        let disabled = try answer("off.example.org", [("203.0.114.1", vpn)], .app, rules)
        XCTAssertFalse(disabled.addable); XCTAssertTrue(disabled.reason.hasPrefix("它在清单里，但开关关着"))
        let www = try answer("www.example.com", [("203.0.114.1", vpn)], .app, rules)
        XCTAssertEqual(www.notes, ["清单里有「example.com」，它只代表自己。要包括子域名，请填 *.example.com。"]); XCTAssertTrue(www.addable)
        XCTAssertEqual(try answer("example.com", [("203.0.114.1", vpn)], .app, [site("www.example.com")]).notes, ["清单里有「www.example.com」，但它不包括「example.com」。"])
        let below = try answer("www.example.com", [("93.184.216.34", wifi)], .app, [.init(kind: .domainSuffix, target: "example.com")], routes: ["93.184.216.34/32"])
        XCTAssertEqual(below.path, .direct); XCTAssertFalse(below.differs || below.addable); XCTAssertTrue(below.notes.isEmpty, "\(below.notes)")
        XCTAssertFalse(try answer("example.com.evil.net", [("203.0.114.1", vpn)], .app, rules).notes.contains { $0.contains("清单里有") })

        // Direct without being in the list, for three different reasons.
        XCTAssertTrue(try answer("shared.example.net", [("93.184.216.34", wifi)], .app, rules, routes: ["93.184.216.34/32"]).reason.contains("同一个 IP"))
        XCTAssertTrue(try answer("dns.example.net", [("8.8.4.4", wifi)], .app, rules).reason.contains("8.8.4.0/24"))
        XCTAssertTrue(try answer("nas.example.net", [("192.168.1.9", wifi)], .app, rules).reason.contains("本地网络"))
        XCTAssertTrue(try answer("bank.example.net", [("203.0.114.1", wifi)], .app, rules).reason.contains("没有接管"))
        XCTAssertEqual(try answer("8.8.4.4", [("8.8.4.4", wifi)], .app, rules).reason, "它在清单里，已经生效。")
    }

    func testBeforeTheSwitchIsOnItSaysWhatWillChange() throws {
        let rules = [site("example.com"), site("off.example.org", false)]
        func later(_ target: String, _ way: Way, _ mode: Mode) throws -> String? { try answer(target, [("93.184.216.34", way)], mode, rules, on: false).later }
        XCTAssertEqual(try later("example.com", vpn, .app), "切换到「默认 VPN」后，它会直接连接。")
        XCTAssertEqual(try later("example.net", vpn, .app), "切换到「默认 VPN」后不变，它不在清单里。")
        XCTAssertEqual(try later("off.example.org", vpn, .app), "它在清单里，但开关关着。切换到「默认 VPN」后不变。")
        XCTAssertEqual(try later("example.com", wifi, .only), "切换到「默认直连」后，它会走 VPN。")
        XCTAssertEqual(try later("example.net", wifi, .only), "切换到「默认直连」后不变，它不在清单里。")
        XCTAssertEqual(try later("example.com", wifi, .except), "切换到「默认 VPN」后不变。")
        XCTAssertEqual(try later("example.net", wifi, .except), "切换到「默认 VPN」后，它会走 VPN。")
        let now = try answer("example.com", [("93.184.216.34", wifi)], .only, rules, on: false)
        XCTAssertEqual(now.title, "直接连接"); XCTAssertEqual(now.reason, "VPN 还没有连接。"); XCTAssertFalse(now.differs)
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", vpn)], .only, rules, on: false).reason.contains("其他 VPN"))
    }

    func testAListOfAConnection() throws {
        let rules = [site("example.com"), net("10.20.0.0/16")]
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", vpn)], .only, rules).reason, "它在清单里，已经生效。")
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", vpn)], .only, rules).title, "走 VPN")
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", wifi)], .only, rules).differs)
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", wifi)], .only, rules).reason, "它不在清单里，所以直接连接。")
        let shared = try answer("example.net", [("203.0.114.1", vpn)], .only, rules)
        XCTAssertFalse(shared.differs); XCTAssertTrue(shared.reason.contains("可能和清单里的某个网站用着同一个 IP"))
        XCTAssertTrue(try answer("wiki.example.net", [("10.20.1.1", vpn)], .only, rules).reason.contains("10.20.0.0/16"))
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", vpn)], .except, rules).reason, "它不在清单里，所以走 VPN。")
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", vpn)], .except, rules).differs)
        XCTAssertTrue(try answer("printer.example.net", [("192.168.1.9", wifi)], .except, rules).reason.contains("本地网络"))
    }

    /// The proxy takes these after the system chose a way, so the system alone would be wrong about them.
    func testARegionDecidesByWhereTheAddressIs() throws {
        let cn = ExternalSavedRule(kind: .region, target: "CN")
        let direct = try answer("example.cn", [("1.2.3.4", vpn)], .app, [cn])
        XCTAssertEqual(direct.path, .direct); XCTAssertEqual(direct.title, "直接连接"); XCTAssertEqual(direct.places, "中国大陆"); XCTAssertFalse(direct.differs)
        XCTAssertEqual(direct.list, "地区「中国大陆」在清单里"); XCTAssertEqual(direct.rows[0].way, "VPN（utun4）")
        XCTAssertEqual(try answer("example.cn", [("1.2.3.4", vpn)], .except, [cn]).title, "直接连接")
        XCTAssertEqual(try answer("example.cn", [("1.2.3.4", wifi)], .only, [cn]).title, "走 VPN")
        // Elsewhere, partly there, not in effect, and before it is on.
        let other = try answer("example.jp", [("2.2.3.4", vpn)], .app, [cn])
        XCTAssertEqual(other.title, "走原来的 VPN"); XCTAssertEqual(other.places, "日本"); XCTAssertEqual(other.list, "不在清单里")
        let partly = try answer("example.net", [("1.2.3.4", vpn), ("2.2.3.4", vpn)], .app, [cn])
        XCTAssertEqual(partly.path, .unclear); XCTAssertFalse(partly.differs); XCTAssertEqual(partly.places, "中国大陆、日本")
        XCTAssertEqual(partly.rows.map(\.way), ["VPN（utun4）", "VPN（utun4）"])
        XCTAssertTrue(try answer("example.cn", [("1.2.3.4", vpn)], .app, [cn], relays: false).differs)
        XCTAssertEqual(try answer("example.cn", [("1.2.3.4", vpn)], .app, [cn], on: false).later, "切换到「默认 VPN」后，它会直接连接，因为它的地址在中国大陆。")
        // Its own entry says more than the country.
        XCTAssertEqual(try answer("example.cn", [("1.2.3.4", wifi)], .app, [cn, site("example.cn")]).list, "在清单里，要求直接连接")
        XCTAssertEqual(try answer("10.0.0.9", [("10.0.0.9", wifi)], .app, [cn]).places, "")
    }

    func testNoAnswerIsNotTurnedIntoOne() throws {
        let rules = [site("example.com")]
        let mixed = try answer("example.com", [("93.184.216.34", wifi), ("93.184.216.35", vpn)], .app, rules)
        XCTAssertEqual(mixed.path, .unclear); XCTAssertEqual(mixed.title, "不确定"); XCTAssertTrue(mixed.differs); XCTAssertEqual(mixed.rows.count, 2)
        XCTAssertFalse(try answer("example.net", [("93.184.216.34", wifi), ("93.184.216.35", vpn)], .app, rules).differs)
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", .unknown)], .app, rules).title, "不确定")
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", .none)], .app, rules).title, "没有可用路径")
    }

    func testApplicationsDecideOrAreMentioned() throws {
        let app = ExternalSavedRule(kind: .application, target: "Mail", applicationIdentifier: "org.example.Mail")
        let on = try answer("example.com", [("93.184.216.34", wifi)], .only, [app])
        XCTAssertEqual(on.title, "看由哪个应用打开"); XCTAssertEqual(on.path, .unclear); XCTAssertEqual(on.list, "不在清单里"); XCTAssertTrue(on.addable); XCTAssertFalse(on.differs)
        let off = try answer("example.com", [("93.184.216.34", wifi)], .only, [app], on: false)
        XCTAssertEqual(off.title, "直接连接"); XCTAssertEqual(off.later, "打开后，选中的应用打开它时走 VPN，其他应用直接连接。")
        // Its own entry, a block and a shared address count for every application, next to the selected ones.
        let mixed = [app, site("example.com"), net("10.20.0.0/16")]
        let listed = try answer("example.com", [("93.184.216.34", vpn)], .only, mixed)
        XCTAssertEqual(listed.title, "走 VPN"); XCTAssertEqual(listed.list, "在清单里，要求走 VPN"); XCTAssertEqual(listed.reason, "它在清单里，已经生效。")
        XCTAssertTrue(try answer("example.com", [("93.184.216.34", wifi)], .only, mixed).differs)
        XCTAssertEqual(try answer("example.com", [("93.184.216.34", wifi)], .only, mixed, on: false).later, "切换到「默认直连」后，它会走 VPN。")
        XCTAssertTrue(try answer("wiki.example.net", [("10.20.1.1", vpn)], .only, mixed).reason.contains("10.20.0.0/16"))
        let below = try answer("www.example.com", [("93.184.216.34", wifi)], .only, mixed)
        XCTAssertEqual(below.title, "看由哪个应用打开"); XCTAssertTrue(below.notes[0].contains("*.example.com"))
        for mode in [Mode.app, .except] { XCTAssertEqual(try answer("example.net", [("203.0.114.1", vpn)], mode, [app]).notes.count, 1) }
        XCTAssertEqual(try answer("example.net", [("203.0.114.1", vpn)], .app, [app]).notes, ["清单里的应用打开它时直接连接，和这里的结果无关。"])
        XCTAssertTrue(try answer("example.net", [("203.0.114.1", vpn)], .app, [], proxy: true).notes[0].contains("系统代理"))
        XCTAssertFalse(try answer("example.net", [("203.0.114.1", vpn)], .app, [], editable: false).addable)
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
        let lists = SplitListModel(store: SplitListStore(directory: root)), split = base.make()
        let sites = SiteSplit(routes: base.routes, changes: nil, pace: .milliseconds(5), clock: { 0 }, resolve: { _ in [] })
        let power = SplitSwitch(split: split, sites: sites, workspace: { try await lists.confirmed(.except) }, watch: { _ in })
        let tunnel = ManagedConnection(enabled: false, files: nil, openPort: { throw ManagedTransferError.unavailable }, otherVPN: { false },
                                       allowExtension: { _ in }, defaults: base.defaults)
        let product = SplitProduct(split: split, sites: sites, power: power, tunnel: tunnel,
            connections: ConnectionLibrary(drafts: ConnectionDrafts(directory: root.appendingPathComponent("drafts")), defaults: base.defaults), lists: lists, defaults: base.defaults)
        for _ in 0..<400 where lists.busy || lists.lists == nil { try await Task.sleep(for: .milliseconds(5)) }
        return (product, { base.cleanup(); try? FileManager.default.removeItem(at: root) })
    }

    func testANameIsLookedUpOnceAndAnAddressNotAtAll() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let asked = Asked()
        let query = SiteQuery(resolve: { asked.note($0); return [IPv4Address(rawValue: 0x5DB8_D822), IPv4Address(rawValue: 0x5DB8_D822)] },
                              ways: { $0.map { _ in .tunnel("utun4") } }, systemProxy: { false })
        query.ask("https://example.com/private?secret", product); XCTAssertEqual(query.state, .looking)
        try await until(query) { if case .answered = $0 { true } else { false } }
        guard case .answered(let answer) = query.state else { return XCTFail() }
        XCTAssertEqual(answer.name, "example.com"); XCTAssertEqual(asked.names, ["example.com"]); XCTAssertEqual(answer.sections.first?.rows.count, 1)
        XCTAssertEqual(answer.sections.first?.title, "走隧道"); XCTAssertTrue(answer.addable)
        query.ask("192.0.2.10", product)
        try await until(query) { if case .answered(let answer) = $0 { answer.name == "192.0.2.10" } else { false } }
        XCTAssertEqual(asked.names, ["example.com"])
        query.ask("nonsense", product); XCTAssertEqual(query.state, .failed(SiteAnswer.Problem.invalid.message))
        query.forget(); XCTAssertEqual(query.state, .idle)
        // A question changes nothing that is saved.
        XCTAssertTrue(product.rules.isEmpty); XCTAssertNil(product.current)
    }

    func testAMissingOrSlowAnswerAndAClosedWindow() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let none = SiteQuery(resolve: { _ in throw ExternalError.domainResolutionFailed }, ways: { _ in XCTFail(); return [] }, systemProxy: { false })
        none.ask("typo.example.com", product)
        try await until(none) { $0 == .failed(SiteAnswer.Problem.failed.message) }
        let slow = SiteQuery(resolve: { _ in Thread.sleep(forTimeInterval: 0.6); return [] }, ways: { _ in [] }, systemProxy: { false }, patience: 2)
        slow.ask("slow.example.com", product)
        try await until(slow) { $0 == .failed(SiteAnswer.Problem.slow.message) }
        slow.ask("slow.example.com", product); slow.forget()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(slow.state, .idle)
    }

    func testDualStackDoesNotInferIPv6FromAWebsiteOrRegionRule() throws {
        let rule = ExternalSavedRule(kind: .domain, target: "example.com")
        let region = ExternalSavedRule(kind: .region, target: "CN")
        let context = SiteAnswer.Situation(source: .app, way: .except, rules: [rule, region], on: true,
                                           editable: true, relays: true, region6: { _ in "CN" })
        let name = try SiteTarget("example.com")
        let v4 = try IPv4Address("192.0.2.4"), v6 = try IPv6Address("2001:db8::4")
        let a = try SiteDiagnosis(name, v4: .init(addresses: [v4], ways: [.direct("en0")]),
                                   v6: .init(addresses: [v6], ways: [.tunnel("utun1")], comparison: .hasSource), now: context)
        XCTAssertEqual(a.sections.map(\.title), ["直接连接", "走隧道"])
        XCTAssertEqual(a.sections[1].places, "中国大陆")
        XCTAssertEqual(a.sections[1].rows.first?.way, "隧道（utun1）")
        XCTAssertTrue(a.sections[1].detail.contains("只分流 IPv4"))
        XCTAssertTrue(a.sections[1].detail.contains("尚未验证能否直连"))
        XCTAssertEqual(a.notice, "系统让 IPv4 直接连接，IPv6 走隧道。")
        let b = try SiteDiagnosis(name, v4: .init(addresses: [v4], ways: [.tunnel("utun1")]),
                                   v6: .init(addresses: [v6], ways: [.direct("en0")]), now: context)
        XCTAssertTrue(b.sections[0].warning)
        XCTAssertEqual(b.notice, "系统把 IPv4 交给隧道，IPv6 直接连接。")
        XCTAssertFalse(b.addable)
    }

    func testIPv6DiagnosisKnowsAnApplicationCanSelectAnUnlistedAddress() throws {
        let now = SiteAnswer.Situation(source: .app, way: .except, rules: [ApplicationFixture.rule], on: true,
                                       editable: true, relays: true, ipv6Active: true)
        let ip = try IPv6Address("2600::1")
        let result = try SiteDiagnosis(.v6(ip), v4: nil, v6: .init(addresses: [ip], ways: [.tunnel("utun1")]), now: now)
        XCTAssertEqual(result.sections.first?.title, "走隧道")
        XCTAssertTrue(result.sections.first?.list.contains("发起连接的应用") == true)
    }

    func testIPv6OnlyAndPartialResultsAreNeverAddedAsIPv4Rules() throws {
        let context = SiteAnswer.Situation(source: .app, way: .except, rules: [], on: true, editable: true)
        let name = try SiteTarget("example.com")
        let six = try IPv6Address("2001:db8::6")
        let second = try IPv6Address("2001:db8:1::6")
        let cases: [(SitePaths<IPv6Address>, String)] = [
            (.init(addresses: [six], ways: [.none]), "没有可用路径"),
            (.init(addresses: [six], ways: [.unknown]), "无法确定"),
            (.init(addresses: [six, second], ways: [.direct("en1"), .tunnel("utun2")]), "各地址走法不同")
        ]
        for (paths, title) in cases {
            let answer = try SiteDiagnosis(name, v4: .init(issue: .empty), v6: paths, now: context)
            XCTAssertEqual(answer.sections.map(\.title), ["系统未返回地址", title])
            XCTAssertNil(answer.notice)
            XCTAssertFalse(answer.addable)
        }
        let many = (1...40).map { IPv6Address(rawValue: UInt128($0)) }
        let limited = SitePaths<IPv6Address>.read({ many + many }, { _ in [] })
        XCTAssertTrue(limited.truncated)
        XCTAssertEqual(limited.ways, Array(repeating: .unknown, count: 32))
        XCTAssertEqual(limited.addresses.count, 32)
        XCTAssertThrowsError(try SiteDiagnosis(name, v4: .init(issue: .empty), v6: .init(issue: .empty), now: context)) {
            XCTAssertEqual(($0 as? SiteAnswer.Problem)?.message, SiteAnswer.Problem.unanswered("example.com").message)
        }
    }

    func testIPv6LiteralSkipsBothResolversAndNeverSavesAQuestion() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let query = SiteQuery(resolve: { _ in XCTFail(); return [] }, ways: { _ in XCTFail(); return [] },
                              resolve6: { _ in XCTFail(); return [] }, ways6: { _ in [.direct("en0")] }, systemProxy: { false })
        query.ask("https://[2001:db8::42]:443/private", product)
        try await until(query) { if case .answered = $0 { true } else { false } }
        guard case .answered(let report) = query.state else { return XCTFail() }
        XCTAssertEqual(report.name, "2001:db8::42")
        XCTAssertEqual(report.sections.map(\.family), ["IPv6"])
        XCTAssertFalse(report.addable)
        XCTAssertTrue(product.rules.isEmpty)
        query.invalidate()
        guard case .failed = query.state else { return XCTFail() }
    }

    func testPartialFailureSlowFamilyAndInvalidation() async throws {
        let (product, cleanup) = try await house(); defer { cleanup() }
        let asked = Asked()
        let query = SiteQuery(resolve: { _ in throw ExternalError.domainResolutionFailed }, ways: { _ in XCTFail(); return [] },
                              resolve6: { name in
                                  asked.note(name)
                                  let ip = try IPv6Address("2001:db8::6")
                                  return [ip, ip]
                              }, ways6: { $0.map { _ in .tunnel("utun2") } }, systemProxy: { true })
        query.ask("https://example.com/private?hidden", product)
        try await until(query) { if case .answered = $0 { true } else { false } }
        guard case .answered(let report) = query.state else { return XCTFail() }
        XCTAssertEqual(asked.names, ["example.com"])
        XCTAssertEqual(report.sections.map(\.title), ["查询失败", "走隧道"])
        XCTAssertEqual(report.sections[1].rows.count, 1)
        XCTAssertTrue(report.proxy)
        let slow = SiteQuery(resolve: { _ in [try IPv4Address("192.0.2.6")] }, ways: { _ in [.direct("en0")] },
                             resolve6: { _ in Thread.sleep(forTimeInterval: 0.65); return [] }, ways6: { _ in [] },
                             systemProxy: { false }, patience: 6)
        slow.ask("example.org", product)
        try await until(slow) { if case .answered = $0 { true } else { false } }
        guard case .answered(let partial) = slow.state else { return XCTFail() }
        XCTAssertEqual(partial.sections.map(\.title), ["直接连接", "查询超时"])
        slow.ask("example.com", product)
        try await Task.sleep(for: .milliseconds(25))
        slow.invalidate()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(slow.state, .failed("网络或分流设置已变化，请重新查询。"))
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
