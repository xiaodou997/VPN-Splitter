// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import SwiftUI

struct LiveRates {
    private var last: (ContinuousClock.Instant, [UUID: Int64])?
    private(set) var rates: [UUID: Int64] = [:]

    mutating func receive(_ rows: [LiveConnection], at now: ContinuousClock.Instant = .now) {
        let bytes = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.bytes) })
        defer { last = (now, bytes) }
        rates.removeAll(keepingCapacity: true)
        guard let (then, old) = last else { return }
        let elapsed = (now - then).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        guard seconds > 0 else { return }
        for (id, value) in bytes {
            guard let prior = old[id], value >= prior else { continue }
            rates[id] = Int64(exactly: (Double(value - prior) / seconds).rounded())
        }
    }
}

struct LiveConnectionsView: View {
    @ObservedObject var product: SplitProduct
    @ObservedObject var split: ApplicationSplit
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [LiveConnection] = []
    @State private var speeds = LiveRates()
    @State private var failed = false
    @State private var draft: LiveConnection?
    @State private var viewer = UUID()

    var body: some View {
        LiveConnectionsPanel(product: product, split: split, connections: rows, speeds: speeds, failed: failed, draft: $draft)
            .task { await observe() }
            .onChange(of: split.liveSession) { rows = []; draft = nil; dismiss() }
            .sheet(item: $draft) { row in
                OrderedRuleEditor(product: product, original: nil, kind: .site, suggestion: suggestion(row)) { dismiss() }
            }
    }

    private func suggestion(_ row: LiveConnection) -> RuleDraft {
        var value = RuleDraft(original: nil, kind: .site, way: product.way)
        value.targets = row.hostname ?? ""
        return value
    }

