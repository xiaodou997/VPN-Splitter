// SPDX-License-Identifier: MIT
#if os(macOS)
import CFNetwork
import ExternalCore
import Foundation
import PolicyCore
import SwiftUI

/// Which way one website or address goes (ADR-DIAG-SITE-01). What the list asks for, the
/// addresses of this moment and what the system does with them are kept apart: none of
/// them stands in for another. The website itself is never contacted.
struct SiteAnswer: Equatable {
    typealias Way = ExternalIPv4PathProbe.Way
    enum Path: Equatable { case vpn, direct, unclear }
    enum Problem: Error {
        case invalid, network, ipv6, slow, unanswered(String)
        var message: String {
            switch self {
            case .invalid: "没有看懂这个网址。请填一个网站或 IPv4 地址，例如 example.com。"
            case .network: "这里一次只能查一个地址，不能查网段。"
            case .ipv6: "这里只能查 IPv4 地址。可以改填网站的域名。"
            case .slow: "查地址用了太久，请检查网络后再试。"
            case .unanswered(let name): "这台 Mac 的 DNS 没有给出「\(name)」的 IPv4 地址。请检查网址和网络。"
            }
        }
    }
    struct Row: Equatable { let address: String; var way: String }

    /// What the system does now, whatever the list says.
    var path: Path
    var title: String
    var reason: String
    /// The list asks for something else than what happens.
    var differs = false
    /// What the switch would change. Nil while it is on.
    var later: String?
    var list: String
    var rows: [Row]
    /// Where the addresses are, whatever the list says.
    var places = ""
    var notes: [String] = []
    /// It can be added to the list with one press.
    var addable = false

    /// A name or one address, also out of a whole web address.
    static func target(_ text: String) throws -> ExternalSavedRule {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let block = try? IPv4CIDR(text), block.prefixLength < 32 { throw Problem.network }
        guard (try? PolicyCore.IPv6Address(text)) == nil else { throw Problem.ipv6 }
        guard let host = URLComponents(string: text.contains("://") ? text : "https://" + text)?.encodedHost else { throw Problem.invalid }
        guard !host.contains(":") else { throw Problem.ipv6 }
        guard let rule = try? ExternalRuleTransfer.target(host), rule.kind != .domainSuffix else { throw Problem.invalid }
        return rule
    }

    /// The state of the product that decides about one question.
    struct Situation {
        var source: SplitSource
        var way: SplitWay
        var rules: [ExternalSavedRule]
        /// The switch is on and works.
        var on: Bool
        /// The routes that the split holds next to an existing VPN.
        var routes: [IPv4CIDR] = []
        var editable = false
        var systemProxy = false
        /// The part that carries out applications and regions is in effect.
        var relays = false
        /// The country or region of an address. Nil when it has none, or this build no data.
        var region: @Sendable (IPv4Address) -> String? = { _ in nil }
    }
    private enum Listed { case yes, off, related(String), no }

