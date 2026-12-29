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
        case invalid, network, unsupported, failed, slow, unanswered(String)
        var message: String {
            switch self {
            case .invalid: L("没有看懂这个网址。请填一个网站、IPv4 或 IPv6 地址，例如 example.com。")
            case .network: L("这里一次只能查一个地址，不能查网段。")
            case .unsupported: L("请填一个不带接口名称的 IPv6 单播地址。暂不支持链路本地和映射地址。")
            case .failed: L("系统未能完成地址查询，请检查网络后再试。")
            case .slow: L("查地址用了太久，请检查网络后再试。")
            case .unanswered(let name): L("这台 Mac 的 DNS 没有给出「\(name)」的 IPv4 或 IPv6 地址。请检查网址和网络。")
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
        var ipv6Active = false
        var ipv6Blocks: [IPv6CIDR] = []
        /// The country or region of an address. Nil when it has none, or this build no data.
        var region: @Sendable (IPv4Address) -> String? = { _ in nil }
        var region6: @Sendable (IPv6Address) -> String? = { _ in nil }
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
        places = seen.map(RegionName.of).joined(separator: L("、"))
        let chosen = codes.map { $0.map(wanted.contains) == true }
        // A name in the list has its own routes. The rest of the answer is about them.
        let byRegion = !isListed && chosen.contains(true)


        let (asks, does) = (Self.words(entry), Self.words(path))
        switch listed {
        case .yes: list = L("在清单里，要求\(asks)")
        case .off: list = L("在清单里，但开关关着")
        case .related, .no: list = L("不在清单里")
        }
        title = path == .vpn && external ? L("走原来的 VPN") : does
        reason = ""
        if case .related(let name) = listed, !byRegion {
            notes.append(L("清单里有「\(name)」，") + (Wildcard.covers(name, target.target) ? L("它只代表自己。要包括子域名，请填 *.\(name)。") : L("但它不包括「\(target.target)」。")))
        }
        if now.systemProxy { notes.append(L("这台 Mac 设置了系统代理。浏览器等应用会先连到代理，之后走哪条路由代理决定。")) }

        if byRegion {
            let whole = !chosen.contains(false), name = whole ? places : L("选中的地区")
            list = L("地区「\(seen.filter(wanted.contains).map(RegionName.of).joined(separator: L("、")))」在清单里")
            if !now.on {
                reason = Self.off(path, external)
                later = L("切换到「\(now.way.name)」后，") + (whole ? L("它会\(asks)，因为它的地址在\(name)。") : L("它的几个地址只有一部分在\(name)，走哪条路要看连到哪一个。"))
            } else if !now.relays {
                differs = true
                reason = L("它的地址在\(name)，清单要求\(asks)，但地区现在没有生效。")
            } else if whole {
                path = entry; title = entry == .vpn && external ? L("走原来的 VPN") : asks
                reason = L("它的地址在\(name)，地区规则预计让它\(asks)。下面列出代理处理前的系统选路。")
            } else {
                path = .unclear; title = L("看连到哪个地址")
                reason = L("它有几个地址，只有一部分在清单选中的地区。打开它时连到哪一个，由应用决定。")
            }
            return
        }

        switch listed { case .related, .no: addable = now.editable; default: break }
        let applications = now.rules.contains { $0.enabled && $0.kind == .application }
        // What the list names, and an address that the VPN takes anyway, goes there for every application.
        if now.way == .only, applications, !isListed, !now.on || path == .direct {
            if now.on {
                path = .unclear; title = L("看由哪个应用打开")
                reason = L("选中的应用打开它时走 VPN，其他应用按下面的方式连接。")
            } else {
                reason = Self.off(path, external)
                later = L("打开后，选中的应用打开它时走 VPN，其他应用直接连接。")
            }
            return
        }
        if now.way == .except, now.on, applications {
            notes.append(L("清单里的应用打开它时直接连接，和这里的结果无关。"))
        }
        guard path != .unclear else {
            if ways.allSatisfy({ $0.way == .none }) {
                title = L("没有可用路径"); reason = L("系统当前没有可用的 IPv4 路径。")
            } else if ways.contains(where: { $0.way == .unknown }) {
                reason = L("系统没有说明会怎样连接它。请过一会儿再查。")
            } else {
                reason = L("它有几个地址，现在走的路不一样。打开它时连到哪一个，由应用决定。")
                differs = isListed && now.on
            }
            return
        }
        guard now.on else {
            reason = Self.off(path, external)
            let start = L("切换到「\(now.way.name)」后"), after = isListed ? entry : other
            var disabled = false
            if case .off = listed { disabled = true }
            later = (disabled ? L("它在清单里，但开关关着。") : "") + (after != path ? L("\(start)，它会\(Self.words(after))。")
                : isListed || disabled ? L("\(start)不变。") : L("\(start)不变，它不在清单里。"))
            return
        }

        let blocks = now.rules.filter(\.enabled).compactMap(ExternalSites.block)
        func covered(_ blocks: [IPv4CIDR]) -> IPv4CIDR? {
            blocks.first { block in ways.allSatisfy { block.contains($0.address) } }
        }
        let local = ways.allSatisfy { !ExternalPlanner.publicApplicationHost($0.address) }
        let absent = if case .off = listed { L("它在清单里，但开关关着") } else { L("它不在清单里") }
        switch (isListed, path == (isListed ? entry : other)) {
        case (true, true): reason = L("它在清单里，已经生效。")
        case (true, false):
            differs = true
            reason = L("清单要求它\(asks)，但现在没有生效。")
            if external, ways.contains(where: { ExternalPlanner.isUnroutableForDirect($0.address) }) {
                reason += L("原来的 VPN 给它的是虚拟地址，不能按网站直接连接。请改填 IP，或在原来的 VPN 里关闭虚拟 DNS（fake-ip）。")
            } else if target.kind == .domain {
                reason += L("它的地址可能刚换过，请过一分钟再查。仍然这样时，关闭后再打开。")
            } else { reason += L("请关闭后再打开。") }
        case (false, true): reason = external ? L("\(absent)，跟随原来的 VPN。之后怎样转发由那个应用决定。") : L("\(absent)，所以\(does)。")
        case (false, false):
            if let block = covered(blocks) { reason = L("它的地址在清单的 \(block.shortText) 里，所以也\(does)。") }
            else if covered(now.routes) != nil || ways.allSatisfy({ way in now.routes.contains { $0.contains(way.address) } }) {
                reason = L("它和清单里的网站用着同一个 IP，所以也\(does)。")
            } else if local, path == .direct { reason = L("它是本地网络里的地址，不经过 VPN。") }
            else if external { reason = L("\(absent)，但原来的 VPN 没有接管这个地址。") }
            else { reason = L("\(absent)，但它的地址现在\(does)，可能和清单里的某个网站用着同一个 IP。") }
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
    static func path(_ ways: [Way]) -> Path {
        if !ways.isEmpty, ways.allSatisfy({ if case .tunnel = $0 { true } else { false } }) { return .vpn }
        if !ways.isEmpty, ways.allSatisfy({ if case .direct = $0 { true } else { false } }) { return .direct }
        return .unclear
    }
    private static func off(_ path: Path, _ external: Bool) -> String {
        switch (path, external) {
        case (.vpn, true): L("现在没有分流，原来的 VPN 接管了它。")
        case (.direct, true): L("现在没有分流。原来的 VPN 没有连接，或没有接管它。")
        case (.vpn, false): L("这个连接没有打开，是这台 Mac 上的其他 VPN 接管了它。")
        case (.direct, false): L("VPN 还没有连接。")
        case (.unclear, _): L("没有开启。")
        }
    }
    private static func words(_ path: Path) -> String {
        switch path { case .vpn: L("走 VPN"); case .direct: L("直接连接"); case .unclear: L("不确定") }
    }
    static func words(_ way: Way) -> String {
        switch way {
        case .tunnel(let name): "VPN（\(name)）"
        case .direct(let name): L("直接连接（\(name)）")
        case .none: L("没有可用的网络")
        case .unknown: L("系统没有说明")
        }
    }
}

/// Bound the number of simultaneous blocking resolver calls, even after cancellation.
/// getaddrinfo itself can outlive a question. It never retains a product or a view.
private let siteWorkers: OperationQueue = {
    let queue = OperationQueue()
    queue.qualityOfService = .utility
    queue.maxConcurrentOperationCount = 4
    return queue
}()

@MainActor
private final class SiteJob<Address: Hashable & Sendable> {
    private(set) var result: SitePaths<Address>?
    private let work = BlockOperation()
    init(_ operation: @escaping @Sendable () -> SitePaths<Address>) {
        work.addExecutionBlock { [weak self] in
            let value = operation()
            Task { @MainActor [weak self] in self?.result = value }
        }
        siteWorkers.addOperation(work)
    }
    func cancel() { work.cancel() }
}

/// The only way in is an explicit question. The two families have a common deadline.
@MainActor
final class SiteQuery: ObservableObject {
    enum State: Equatable { case idle, looking, answered(SiteDiagnosis), failed(String) }
    typealias Ways = @Sendable ([IPv4Address]) -> [ExternalIPv4PathProbe.Way]
    typealias Resolve6 = @Sendable (String) throws -> [IPv6Address]
    typealias Ways6 = @Sendable ([IPv6Address]) -> [ExternalIPv6PathProbe.Way]
    typealias Compare = @Sendable ([IPv6Address], [ExternalIPv6PathProbe.Way], ExternalIPv6PathProbe.Pair) -> ExternalIPv6PathProbe.Comparison?

    @Published private(set) var state = State.idle
    private let resolve: SiteLookup.Resolve
    private let ways: Ways
    private let resolve6: Resolve6
    private let ways6: Ways6
    private let compare: Compare
    private let systemProxy: @MainActor () -> Bool
    private let patience: Int
    private var job: Task<Void, Never>?

    convenience init() {
        self.init(resolve: ExternalSystemResolver.siteIPv4, ways: ExternalIPv4PathProbe.ways,
                  resolve6: ExternalSystemResolver.siteIPv6, ways6: ExternalIPv6PathProbe.ways,
                  compare: ExternalIPv6PathProbe.compare, systemProxy: SiteQuery.usesSystemProxy)
    }

    /// Synthetic queries never fall back to a system resolver or a real interface.
    init(resolve: @escaping SiteLookup.Resolve, ways: @escaping Ways, resolve6: @escaping Resolve6 = { _ in [] },
         ways6: @escaping Ways6 = { _ in [] }, compare: @escaping Compare = { _, _, _ in nil },
         systemProxy: @escaping @MainActor () -> Bool, patience: Int = 200) {
        self.resolve = resolve; self.ways = ways; self.resolve6 = resolve6; self.ways6 = ways6
        self.compare = compare; self.systemProxy = systemProxy; self.patience = patience
    }

    func ask(_ text: String, _ product: SplitProduct) {
        forget()
        let target: SiteTarget
        do { target = try SiteTarget(text) } catch { return fail(error) }
        state = .looking
        let pair = product.source == .app && product.runs ? product.split.routes.diagnosticPair : nil
        job = Task { [resolve, ways, resolve6, ways6, compare] in
            guard !Task.isCancelled else { return }
            let v4: SiteJob<IPv4Address>?, v6: SiteJob<IPv6Address>?
            @Sendable func ipv6(_ lookup: () throws -> [IPv6Address]) -> SitePaths<IPv6Address> {
                var result = SitePaths<IPv6Address>.read(lookup, ways6)
                if let pair, result.issue == nil, !result.truncated {
                    result.comparison = compare(result.addresses, result.ways, pair)
                }
                return result
            }
            switch target {
            case .name(let name):
                v4 = SiteJob { .read({ try resolve(name) }, ways) }
                v6 = SiteJob { ipv6 { try resolve6(name) } }
            case .v4(let address):
                v4 = SiteJob { .read({ [address] }, ways) }
                v6 = nil
            case .v6(let address):
                v4 = nil
                v6 = SiteJob { ipv6 { [address] } }
            }
            defer { v4?.cancel(); v6?.cancel() }
            do {
                for _ in 0..<patience {
                    if (v4 == nil || v4?.result != nil) && (v6 == nil || v6?.result != nil) { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                try Task.checkCancellation()
                if let pair, pair != product.split.routes.diagnosticPair { invalidate(); return }
                let now = SiteAnswer.Situation(
                    source: product.source, way: product.shownWay, rules: product.lists.rules(product.shownWay, source: product.source), on: product.runs,
                    routes: product.source == .app ? product.sites.choice.routes : [], editable: product.editable, systemProxy: systemProxy(),
                    relays: product.source == .app ? product.split.phase == .running : product.tunnel.programs.phase == .on,
                    ipv6Active: product.ipv6Active,
                    ipv6Blocks: product.ipv6Active && product.split.routes.ipv6.ready ?
                        product.split.routes.ipv6.snapshot.blocks.compactMap { try? IPv6CIDR($0) } : [],
                    region: { [regions = product.regions] in regions?.code($0) },
                    region6: { [regions = product.regions] in regions?.code($0) })
                state = .answered(try SiteDiagnosis(target, v4: v4.map { $0.result ?? .init(issue: .timeout) },
                                                  v6: v6.map { $0.result ?? .init(issue: .timeout) }, now: now))
            } catch is CancellationError {} catch { fail(error) }
        }
    }
    func forget() { job?.cancel(); job = nil; state = .idle }
    func invalidate() {
        guard state != .idle else { return }
        job?.cancel(); job = nil
        state = .failed(L("网络或分流设置已变化，请重新查询。"))
    }
    private func fail(_ error: any Error) { state = .failed((error as? SiteAnswer.Problem ?? .invalid).message) }

    static func usesSystemProxy() -> Bool {
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
        return [kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesSOCKSEnable, kCFNetworkProxiesProxyAutoConfigEnable]
            .contains { (settings[$0 as String] as? NSNumber)?.boolValue == true }
    }
}

struct SiteQuerySheet: View {
    @ObservedObject var product: SplitProduct
    @State private var simulation: SimulationInput?
    @StateObject private var query: SiteQuery
    @StateObject private var events = ExternalNetworkEvents()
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
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "arrow.triangle.branch", title: L("查网站走哪条路"))
            HStack(spacing: 10) {
                TextField("网址、IPv4 或 IPv6 地址", text: $text).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
                    .onSubmit(ask)
                Button("查询", action: ask).buttonStyle(SplitPrimaryStyle())
                    .disabled(query.state == .looking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            switch query.state {
            case .idle: EmptyView()
            case .looking: HStack { ProgressView().controlSize(.small); Text("正在查询系统选路…").foregroundStyle(SplitStyle.muted) }
            case .failed(let reason): SplitNotice(text: reason, warning: true)
            case .answered(let answer): result(answer)
            }
            if let error { SplitNotice(text: error, warning: true) }
            Text("输入网站时会用这台 Mac 的 DNS 查地址。结果只反映查询时的系统选路，不访问网站、不验证公网出口、不保存记录。")
                .font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 520)
            .sheet(isPresented: Binding(get: { simulation != nil }, set: { if !$0 { simulation = nil } })) {
                if let simulation { RuleSimulation(product: product, input: simulation) }
            }
            .onAppear { focused = true; if !text.isEmpty { ask() } }
            .onChange(of: text) { query.forget(); error = nil }
            .onChange(of: product.current) { query.invalidate() }
            .onChange(of: product.source) { query.invalidate() }
            .onChange(of: product.shownWay) { query.invalidate() }
            .onChange(of: product.rules) { query.invalidate() }
            .onChange(of: product.runs) { query.invalidate() }
            .onReceive(NotificationCenter.default.publisher(for: .siteNetworkChanged)) { _ in query.invalidate() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in query.invalidate() }
            .onDisappear { events.stop(); query.forget() }
    }
    private func ask() {
        error = nil
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard events.subscribe(site: true) else { error = L("无法确认网络状态，请稍后重试。"); return }
        query.ask(text, product)
    }

    @ViewBuilder private func result(_ answer: SiteDiagnosis) -> some View {
        Text(answer.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let notice = answer.notice { SplitNotice(text: notice, warning: true) }
                if answer.proxy { SplitNotice(text: L("这台 Mac 设置了系统代理。应用可能先连接代理，之后的路径由代理决定。")) }
                ForEach(answer.sections, id: \.family) { section in
                    SplitPanel {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Text(section.family).font(.system(size: 13, weight: .bold)).foregroundStyle(SplitStyle.tint)
                                Text(section.title).font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(section.warning ? SplitStyle.amber : SplitStyle.ink)
                            }
                            if !section.detail.isEmpty {
                                Text(section.detail).foregroundStyle(SplitStyle.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        if !section.list.isEmpty { Divider(); SplitFact(title: L("清单"), value: section.list) }
                        if !section.places.isEmpty { Divider(); SplitFact(title: L("地址所在的地区"), value: section.places) }
                        ForEach(section.rows.prefix(2), id: \.address) { row in
                            Divider()
                            SplitFact(title: row.address, value: row.way).textSelection(.enabled)
                        }
                        if section.rows.count > 2 {
                            Divider()
                            DisclosureGroup(L("另有 \(section.rows.count - 2) 个地址")) {
                                ForEach(section.rows.dropFirst(2), id: \.address) { row in
                                    SplitFact(title: row.address, value: row.way).textSelection(.enabled)
                                }
                            }.padding(12)
                        }
                    }
                    ForEach(section.notes, id: \.self) { SplitNotice(text: $0) }
                }
            }
        }.frame(height: answer.sections.count == 1 ? 234 : 382)
        HStack {
            if !product.needsFile {
                let addresses = answer.sections.flatMap { $0.rows.map(\.address) }
                let host = (try? SiteTarget(answer.name))?.rule?.kind == .domain ? answer.name : ""
                if addresses.count > 1 {
                    Menu("带入规则测试") {
                        ForEach(addresses, id: \.self) { ip in
                            Button(ip) { simulation = SimulationInput(host: host, address: ip) }
                        }
                    }.fixedSize()
                } else {
                    Button("带入规则测试") { simulation = SimulationInput(host: host, address: addresses.first ?? (host.isEmpty ? answer.name : "")) }
                }
            }
            Spacer()
            if answer.addable, product.editable {
                Button("加到清单") {
                    do { try product.editor.add(answer.name); dismiss() } catch { self.error = RuleListEditor.message(error) }
                }
            }
        }
    }
}
#endif