    private func observe() async {
        guard let session = split.liveSession, let port = split.port else { failed = true; return }
        let token = viewer
        defer { _ = port.connections(.init(session, token, .close)) }
        var action = LiveQuery.Action.open
        while !Task.isCancelled, session == split.liveSession {
            let request = LiveQuery(session, token, action)
            var iterator = port.connections(request).makeAsyncIterator()
            guard let data = await iterator.next(), !Task.isCancelled, session == split.liveSession,
                  let snapshot = try? LiveSnapshot.read(data, for: request) else {
                rows = []
                failed = true
                return
            }
            speeds.receive(snapshot.rows)
            rows = snapshot.rows
            action = .poll
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

enum LiveFilter: CaseIterable {
    case all, tcp, udp, udp443, ipv4, ipv6, noName, issues

    var title: String {
        switch self {
        case .all: L("全部连接")
        case .tcp: "TCP"
        case .udp: "UDP"
        case .udp443: "UDP/443"
        case .ipv4: "IPv4"
        case .ipv6: "IPv6"
        case .noName: L("域名未知")
        case .issues: L("转发异常")
        }
    }

    func includes(_ row: LiveConnection) -> Bool {
        switch self {
        case .all: true
        case .tcp: !row.udp
        case .udp: row.udp
        case .udp443: row.udp && row.udp443 == true
        case .ipv4: !row.ipv6
        case .ipv6: row.ipv6
        case .noName: row.hostname == nil
        case .issues: row.ipv6PathUnavailable == true || row.end == .failed || row.end == .limit || row.path == .refused
        }
    }
}

extension LiveConnection.Path {
    var title: String {
        switch self {
        case .system: L("跟随原 VPN")
        case .checking: L("核对中")
        case .direct: L("选择直连")
        case .tunnel: L("选择原隧道")
        case .relay: L("扩展转发")
        case .refused: L("已拒绝")
        }
    }
}

struct LiveConnectionsPanel: View {
    @ObservedObject var product: SplitProduct
    @ObservedObject var split: ApplicationSplit
    let connections: [LiveConnection]
    let speeds: LiveRates
    let failed: Bool
    @Binding var draft: LiveConnection?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sort = 0
    @State private var filter = LiveFilter.all

    private func detail(_ row: LiveConnection) -> String {
        if let index = row.rule, let selection = split.selection, selection.order.indices.contains(index) {
            let rule = selection.order[index]
            if let position = selection.sourceList.rules.firstIndex(where: { $0.id == rule.id }) {
                return "#\(position + 1) " + rule.displayTarget
            }
        }
        return row.uncertain ? L("条件不完整") : L("无明确命中")
    }

    private func status(_ row: LiveConnection) -> String {
        if row.ipv6PathUnavailable == true { return L("路径未确认") }
        return switch row.end {
        case .failed: L("转发失败")
        case .limit: L("并发已满")
        case .cancelled: L("已取消")
        case .completed: L("已结束")
        case nil: row.path == .system || row.path == .refused ? "—" : L("处理中")
        }
    }

    private func network(_ row: LiveConnection) -> String {
        (row.udp ? (row.udp443 == true ? "UDP/443" : "UDP") : "TCP") + (row.ipv6 ? " · IPv6" : " · IPv4")
    }

    private func area(_ row: LiveConnection) -> String { row.region.map(RegionName.of) ?? "—" }

    private func filtered(_ rows: [LiveConnection]) -> [LiveConnection] {
        let matching = rows.filter { row in
            guard filter.includes(row) else { return false }
            let protocolHint = row.udp443 == true ? "QUIC" : nil
            return query.isEmpty || [row.hostname, row.source, row.region, area(row), row.path.title, detail(row), network(row), status(row), protocolHint]
                .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        switch sort {
        case 1: return matching.sorted { (rate($0) ?? -1) > (rate($1) ?? -1) }
        case 2: return matching.sorted { $0.bytes > $1.bytes }
        default: return matching
        }
    }

    private func rate(_ row: LiveConnection) -> Int64? {
        guard row.path != .system, row.path != .refused, row.end == nil else { return nil }
        return speeds.rates[row.id]
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let items = filtered(connections)
            HStack {
                SplitHeading(symbol: "waveform.path.ecg", title: L("实时连接"))
                Spacer()
                Text(L("显示 \(items.count) / \(connections.count) 条")).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack {
                TextField("搜索应用、域名、地区、规则或走法", text: $query).textFieldStyle(.roundedBorder)
                Picker("筛选连接", selection: $filter) {
                    ForEach(LiveFilter.allCases, id: \.self) { kind in Text(kind.title) }
                }.labelsHidden().frame(width: 130).accessibilityLabel("筛选连接")
                Picker("", selection: $sort) {
                    ForEach(0..<3, id: \.self) { index in
                        Text([L("最新"), L("下载速度"), L("累计下载")][index])
                    }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            Table(items) {
                TableColumn("目标 / 应用") { row in
                    VStack(alignment: .leading) {
                        Text(row.hostname ?? L("域名未知")).fontWeight(.medium)
                        Text(row.source ?? "—").foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle)
                        .help([row.hostname, row.source].compactMap { $0 }.joined(separator: " · "))
                }.width(min: 162, ideal: 207)
                TableColumn("地区 / 协议") { row in
                    VStack(alignment: .leading) {
                        Text(area(row))
                        Text(network(row)).foregroundStyle(.secondary)
                    }
                }.width(116)
                TableColumn("分流决定 / 规则") { row in
                    VStack(alignment: .leading) {
                        Text(row.path.title).foregroundStyle(row.path == .direct ? SplitStyle.amber : SplitStyle.ink)
                        Text(detail(row)).foregroundStyle(.secondary)
                    }.lineLimit(1).help(detail(row))
                }.width(min: 118, ideal: 154)
                TableColumn("速度 / 下载") { row in
                    VStack(alignment: .leading) {
                        Text(rate(row).map { bytes($0) + "/s" } ?? "—")
                        Text(row.path == .system || row.path == .refused ? "—" : bytes(row.bytes)).foregroundStyle(.secondary)
                    }.monospacedDigit()
                }.width(106)
                TableColumn("状态") { row in
                    Text(status(row))
                        .foregroundStyle(LiveFilter.issues.includes(row) ? SplitStyle.amber : SplitStyle.ink)
                        .help(row.ipv6PathUnavailable == true ? L("无法确认 IPv6 直连路径，此连接沿用原路径。") : status(row))
                }.width(76)
                TableColumn("") { row in
                    Button { draft = row } label: { Image(systemName: "plus.circle") }
                        .buttonStyle(.borderless).help("用此域名添加规则").accessibilityLabel("用此域名添加规则")
                        .disabled(row.hostname == nil || !product.editable || product.source != .app)
                }.width(28)
            }
            .environment(\.defaultMinListRowHeight, 46)
            .overlay {
                if failed {
                    Text("连接观察不可用，请确认分流和扩展版本。")
                } else if filter == .ipv6 && split.selection?.dual == false {
                    Text("本次未开启 IPv6 分流，无法在这里观察 IPv6 连接。")
                } else if items.isEmpty {
                    Text(connections.isEmpty ? L("等待新连接，请重新加载要排查的网页。") : L("没有符合条件的连接"))
                }
            }
            HStack {
                Text("仅显示最近 64 条新连接。UDP 按首个目标显示，UDP/443 可能使用 QUIC。下载仅统计扩展写回的数据，分流决定不代表公网出口。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 870, height: 540).background(SplitStyle.paper)
    }
}
#endif
