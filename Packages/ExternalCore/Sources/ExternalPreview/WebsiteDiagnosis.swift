// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import SwiftUI

/// A match describes a hostname, not a page load. Keep the newest matching IDs
/// across polling windows and replace a row when its decision or counters change.
struct WebsiteReport {
    let host: String
    let service: GeoSite?
    let list: SplitList
    private(set) var rows: [LiveConnection] = []

    init(_ input: String, list: SplitList) throws {
        guard case .name(let host) = try SiteTarget(input) else { throw SiteAnswer.Problem.invalid }
        self.host = host
        self.service = GeoSite.service(for: host)
        self.list = list
    }

    mutating func receive(_ snapshot: [LiveConnection]) {
        let matches = snapshot.filter { row in
            guard let name = row.hostname else { return false }
            if name == host { return true }
            guard let service else { return false }
            return service.exact.contains(name) || service.suffixes.contains { name == $0 || name.hasSuffix("." + $0) }
        }
        let recent = Set(matches.map(\.id))
        rows = Array((matches + rows.filter { !recent.contains($0.id) }).prefix(LiveSnapshot.capacity))
    }

    func ruleNumber(_ row: LiveConnection) -> Int? {
        guard let index = row.rule else { return nil }
        let indices = list.rules.indices.filter { list.rules[$0].enabled }
        return indices.indices.contains(index) ? indices[index] + 1 : nil
    }

    var following: [LiveConnection] { rows.filter { $0.path == .system || $0.path == .tunnel } }
    var issues: Int { rows.count(where: LiveFilter.issues.includes) }
    var suggestion: RuleDraft? {
        guard issues == 0, !following.isEmpty,
              following.allSatisfy({ $0.rule == nil && !$0.uncertain && $0.path == .system }) else { return nil }
        let candidate = ExternalSavedRule(kind: service == nil ? .domain : .geoSite, target: service?.id ?? host)
        guard !list.rules.contains(where: { $0.covers(candidate) }) else { return nil }
        var draft = RuleDraft(original: nil, kind: service == nil ? .site : .geoSite, way: .except)
        if let service { draft.group = service.id } else { draft.targets = host }
        return draft
    }

    var advice: String {
        if rows.isEmpty { return L("没有观察到匹配的域名。请重新加载网页，或在实时连接里检查域名未知的连接。") }
        if rows.contains(where: { $0.ipv6PathUnavailable == true }) {
            return L("有 IPv6 连接无法确认直连路径。请先检查物理网络与 VPN 的 IPv6 支持。")
        }
        if issues > 0 { return L("有连接被拒绝或转发失败，请先检查连接状态。") }
        if let position = following.compactMap(ruleNumber).first {
            return L("有连接命中第 \(position) 条规则后沿用原路径。请检查这条规则及其顺序。")
        }
        if following.contains(where: { $0.uncertain || $0.path == .tunnel }) {
            return L("部分连接无法确认直连条件。请在规则测试中核对应用、域名和目的地址。")
        }
        if suggestion != nil { return L("有连接未匹配规则，跟随原 VPN。如需直连，可先查看建议规则的范围。") }
        if !following.isEmpty { return L("清单已有相关规则，请检查是否停用或被更早的规则覆盖。") }
        return L("未发现跟随原 VPN 的连接。若仍卡顿，请对照视频节点和播放器缓冲情况。")
    }
}

struct WebsiteDiagnosisView: View {
    @ObservedObject var product: SplitProduct
    @ObservedObject var split: ApplicationSplit
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var report: WebsiteReport?
    @State private var viewer: UUID?
    @State private var remaining = 30
    @State private var error: String?
    @State private var reviewing = false

    private var supported: Bool { product.source == .app && split.liveSession != nil }

    var body: some View {
        WebsiteDiagnosisPanel(text: $text, report: report, supported: supported, editable: product.editable,
                              remaining: viewer == nil ? nil : remaining, error: error,
                              begin: begin, stop: { viewer = nil }, review: { reviewing = true })
        .onChange(of: text) { if viewer == nil { report = nil; error = nil } }
        .task(id: viewer) { if let viewer { await observe(viewer) } }
        .onChange(of: split.liveSession) { report = nil; viewer = nil; reviewing = false; dismiss() }
        .onChange(of: product.source) { dismiss() }
        .sheet(isPresented: $reviewing) {
            if let report, let draft = report.suggestion, split.selection?.sourceList == report.list,
               product.lists.currentList(.except, source: .app) == report.list {
                OrderedRuleEditor(product: product, original: nil, kind: report.service == nil ? .site : .geoSite,
                                  suggestion: draft) { dismiss() }
            } else {
                Button("方案已更改，请重新诊断") { reviewing = false }.padding()
            }
        }
    }

    private func begin() {
        guard let list = split.selection?.sourceList else { return }
        do {
            let next = try WebsiteReport(text, list: list)
            text = next.host
            report = next
            remaining = 30
            error = nil
            viewer = UUID()
        } catch {
            report = nil
            self.error = L("请输入有效的网站域名或网址。")
        }
    }

