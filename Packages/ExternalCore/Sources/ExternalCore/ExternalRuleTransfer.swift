// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

public enum RuleInputError: Error, Equatable, Sendable {
    case wrongDirection, invalid(Int), tooMany, empty, format, file, duplicate, normalized(String)

    public var message: String {
        switch self {
        case .invalid(let line): return "第 \(line) 行无法识别。请填写域名、IPv4 地址或网段，不含网址路径。"
        case .tooMany: return "每套方案最多 64 条规则。"
        case .wrongDirection: return "文件的分流方向与当前连接方式不同。请切换连接方式后再导入。"
        case .empty: return "没有找到可导入的规则。"
        case .format: return "无法识别这个规则文件。请使用导出的 JSON 或每行一个目标的 TXT。"
        case .file: return "请选择不超过 256 KB 的本机常规文件。"
        case .duplicate: return "这个目标已经在当前方案中。"
        case .normalized(let network): return "这个网段会覆盖更多地址。若要添加整个网段，请输入 \(network)。"
        }
    }
}

/// Exchange a single profile, never the workspace, selected revision or lease.
public enum ExternalRuleTransfer {
    private static func format(_ mode: SplitRuleMode) -> String {
        switch mode {
        case .external: "vpn-splitter-rules-v1"
        case .wireGuard: "vpn-splitter-wireguard-include-v1"
        case .wireGuardBypass: "vpn-splitter-wireguard-bypass-v1"
        case .wireGuardApplications: "vpn-splitter-wireguard-applications-v1"
        }
    }
    private struct Document: Codable {
        let format: String
        let name: String
        let rules: [Entry]
    }
    private struct Entry: Codable {
        let kind: ExternalSavedRuleKind
        let target: String
        let applicationIdentifier: String?
        let enabled: Bool
    }

    public static func target(_ text: String, line: Int = 1) throws -> ExternalSavedRule {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ip = try? ExternalSavedRule(target: value).validated() {
            if value.contains("/"), value != ip.target { throw RuleInputError.normalized(ip.target) }
            return ip
        }
        // Never reinterpret a malformed numeric address or a URL as a hostname.
        guard value.contains("."), !value.hasSuffix(".."),
              let domain = try? ExternalSavedRule(kind: .domain, target: value).validated(),
              domain.target.contains("."), let suffix = domain.target.split(separator: ".").last,
              suffix.contains(where: \.isLetter) else { throw RuleInputError.invalid(line) }
        return domain
    }

    public static func textRules(_ text: String, mode: SplitRuleMode = .external) throws -> [ExternalSavedRule] {
        guard text.utf8.count <= ExternalProfileStore.maximumBytes else { throw RuleInputError.file }
        var profile = ExternalSavedProfile(name: "导入")
        for (index, part) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let value = part.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, !value.hasPrefix("#") else { continue }
            guard profile.rules.count < 64 else { throw RuleInputError.tooMany }
            if mode.managed {
                let rule = try target(value, line: index + 1)
                try mode.validate([rule])
                profile.rules.append(rule)
            } else if value.contains(",") {
                do { try profile.appendBatch(value) } catch { throw RuleInputError.invalid(index + 1) }
            } else {
                profile.rules.append(try target(value, line: index + 1))
            }
        }
        guard !profile.rules.isEmpty else { throw RuleInputError.empty }
        return profile.rules
    }

    public static func encode(_ source: ExternalSavedProfile, mode: SplitRuleMode = .external) throws -> Data {
        try mode.validate(source.rules)
        let profile = try source.validated()
        guard !profile.rules.isEmpty else { throw RuleInputError.empty }
        let doc = Document(format: format(mode), name: profile.name, rules: profile.rules.map {
            Entry(kind: $0.kind, target: $0.target, applicationIdentifier: $0.applicationIdentifier, enabled: $0.enabled)
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(doc)
    }

    public static func decode(_ data: Data, plainText: Bool, mode: SplitRuleMode = .external) throws -> ExternalSavedProfile {
        guard data.count <= ExternalProfileStore.maximumBytes else { throw RuleInputError.file }
        if plainText {
            guard var text = String(data: data, encoding: .utf8) else { throw RuleInputError.format }
            if text.first == "\u{feff}" { text.removeFirst() }
            return try ExternalSavedProfile(name: "导入的规则", rules: textRules(text, mode: mode)).validated()
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["format", "name", "rules"],
              let rows = object["rules"] as? [[String: Any]], rows.allSatisfy({
                  Set($0.keys).isSubset(of: ["kind", "target", "applicationIdentifier", "enabled"])
              }) else { throw RuleInputError.format }
        guard doc.format == format(mode) else {
            if ([.external] + SplitRuleMode.connection).contains(where: { doc.format == format($0) }) { throw RuleInputError.wrongDirection }
            throw RuleInputError.format
        }
        guard !doc.rules.isEmpty else { throw RuleInputError.empty }
        guard doc.rules.count <= 64 else { throw RuleInputError.tooMany }
        let rules = try doc.rules.enumerated().map { index, value in
            let rule = ExternalSavedRule(kind: value.kind, target: value.target,
                    applicationIdentifier: value.applicationIdentifier, enabled: value.enabled)
            guard let checked = try? rule.validated(), checked == rule else { throw RuleInputError.invalid(index + 1) }
            return checked
        }
        try mode.validate(rules)
        return try ExternalSavedProfile(name: doc.name, rules: rules).validated()
    }
}
