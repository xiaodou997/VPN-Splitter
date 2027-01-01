// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

public enum RuleInputError: Error, Equatable, Sendable {
    case editSingle
    case orderedRange
    case invalid(String), wildcard(String), broad(String), tooMany, empty, format, file, duplicate, normalized(String)
    /// A region that the data of this app does not have, or a VPN that takes only a part of all addresses.
    case region(String), regionRange, ipv6Range, ipv6Mode, ipv6Disabled, ipv6Limit

    public var message: String {
        switch self {
        case .editSingle: SplitLanguage.current.text("编辑时请只填一项。要一次添加多项，请用「添加规则」。")
        case .orderedRange: SplitLanguage.current.text("这份配置只能访问部分网段。请使用默认直连方案，保留单一走法的规则。")
        case .invalid(let text): String(format: SplitLanguage.current.text("没有看懂「%@」。请填一个网站、IPv4 地址或网段，例如 example.com 或 192.0.2.0/24。"), String(describing: text))
        case .wildcard(let text): String(format: SplitLanguage.current.text("「%@」里的 * 只能放在最前面，后面跟一个点，例如 *.example.com。"), String(describing: text))
        case .broad(let text): String(format: SplitLanguage.current.text("「%@」包含的网站太多，不能这样填。请至少写到网站的主域名，例如 *.example.com。"), String(describing: text))
        case .region(let name): String(format: SplitLanguage.current.text("这个版本没有「%@」的地区数据，不能按它分流。请安装最新的完整版本。"), String(describing: name))
        case .ipv6Limit: SplitLanguage.current.text("最多同时打开 64 条手填的 IPv6 地址或网段。")
        case .ipv6Range: SplitLanguage.current.text("请填写公网 IPv6 地址，或 /64 到 /128 的公网 IPv6 网段。")
        case .ipv6Mode: SplitLanguage.current.text("手填的 IPv6 地址目前只用于「VPN 应用」的默认 VPN。请先关掉这类条目。")
        case .ipv6Disabled: SplitLanguage.current.text("清单中有 IPv6 地址。请在「设置 → 高级」打开 IPv6 分流试用，或先关掉这些条目。")
        case .regionRange: SplitLanguage.current.text("这份配置文件只允许一部分地址走 VPN，所以不能选地区。请改为添加网站或 IP。")
        case .tooMany: String(format: SplitLanguage.current.text("每份清单最多 %@ 项。"), String(describing: SplitList.maximumRules))
        case .empty: SplitLanguage.current.text("没有找到可以添加的内容。")
        case .format: SplitLanguage.current.text("无法识别这个文件。请使用导出的 JSON，或每行一个网站或 IP 的 TXT。")
        case .file: SplitLanguage.current.text("请选择不超过 256 KB 的本机文件。")
        case .duplicate: SplitLanguage.current.text("它已经在清单里了。")
        case .normalized(let network): String(format: SplitLanguage.current.text("这个写法会包含更多地址。要添加整个网段，请填 %@。"), String(describing: network))
        }
    }
}

/// What a person types, and the file of one list. Never the revision or anything of a session.
public enum ExternalRuleTransfer {
    /// A list in a file.
    public struct Incoming: Equatable, Sendable {
        /// Nil when the file does not say; then it is the list on the screen.
        public var way: SplitWay?
        public var rules: [ExternalSavedRule]
        public init(way: SplitWay? = nil, rules: [ExternalSavedRule]) { self.way = way; self.rules = rules }
    }
    private static let format = "vpn-splitter-list-v2"
    private static let ordered = "vpn-splitter-list-v3"
    /// From before 3.0, with the list that each one belongs to now.
    private static let earlier: [String: SplitWay] = [
        "vpn-splitter-rules-v1": .except, "vpn-splitter-wireguard-bypass-v1": .except,
        "vpn-splitter-wireguard-include-v1": .only, "vpn-splitter-wireguard-applications-v1": .only
    ]
    private struct Document: Codable {
        let format: String
        let list: SplitWay?
        let rules: [Entry]
    }
    private struct Entry: Codable {
        var routing: RuleRouting?
        let kind: ExternalSavedRuleKind
        let target: String
        let applicationIdentifier: String?
        let enabled: Bool
    }