    init(_ target: ExternalSavedRule, _ ways: [(address: IPv4Address, way: Way)], _ now: Situation) {
        let external = now.source == .app
        let listed = Self.listed(target, now.rules)
        // The two effects of a list: on its entries, and on everything else.
        let entry: Path = now.way == .only ? .vpn : .direct, other: Path = now.way == .only ? .direct : .vpn
        var isListed = false
        if case .yes = listed { isListed = true }
        rows = ways.map { .init(address: $0.address.description, way: Self.words($0.way)) }
        path = Self.path(ways.map(\.way))
        // The proxy decides about regions after the system has chosen a way, so the system knows nothing of it.
        let codes = ways.map { now.region($0.address) }, wanted = Set(now.rules.filter { $0.enabled && $0.kind == .region }.map(\.target))
        var seen: [String] = []
        for code in codes.compactMap({ $0 }) where !seen.contains(code) { seen.append(code) }
        places = seen.map(RegionName.of).joined(separator: "、")
        let chosen = codes.map { $0.map(wanted.contains) == true }
        // A name in the list has its own routes. The rest of the answer is about them.
        let byRegion = !isListed && chosen.contains(true)
        if byRegion { for i in rows.indices where chosen[i] && now.on && now.relays { rows[i].way = Self.words(entry) } }

        let (asks, does) = (Self.words(entry), Self.words(path))
        switch listed {
        case .yes: list = "在清单里，要求\(asks)"
        case .off: list = "在清单里，但开关关着"
        case .related, .no: list = "不在清单里"
        }
        title = path == .vpn && external ? "走原来的 VPN" : does
        reason = ""
        if case .related(let name) = listed {
            notes.append("清单里有「\(name)」，" + (Wildcard.covers(name, target.target) ? "它只代表自己。要包括子域名，请填 *.\(name)。" : "但它不包括「\(target.target)」。"))
        }
        if now.systemProxy { notes.append("这台 Mac 设置了系统代理。浏览器等应用会先连到代理，之后走哪条路由代理决定。") }

        if byRegion {
            let whole = !chosen.contains(false), name = whole ? places : "选中的地区"
            list = "地区「\(seen.filter(wanted.contains).map(RegionName.of).joined(separator: "、"))」在清单里"
            notes.removeAll { $0.hasPrefix("清单里有") }
            if !now.on {
                reason = Self.off(path, external)
                later = "切换到「\(now.way.name)」后，" + (whole ? "它会\(asks)，因为它的地址在\(name)。" : "它的几个地址只有一部分在\(name)，走哪条路要看连到哪一个。")
            } else if !now.relays {
                differs = true
                reason = "它的地址在\(name)，清单要求\(asks)，但地区现在没有生效。"
            } else if whole {
                path = entry; title = entry == .vpn && external ? "走原来的 VPN" : asks
                reason = "它的地址在\(name)，清单选中了这个地区，所以\(asks)。"
            } else {
                path = .unclear; title = "看连到哪个地址"
                reason = "它有几个地址，只有一部分在清单选中的地区。打开它时连到哪一个，由应用决定。"
            }
            return
        }

        switch listed { case .related, .no: addable = now.editable; default: break }
        let applications = now.rules.contains { $0.enabled && $0.kind == .application }
        // What the list names, and an address that the VPN takes anyway, goes there for every application.
        if now.way == .only, applications, !isListed, !now.on || path == .direct {
            if now.on {
                path = .unclear; title = "看由哪个应用打开"
                reason = "选中的应用打开它时走 VPN，其他应用按下面的方式连接。"
            } else {
                reason = Self.off(path, external)
                later = "打开后，选中的应用打开它时走 VPN，其他应用直接连接。"
            }
            return
        }
        if now.way == .except, now.on, applications {
            notes.append("清单里的应用打开它时直接连接，和这里的结果无关。")
        }
        guard path != .unclear else {
            if ways.allSatisfy({ $0.way == .none }) {
                title = "现在连不上"; reason = "这台 Mac 现在没有通往它的网络，请检查网络。"
            } else if ways.contains(where: { $0.way == .unknown }) {
                reason = "系统没有说明会怎样连接它。请过一会儿再查。"
            } else {
                reason = "它有几个地址，现在走的路不一样。打开它时连到哪一个，由应用决定。"
                differs = isListed && now.on
            }
            return
        }
        guard now.on else {
            reason = Self.off(path, external)
            let start = "切换到「\(now.way.name)」后", after = isListed ? entry : other
            var disabled = false
            if case .off = listed { disabled = true }
            later = (disabled ? "它在清单里，但开关关着。" : "") + (after != path ? "\(start)，它会\(Self.words(after))。"
                : isListed || disabled ? "\(start)不变。" : "\(start)不变，它不在清单里。")
            return
        }

        let blocks = now.rules.filter(\.enabled).compactMap(ExternalSites.block)
        func covered(_ blocks: [IPv4CIDR]) -> IPv4CIDR? {
            blocks.first { block in ways.allSatisfy { block.contains($0.address) } }
        }
        let local = ways.allSatisfy { !ExternalPlanner.publicApplicationHost($0.address) }
        let absent = if case .off = listed { "它在清单里，但开关关着" } else { "它不在清单里" }
        switch (isListed, path == (isListed ? entry : other)) {
        case (true, true): reason = "它在清单里，已经生效。"
        case (true, false):
            differs = true
            reason = "清单要求它\(asks)，但现在没有生效。"
            if external, ways.contains(where: { ExternalPlanner.isUnroutableForDirect($0.address) }) {
                reason += "原来的 VPN 给它的是虚拟地址，不能按网站直接连接。请改填 IP，或在原来的 VPN 里关闭虚拟 DNS（fake-ip）。"
            } else if target.kind == .domain {
                reason += "它的地址可能刚换过，请过一分钟再查。仍然这样时，关闭后再打开。"
            } else { reason += "请关闭后再打开。" }
        case (false, true): reason = external ? "\(absent)，跟随原来的 VPN。之后怎样转发由那个应用决定。" : "\(absent)，所以\(does)。"
        case (false, false):
            if let block = covered(blocks) { reason = "它的地址在清单的 \(block.shortText) 里，所以也\(does)。" }
            else if covered(now.routes) != nil || ways.allSatisfy({ way in now.routes.contains { $0.contains(way.address) } }) {
                reason = "它和清单里的网站用着同一个 IP，所以也\(does)。"
            } else if local, path == .direct { reason = "它是本地网络里的地址，不经过 VPN。" }
            else if external { reason = "\(absent)，但原来的 VPN 没有接管这个地址。" }
            else { reason = "\(absent)，但它的地址现在\(does)，可能和清单里的某个网站用着同一个 IP。" }
        }
    }

