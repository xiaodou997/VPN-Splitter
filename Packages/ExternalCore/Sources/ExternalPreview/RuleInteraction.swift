// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import PolicyCore

/// The rule tester previews a specific list until confirmation. The main table
/// commits moves immediately through the same editor (EX-UI-09).
struct RuleReorder: Equatable {
    let original: SplitList
    let source: SplitSource
    let way: SplitWay
    let from: Int
    let to: Int

    @MainActor init(_ product: SplitProduct, moving id: UUID, to target: UUID) throws {
        guard let list = product.lists.currentList(product.way, source: product.source),
              let from = list.rules.firstIndex(where: { $0.id == id }),
              let to = list.rules.firstIndex(where: { $0.id == target }), from != to else {
            throw ExternalProfileError.staleRevision
        }
        original = list
        source = product.source
        way = product.way
        self.from = from
        self.to = to
    }

    var rows: [ExternalSavedRule] {
        var items = original.rules
        let moving = items.remove(at: from)
        items.insert(moving, at: to)
        return items
    }

    @MainActor func validate(_ product: SplitProduct) throws {
        guard product.source == source, product.way == way,
              product.lists.currentList(way, source: source) == original else {
            throw ExternalProfileError.staleRevision
        }
    }

    @MainActor func apply(_ product: SplitProduct) throws {
        try validate(product)
        guard product.editable else { throw ExternalProfileError.busy }
        try product.editor.move(original.rules[from].id, to: original.rules[to].id)
    }
}

struct RuleTest {
    let input: SimulationInput
    let trace: RuleTrace
    let preview: RuleReorder?
    let prior: RuleTrace?
    private let list: SplitList
    private let way: SplitWay
    private let source: SplitSource

    @MainActor init(_ product: SplitProduct, input: SimulationInput, prefer: UUID? = nil) throws {
        guard let snapshot = product.lists.currentList(product.way, source: product.source) else {
            throw ExternalProfileError.readFailed
        }
        self.input = input
        list = snapshot
        source = product.source
        way = product.way
        let first = try product.trace(input)
        if let prefer {
            guard let winner = first.winner, first.path != nil, first.hits.contains(where: { $0.id == prefer }) else {
                throw ExternalProfileError.invalidRules
            }
            let move = try RuleReorder(product, moving: prefer, to: winner)
            let changed = try product.trace(input, reordering: move)
            guard changed.winner == prefer else { throw ExternalProfileError.invalidRules }
            preview = move; prior = first; trace = changed
        } else {
            preview = nil; prior = nil; trace = first
        }
    }

    @MainActor func apply(_ product: SplitProduct) throws {
        guard let preview, product.source == source, product.way == way, preview.original == list,
              try product.trace(input, reordering: preview).winner == trace.winner,
              try product.trace(input).winner == prior?.winner else { throw ExternalProfileError.staleRevision }
        try preview.apply(product)
    }
}

extension SimulationInput {
    init(rule: ExternalSavedRule) {
        self.init(application: rule.sourceApp?.identifier ?? "")
        switch rule.kind {
        case .geoSite: host = GeoSite.find(rule.target)?.suffixes.sorted().first ?? ""
        case .domain, .domainSuffix: host = rule.target
        case .ipCIDR, .ipCIDR6: address = String(rule.target.prefix { $0 != "/" })
        case .region: region = rule.target
        default: break
        }
    }

    mutating func setTarget(_ raw: String) throws {
        switch try SiteTarget(raw) {
        case .name(let name): host = name
        case .v4(let ip): address = ip.description
        case .v6(let ip): address = ip.description
        }
    }
}

/// Suggestions can only open the verified editor or run a local rule test.
/// In particular an application name never grants a signing identity.
enum RuleSuggestion {
    case test(SimulationInput)
    case edit(RuleDraft, search: String)

    var title: String {
        switch self {
        case .test: L("规则测试")
        case .edit(let draft, _): draft.original == nil ? L("添加规则") : L("编辑规则…")
        }
    }

    @MainActor static func parse(_ raw: String, for product: SplitProduct) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1024, !text.contains(where: \.isNewline) else { return nil }
        let actions: [(String, RulePath)] = [("直连", .direct), ("代理", .vpn), ("走 VPN", .vpn), ("走VPN", .vpn),
                                              (" direct", .direct), (" via vpn", .vpn)]
        if let (suffix, path) = actions.first(where: { text.lowercased().hasSuffix($0.0.lowercased()) }) {
            var item = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if item.hasPrefix("让") { item = String(item.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard !item.isEmpty else { return nil }
            var draft: RuleDraft
            var search = ""
            if let target = try? ExternalRuleTransfer.target(item) {
                let old = product.rules.first { $0.condition == target.condition }
                draft = .init(original: old, kind: SplitKind(target.kind), way: product.way)
                draft.targets = target.text
            } else if let catalog = product.regions, let region = (catalog.common + catalog.others).first(where: {
                $0.name == item || $0.code == item.uppercased()
            }) {
                let old = product.rules.first { $0.kind == .region && $0.sourceApp == nil && $0.target == region.code }
                draft = .init(original: old, kind: .region, way: product.way)
                draft.countries = [region.code]
            } else {
                guard !item.contains(where: { "*/:".contains($0) }) else { return nil }
                let saved = product.rules.filter { $0.kind == .application && matches($0.target, item) }
                draft = .init(original: saved.count == 1 ? saved.first : nil, kind: .application, way: product.way)
                search = item
            }
            draft.policy = RulePolicy(path: path, enabled: true)
            return .edit(draft, search: search)
        }
        var input = SimulationInput(), target = text
        if let delimiter = text.range(of: "访问") ?? text.range(of: " -> ") {
            let name = String(text[..<delimiter.lowerBound]).trimmingCharacters(in: .whitespaces)
            let ids = Set(product.rules.compactMap(\.sourceApp).filter { matches($0.name, name) }.map(\.identifier))
            guard ids.count == 1, let id = ids.first else { return nil }
            input.application = id
            target = String(text[delimiter.upperBound...])
        }
        guard (try? input.setTarget(target)) != nil else { return nil }
        return .test(input)
    }

    private static func matches(_ saved: String, _ name: String) -> Bool {
        saved.caseInsensitiveCompare(name) == .orderedSame ||
            (name.lowercased() == "chrome" && saved == "Google Chrome")
    }
}
#endif
