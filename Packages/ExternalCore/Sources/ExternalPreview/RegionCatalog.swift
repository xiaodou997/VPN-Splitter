// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
import PolicyCore
import SwiftUI

/// The countries and regions that a list can name, and which one an address belongs to
/// (ADR-RULE-GEO-01). The extension decides about connections with the same file.
struct RegionCatalog: Sendable {
    struct Region: Identifiable, Equatable, Sendable {
        let code: String, name: String
        var id: String { code }
        /// By its name or its letters.
        func matches(_ text: String) -> Bool { name.localizedCaseInsensitiveContains(text) || code.caseInsensitiveCompare(text) == .orderedSame }
    }
    private let table: RegionTable
    private let lists: [SplitLanguage: (common: [Region], others: [Region])]
    var common: [Region] { lists[SplitLanguage.current]?.common ?? [] }
    var others: [Region] { lists[SplitLanguage.current]?.others ?? [] }

    init(_ table: RegionTable) {
        self.table = table
        let first = ["CN", "HK", "MO", "TW", "JP", "KR", "SG", "US", "GB", "DE", "FR", "CA", "AU", "RU"].filter(table.codes.contains)
        let rest = table.codes.filter { !first.contains($0) && $0 != RegionTable.unknown }
        lists = Dictionary(uniqueKeysWithValues: SplitLanguage.allCases.map { language in
            let locale = language.locale
            func region(_ code: String) -> Region {
                .init(code: code, name: locale.localizedString(forRegionCode: code) ?? code)
            }
            let sorted = rest.map(region).sorted { $0.name.compare($1.name, locale: locale) == .orderedAscending }
            return (language, (first.map(region), sorted))
        })
    }
    /// Out of the extension inside this app. A development build has it in its own resources.
    static let bundled: Self? = {
        let app = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let extensions = app.appendingPathComponent("Library/SystemExtensions")
        let inside = (try? FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? []
        for place in inside.filter({ $0.pathExtension == "systemextension" }).map({ $0.appendingPathComponent("Contents/Resources") }) + [app.appendingPathComponent("Resources")] {
            if let table = try? RegionTable(contentsOf: place.appendingPathComponent(RegionTable.file)) { return Self(table) }
        }
        return nil
    }()

    func has(_ code: String) -> Bool { code != RegionTable.unknown && table.codes.contains(code) }
    /// Nil for local addresses and those that belong to nobody.
    func code(_ address: IPv4Address) -> String? { table.code(ipv4: address.rawValue) }
    func code(_ address: IPv6Address) -> String? { table.code(ipv6: UInt64(address.rawValue >> 64)) }
    /// Such as "2026 年 12 月".
    var date: String {
        let parts = table.month.split(separator: "-").compactMap { Int($0) }
        return parts.count == 2 ? L("\(parts[0]) 年 \(parts[1]) 月") : table.month
    }
}

/// The two letters of a region in the place of a picture.
struct SplitCode: View {
    let code: String
    var size: CGFloat = 38
    var body: some View {
        Text(code).font(.system(size: size * 0.37, weight: .bold, design: .rounded)).foregroundStyle(SplitStyle.tint)
            .frame(width: size, height: size).background(SplitStyle.tint.opacity(0.11), in: .rect(cornerRadius: size * 0.30))
            .accessibilityHidden(true)
    }
}

/// One or several countries and regions for a list.
struct RegionPicker: View {
    let catalog: RegionCatalog?
    /// The list has them already.
    let saved: Set<String>
    var single = false
    @State var chosen: [String] = []
    @State var query = ""
    let add: ([String]) throws -> Void
    @State private var failure: String?
    @FocusState private var searching: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: SplitKind.region.symbol, title: L("选择国家或地区"))
            if let catalog {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称或代码，例如 日本 或 JP", text: $query).textFieldStyle(.plain).focused($searching)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                    }
                }.padding(10).background(SplitStyle.background, in: .rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SplitStyle.separator))
                list(catalog).frame(maxWidth: .infinity, maxHeight: .infinity).background(SplitStyle.background, in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("看服务器的 IP 归属地，不看网站属于哪家公司，可能有误差。")
                    HStack(spacing: 5) {
                        Text(L("数据：\(catalog.date)，"))
                        Link("IP Geolocation by DB-IP", destination: URL(string: "https://db-ip.com")!)
                    }
                }.font(.system(size: 12)).foregroundStyle(SplitStyle.muted)
            } else {
                SplitNotice(text: ApplicationSplitFailure.regions.message, warning: true)
                Spacer()
            }
            if let failure { SplitNotice(text: failure, warning: true) }
            HStack {
                if !chosen.isEmpty { Text(L("已选 \(chosen.count) 个")).foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("选用") {
                    do { try add(chosen); dismiss() } catch { failure = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }.padding(22).frame(width: 470, height: 520).background(SplitStyle.paper).onAppear { searching = true }
    }

    @ViewBuilder private func list(_ catalog: RegionCatalog) -> some View {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = key.isEmpty ? [] : (catalog.common + catalog.others).filter { $0.matches(key) }
        if !key.isEmpty, found.isEmpty { ContentUnavailableView(L("没有找到「\(key)」"), systemImage: "magnifyingglass") } else {
            List {
                if key.isEmpty {
                    Section(L("常用")) { ForEach(catalog.common) { row($0) } }
                    Section(L("其他")) { ForEach(catalog.others) { row($0) } }
                } else { ForEach(found) { row($0) } }
            }.listStyle(.plain).scrollContentBackground(.hidden).clipShape(.rect(cornerRadius: 10))
        }
    }
    private func row(_ region: RegionCatalog.Region) -> some View {
        let there = saved.contains(region.code), checked = chosen.contains(region.code)
        return Button {
            failure = nil
            if checked { chosen.removeAll { $0 == region.code } }
            else if single { chosen = [region.code] }
            else { chosen.append(region.code) }
        } label: {
            HStack(spacing: 11) {
                SplitCode(code: region.code, size: 30)
                Text(region.name).fontWeight(.medium).lineLimit(1)
                Spacer()
                if there { Text("已在清单里").foregroundStyle(.secondary) } else {
                    Image(systemName: checked ? "checkmark.square.fill" : "square").font(.title2).foregroundStyle(checked ? SplitStyle.tint : .secondary)
                }
            }.contentShape(.rect).padding(.vertical, 3)
        }.buttonStyle(.plain).disabled(there).accessibilityValue(there ? L("已在清单里") : checked ? L("已选") : L("未选"))
    }
}
#endif