    private func observe(_ token: UUID) async {
        guard let session = split.liveSession, let port = split.port else { return }
        defer { _ = port.connections(.init(session, token, .close)) }
        var action = LiveQuery.Action.open
        let end = ContinuousClock.now + .seconds(30)
        while viewer == token, session == split.liveSession, !Task.isCancelled {
            let request = LiveQuery(session, token, action)
            var iterator = port.connections(request).makeAsyncIterator()
            let data = await iterator.next()
            guard !Task.isCancelled, viewer == token, session == split.liveSession else { return }
            guard let data, let snapshot = try? LiveSnapshot.read(data, for: request) else {
                error = L("连接观察不可用，请确认分流和扩展版本。")
                report = nil
                viewer = nil
                return
            }
            report?.receive(snapshot.rows)
            let now = ContinuousClock.now
            if now >= end { viewer = nil; return }
            remaining = min(30, Int((end - now).components.seconds) + 1)
            action = .poll
            try? await Task.sleep(until: min(end, now + .seconds(1)), clock: .continuous)
        }
    }
}

struct WebsiteDiagnosisPanel: View {
    @Binding var text: String
    let report: WebsiteReport?
    let supported: Bool
    let editable: Bool
    let remaining: Int?
    let error: String?
    let begin: () -> Void
    let stop: () -> Void
    let review: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "waveform.path.ecg", title: L("网站诊断"))
            Text("输入网址后开始诊断，再重新加载网页或播放视频。只观察接下来 30 秒的新连接，不主动访问网站。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                TextField("网址或域名，例如 www.bilibili.com", text: $text)
                    .textFieldStyle(.roundedBorder).controlSize(.large).disabled(remaining != nil || !supported)
                    .onSubmit { if supported && remaining == nil { begin() } }
                Button(remaining == nil ? L("开始诊断") : L("结束观察")) {
                    if remaining == nil { begin() } else { stop() }
                }.buttonStyle(DialogActionStyle(primary: true)).disabled(!supported || text.isEmpty)
            }
            if !supported {
                Text("请先使用「VPN 应用」开启有序分流。普通地址分流和配置文件连接不提供逐连接诊断。")
                    .foregroundStyle(SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
            } else if let error {
                Text(error).foregroundStyle(SplitStyle.amber)
            } else if let report {
                WebsiteFindings(report: report, remaining: remaining)
            }
            HStack {
                if remaining == nil, report?.suggestion != nil, editable {
                    Button("查看建议规则") { review() }.buttonStyle(DialogActionStyle(primary: true))
                }
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(DialogActionStyle()).keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 650).background(SplitStyle.paper)
    }
}

struct WebsiteFindings: View {
    let report: WebsiteReport
    let remaining: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(report.service?.name ?? report.host).font(.headline).lineLimit(1)
                Spacer()
                if let remaining {
                    Text(L("正在观察 · 剩余 \(remaining) 秒")).foregroundStyle(SplitStyle.tint)
                } else { Text("观察结束").foregroundStyle(SplitStyle.muted) }
            }
            HStack {
                Text(L("相关连接 \(report.rows.count) 条"))
                Spacer()
                Text(L("跟随原 VPN \(report.following.count) 条"))
                Spacer()
                Text(L("转发异常 \(report.issues) 条"))
            }.monospacedDigit().padding(12).background(SplitStyle.wash, in: .rect(cornerRadius: 10))
            if !report.rows.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(report.rows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.hostname ?? "—").fontWeight(.medium)
                                    Text(row.source ?? "—").foregroundStyle(SplitStyle.muted)
                                }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                                Text(row.hostname == report.host ? L("输入域名") : L("同组资源"))
                                    .font(.callout).foregroundStyle(SplitStyle.muted)
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text((row.udp443 == true ? "UDP/443" : row.udp ? "UDP" : "TCP") + (row.ipv6 ? " · IPv6" : " · IPv4"))
                                    Text(row.region.map(RegionName.of) ?? "—").foregroundStyle(SplitStyle.muted)
                                }.frame(width: 119, alignment: .trailing)
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(row.path.title).foregroundStyle(row.path == .direct ? SplitStyle.direct : SplitStyle.ink)
                                    Text(reason(row)).foregroundStyle(LiveFilter.issues.includes(row) ? SplitStyle.amber : SplitStyle.muted)
                                }.frame(width: 115, alignment: .trailing)
                            }.padding(.vertical, 8)
                            Divider()
                        }
                    }
                }.frame(height: 178)
            }
            if remaining == nil {
                Text(report.advice).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            }
            Text("最多显示 64 条。按域名关联，同组连接可能来自其他页面。分流决定不能证明公网出口。")
                .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reason(_ row: LiveConnection) -> String {
        if row.ipv6PathUnavailable == true { return L("路径未确认") }
        if LiveFilter.issues.includes(row) { return L("转发异常") }
        if let index = report.ruleNumber(row) { return L("第 \(index) 条规则") }
        return row.uncertain ? L("条件不完整") : L("无明确命中")
    }
}
#endif