    private static func listed(_ target: ExternalSavedRule, _ rules: [ExternalSavedRule]) -> Listed {
        if let block = ExternalSites.block(target) {
            let hits = rules.filter { ExternalSites.block($0)?.contains(block.networkAddress) == true }
            return hits.contains(where: \.enabled) ? .yes : hits.isEmpty ? .no : .off
        }
        let hits = rules.filter { ExternalSites.name($0) == target.target || $0.kind == .domainSuffix && Wildcard.covers($0.target, target.target) }
        guard hits.isEmpty else { return hits.contains(where: \.enabled) ? .yes : .off }
        let near = rules.compactMap(ExternalSites.name).first { $0.hasSuffix("." + target.target) || target.target.hasSuffix("." + $0) }
        return near.map(Listed.related) ?? .no
    }
    private static func path(_ ways: [Way]) -> Path {
        if !ways.isEmpty, ways.allSatisfy({ if case .tunnel = $0 { true } else { false } }) { return .vpn }
        if !ways.isEmpty, ways.allSatisfy({ if case .direct = $0 { true } else { false } }) { return .direct }
        return .unclear
    }
    private static func off(_ path: Path, _ external: Bool) -> String {
        switch (path, external) {
        case (.vpn, true): "现在没有分流，原来的 VPN 接管了它。"
        case (.direct, true): "现在没有分流。原来的 VPN 没有连接，或没有接管它。"
        case (.vpn, false): "这个连接没有打开，是这台 Mac 上的其他 VPN 接管了它。"
        case (.direct, false): "VPN 还没有连接。"
        case (.unclear, _): "没有开启。"
        }
    }
    private static func words(_ path: Path) -> String {
        switch path { case .vpn: "走 VPN"; case .direct: "直接连接"; case .unclear: "不确定" }
    }
    private static func words(_ way: Way) -> String {
        switch way {
        case .tunnel(let name): "VPN（\(name)）"
        case .direct(let name): "直接连接（\(name)）"
        case .none: "没有可用的网络"
        case .unknown: "系统没有说明"
        }
    }
}

/// Asks once per press. Neither the question nor the answer is saved or logged.
@MainActor
final class SiteQuery: ObservableObject {
    enum State: Equatable { case idle, looking, answered(ExternalSavedRule, SiteAnswer), failed(String) }
    typealias Ways = @Sendable ([IPv4Address]) -> [ExternalIPv4PathProbe.Way]

    @Published private(set) var state = State.idle
    private let resolve: SiteLookup.Resolve
    private let ways: Ways
    private let systemProxy: @MainActor () -> Bool
    private let patience: Int
    private var job: Task<Void, Never>?

    /// `patience` is counted in twentieths of a second.
    init(resolve: @escaping SiteLookup.Resolve = ExternalSystemResolver.resolveIPv4, ways: @escaping Ways = { ExternalIPv4PathProbe.ways($0) },
         systemProxy: @escaping @MainActor () -> Bool = SiteQuery.usesSystemProxy, patience: Int = 200) {
        self.resolve = resolve; self.ways = ways; self.systemProxy = systemProxy; self.patience = patience
    }