    /// One website, address or network. Of a web address only the name of the website counts.
    public static func target(_ text: String) throws -> ExternalSavedRule {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains(":"), !value.contains("://"), let block = try? IPv6CIDR(value) {
            guard ExternalIPv6Target.allowed(block) else { throw RuleInputError.ipv6Range }
            if value.contains("/"), let original = value.split(separator: "/").first,
               try IPv6Address(String(original)) != block.networkAddress { throw RuleInputError.normalized(block.description) }
            return .init(kind: .ipCIDR6, target: block.description)
        }
        if value.contains("://") {
            guard let host = URLComponents(string: value)?.encodedHost, !host.isEmpty else { throw RuleInputError.invalid(String(value.prefix(80))) }
            value = host
        } else if let end = value.firstIndex(where: { "/:?".contains($0) }), value[..<end].split(separator: ".").last?.contains(where: \.isLetter) == true {
            value = String(value[..<end]) // Copied without its beginning. A number keeps what follows, which has to be a network.
        }
        if value.contains("*") {
            let base = String(value.dropFirst(2))
            guard value.hasPrefix("*."), !base.contains("*") else { throw RuleInputError.wildcard(String(value.prefix(80))) }
            // Never wider than the site of one owner, and never an address.
            guard let rule = try? ExternalSavedRule(kind: .domainSuffix, target: base).validated() else { throw RuleInputError.invalid(String(value.prefix(80))) }
            guard rule.target.contains(".") else { throw RuleInputError.broad(String(value.prefix(80))) }
            guard SplitList.isName(rule.target) else { throw RuleInputError.invalid(String(value.prefix(80))) }
            return rule
        }
        if let ip = try? ExternalSavedRule(target: value).validated() {
            if value.contains("/"), value != ip.target { throw RuleInputError.normalized(ip.target) }
            return ip
        }
        // Never take a malformed address for a name.
        guard value.contains("."), !value.hasSuffix(".."), let domain = try? ExternalSavedRule(kind: .domain, target: value).validated(),
              SplitList.isName(domain.target) else {
            throw RuleInputError.invalid(String(value.prefix(80)))
        }
        return domain
    }

    /// Several of them, on lines or with spaces or commas between them. A line with # is a remark.
    public static func targets(_ text: String) throws -> [ExternalSavedRule] {
        guard text.utf8.count <= PrivateFolder.maximumBytes else { throw RuleInputError.file }
        var rules: [ExternalSavedRule] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            for part in line.split(whereSeparator: { $0.isWhitespace || ",，、;；".contains($0) }) {
                let rule = try target(String(part))
                guard !rules.contains(where: { $0.kind == rule.kind && $0.target == rule.target }) else { continue }
                guard rules.count < SplitList.maximumRules else { throw RuleInputError.tooMany }
                rules.append(rule)
            }
        }
        guard !rules.isEmpty else { throw RuleInputError.empty }
        return rules
    }

    public static func encode(_ list: SplitList, way: SplitWay) throws -> Data {
        guard !list.rules.isEmpty else { throw RuleInputError.empty }
        let entries = try list.validated().rules.map {
            Entry(routing: $0.routing, kind: $0.kind, target: $0.target, applicationIdentifier: $0.applicationIdentifier, enabled: $0.enabled)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let version = entries.contains { $0.routing != nil || $0.kind == .geoSite } ? ordered : format
        let bytes = try encoder.encode(Document(format: version, list: way, rules: entries))
        guard bytes.count <= PrivateFolder.maximumBytes else { throw RuleInputError.file }
        return bytes
    }

    public static func decode(_ data: Data, plainText: Bool) throws -> Incoming {
        guard data.count <= PrivateFolder.maximumBytes else { throw RuleInputError.file }
        if plainText {
            guard var text = String(data: data, encoding: .utf8) else { throw RuleInputError.format }
            if text.first == "\u{feff}" { text.removeFirst() }
            return .init(rules: try targets(text))
        }
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["format", "list", "name", "rules"]),
              let rows = object["rules"] as? [[String: Any]], rows.allSatisfy({
                  Set($0.keys).isSubset(of: ["kind", "target", "applicationIdentifier", "enabled", "routing"]) &&
                  ($0["routing"] == nil || document.format == ordered)
              }), let way = [format, ordered].contains(document.format) ? document.list : earlier[document.format] else { throw RuleInputError.format }
        guard !document.rules.isEmpty else { throw RuleInputError.empty }
        guard document.rules.count <= SplitList.maximumRules else { throw RuleInputError.tooMany }
        let rules = try document.rules.map { entry in
            // Before 3.0 it stood for the written name alone.
            let kind = entry.kind == .domainSuffix && earlier[document.format] != nil ? .domain : entry.kind
            guard kind != .geoSite || document.format == ordered else { throw RuleInputError.format }
            let rule = ExternalSavedRule(kind: kind, target: entry.target, applicationIdentifier: entry.applicationIdentifier,
                                         enabled: entry.enabled, routing: entry.routing)
            guard SplitList.accepts(rule), let checked = try? rule.validated(), checked == rule else { throw RuleInputError.invalid(String(entry.target.prefix(80))) }
            return checked
        }
        return .init(way: way, rules: rules)
    }
}