    func ask(_ text: String, _ product: SplitProduct) {
        job?.cancel()
        let target: ExternalSavedRule
        do { target = try SiteAnswer.target(text) } catch { return fail(error) }
        state = .looking
        job = Task {
            do {
                var addresses: [IPv4Address] = []
                if let block = ExternalSites.block(target) { addresses = [block.networkAddress] } else {
                    let lookup = SiteLookup([target.target], resolve)
                    for _ in 0..<patience where lookup.answers == nil { try await Task.sleep(for: .milliseconds(50)) }
                    guard let answers = lookup.answers else { throw SiteAnswer.Problem.slow }
                    for address in answers[target.target] ?? [] where !addresses.contains(address) { addresses.append(address) }
                }
                guard !addresses.isEmpty else { throw SiteAnswer.Problem.unanswered(target.target) }
                let asked = addresses, ways = ways
                let found = await Task.detached { ways(asked) }.value
                try Task.checkCancellation()
                state = .answered(target, SiteAnswer(target, Array(zip(addresses, found)).map { (address: $0, way: $1) }, .init(
                    source: product.source, way: product.shownWay, rules: product.lists.rules(product.shownWay), on: product.runs,
                    routes: product.source == .app ? product.sites.choice.routes : [], editable: product.editable, systemProxy: systemProxy(),
                    relays: product.source == .app ? product.split.phase == .running : product.tunnel.programs.phase == .on,
                    region: { [regions = product.regions] in regions?.code($0) })))
            } catch is CancellationError {} catch { fail(error) }
        }
    }
    func forget() { job?.cancel(); state = .idle }
    private func fail(_ error: any Error) { state = .failed((error as? SiteAnswer.Problem ?? .invalid).message) }

    /// Programs that follow it do not connect to the website themselves.
    static func usesSystemProxy() -> Bool {
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
        return [kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesSOCKSEnable, kCFNetworkProxiesProxyAutoConfigEnable]
            .contains { (settings[$0 as String] as? NSNumber)?.boolValue == true }
    }
}

struct SiteQuerySheet: View {
    @ObservedObject var product: SplitProduct
    @StateObject private var query: SiteQuery
    @State private var text: String
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(product: SplitProduct, text: String = "", query: @autoclosure @escaping () -> SiteQuery = SiteQuery()) {
        self.product = product
        _text = State(initialValue: text)
        _query = StateObject(wrappedValue: query())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "arrow.triangle.branch", title: "查网站走哪条路")
            HStack(spacing: 10) {
                TextField("网址或 IPv4 地址，例如 example.com", text: $text).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
                    .onSubmit(ask)
                Button("查询", action: ask).buttonStyle(SplitPrimaryStyle())
                    .disabled(query.state == .looking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            switch query.state {
            case .idle: EmptyView()
            case .looking: HStack { ProgressView().controlSize(.small); Text("正在查地址…").foregroundStyle(SplitStyle.muted) }
            case .failed(let reason): SplitNotice(text: reason, warning: true)
            case .answered(let target, let answer): result(target, answer)
            }
            if let error { SplitNotice(text: error, warning: true) }
            Text("会用这台 Mac 的 DNS 查一次地址，不会打开网站，所以不表示网站本身能用。查过的内容不保存。")
                .font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 480)
            .onAppear { focused = true; if !text.isEmpty { ask() } }
            .onDisappear { query.forget() }
    }
    private func ask() {
        error = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        query.ask(text, product)
    }

    @ViewBuilder private func result(_ target: ExternalSavedRule, _ answer: SiteAnswer) -> some View {
        let name = ExternalSites.block(target)?.shortText ?? target.target
        VStack(alignment: .leading, spacing: 6) {
            Text(name).foregroundStyle(SplitStyle.muted).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) {
                Circle().fill(answer.differs ? SplitStyle.amber : answer.path == .unclear || answer.later != nil ? SplitStyle.muted : SplitStyle.mint)
                    .frame(width: 9, height: 9).accessibilityHidden(true)
                Text(answer.title).font(.system(size: 20, weight: .bold))
            }
            Text(answer.reason).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if let later = answer.later { Text(later).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
        }.accessibilityElement(children: .combine)
        SplitPanel {
            SplitFact(title: "清单", value: answer.list)
            if !answer.places.isEmpty {
                Divider()
                SplitFact(title: "地址所在的地区", value: answer.places)
            }
            ForEach(answer.rows.prefix(5), id: \.address) { row in
                Divider()
                SplitFact(title: row.address, value: row.way)
            }
            if answer.rows.count > 5 {
                Divider()
                SplitFact(title: "其他地址", value: "还有 \(answer.rows.count - 5) 个")
            }
        }
        ForEach(answer.notes, id: \.self) { SplitNotice(text: $0) }
        if answer.addable, product.editable {
            Button("加到清单") {
                do { try product.editor.add(name); dismiss() } catch { self.error = RuleListEditor.message(error) }
            }
        }
    }
}
#endif
