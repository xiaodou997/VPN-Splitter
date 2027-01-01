// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// What can go wrong with the saved lists. A document that cannot be read is never taken for an empty one.
public enum ExternalProfileError: String, Error, Sendable {
    case invalidName, invalidRules, limitExceeded, invalidDocument, unsupportedVersion
    case staleRevision, busy, unsafeStorage, readFailed, writeFailed, saveUncertain
    public var message: String {
        switch self {
        case .invalidName: SplitLanguage.current.text("名称须为 1–64 个字符。")
        case .invalidRules: SplitLanguage.current.text("这一项不能加到清单里。")
        case .limitExceeded: String(format: SplitLanguage.current.text("每份清单最多 %@ 项。"), String(describing: SplitList.maximumRules))
        case .invalidDocument: SplitLanguage.current.text("清单文件已损坏，没有改动它。")
        case .unsupportedVersion: SplitLanguage.current.text("清单由更新的版本保存，这个版本打不开。没有改动它。")
        case .staleRevision: SplitLanguage.current.text("清单刚被另一个 VPN Splitter 改过。请重新载入。")
        case .busy: SplitLanguage.current.text("另一个 VPN Splitter 正在使用清单。请先退出它。")
        case .unsafeStorage: SplitLanguage.current.text("清单所在的文件夹或文件权限不对，没有读取或改动它。")
        case .readFailed: SplitLanguage.current.text("清单没有读完整。请重试。")
        case .writeFailed: SplitLanguage.current.text("没有保存成功，清单保持原样。请确认磁盘空间足够，再试一次。")
        case .saveUncertain: SplitLanguage.current.text("不能确认清单已经保存。请重新载入。")
        }
    }
}

public enum ExternalSavedRuleKind: String, Codable, CaseIterable, Sendable {
    case ipCIDR = "IP-CIDR"
    case ipCIDR6 = "IP-CIDR6"
    case domain = "DOMAIN"
    case domainSuffix = "DOMAIN-SUFFIX"
    case domainKeyword = "DOMAIN-KEYWORD"
    case application = "APPLICATION"
    /// All addresses of one country or region, by its two letters (ADR-RULE-GEO-01).
    case region = "GEOIP"
    case geoSite = "GEOSITE"

    /// The proxy of the extension carries these out for every new connection, whichever VPN is
    /// used. Websites and addresses are routes instead.
    public var isProxied: Bool { self == .geoSite || self == .application || self == .region || self == .ipCIDR6 }
}

/// How this Mac calls a country or region.
public enum RegionName {
    private static var locale: Locale { SplitLanguage.current.locale }
    public static func of(_ code: String) -> String { locale.localizedString(forRegionCode: code) ?? code }
    /// The order of a dictionary.
    public static func precedes(_ a: String, _ b: String) -> Bool { a.compare(b, locale: locale) == .orderedAscending }
}

public struct ExternalSavedRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var kind: ExternalSavedRuleKind
    public var target: String
    public var applicationIdentifier: String?
    public var routing: RuleRouting?
    public var enabled: Bool
    public init(id: UUID = UUID(), kind: ExternalSavedRuleKind = .ipCIDR, target: String,
                applicationIdentifier: String? = nil, enabled: Bool = true, routing: RuleRouting? = nil) {
        self.routing = routing
        self.id = id; self.kind = kind; self.target = target
        self.applicationIdentifier = applicationIdentifier; self.enabled = enabled
    }
    /// As a person writes it.
    public var text: String {
        switch kind {
        case .domainSuffix: "*." + target
        case .region: RegionName.of(target)
        case .geoSite: GeoSite.find(target)?.name ?? target
        default: target
        }
    }
    private enum CodingKeys: String, CodingKey { case id, kind, target, applicationIdentifier, enabled, routing }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decodeIfPresent(ExternalSavedRuleKind.self, forKey: .kind) ?? .ipCIDR
        target = try container.decode(String.self, forKey: .target)
        applicationIdentifier = try container.decodeIfPresent(String.self, forKey: .applicationIdentifier)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        routing = try container.decodeIfPresent(RuleRouting.self, forKey: .routing)
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id); try container.encode(kind, forKey: .kind)
        try container.encode(target, forKey: .target)
        try container.encodeIfPresent(applicationIdentifier, forKey: .applicationIdentifier)
        try container.encode(enabled, forKey: .enabled)
        try container.encodeIfPresent(routing, forKey: .routing)
    }
    public func validated() throws -> Self {
        if let routing {
            var base = self
            base.routing = nil
            base = try base.validated()
            if let app = routing.application {
                guard kind != .application, try app.rule(id).validated().target == app.name else { throw ExternalProfileError.invalidRules }
            }
            base.routing = routing
            return base
        }
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ExternalProfileError.invalidRules
        }
        switch kind {
        case .ipCIDR6:
            guard trimmed.utf8.count <= 48, let block = try? IPv6CIDR(trimmed), ExternalIPv6Target.allowed(block) else {
                throw ExternalProfileError.invalidRules
            }
            return Self(id: id, kind: kind, target: block.description, enabled: enabled)
        case .ipCIDR:
            guard trimmed.utf8.count <= 18,
                  let cidr = try? IPv4CIDR(trimmed.contains("/") ? trimmed : trimmed + "/32") else {
                throw ExternalProfileError.invalidRules
            }
            return Self(id: id, kind: kind, target: cidr.description, applicationIdentifier: nil, enabled: enabled)
        case .domain:
            guard let value = Self.normalizedDomain(trimmed, suffix: false) else { throw ExternalProfileError.invalidRules }
            return Self(id: id, kind: kind, target: value, applicationIdentifier: nil, enabled: enabled)
        case .domainSuffix:
            guard let value = Self.normalizedDomain(trimmed, suffix: true) else { throw ExternalProfileError.invalidRules }
            return Self(id: id, kind: kind, target: value, applicationIdentifier: nil, enabled: enabled)
        case .domainKeyword:
            let value = trimmed.lowercased()
            guard (1...64).contains(value.utf8.count), value.utf8.allSatisfy({ byte in
                (48...57).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 46 || byte == 95
            }) else { throw ExternalProfileError.invalidRules }
            return Self(id: id, kind: kind, target: value, applicationIdentifier: nil, enabled: enabled)
        case .geoSite:
            guard applicationIdentifier == nil, GeoSite.find(target) != nil else { throw ExternalProfileError.invalidRules }
            return self
        case .region:
            let code = trimmed.uppercased()
            guard code.utf8.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) }), code != "ZZ" else { throw ExternalProfileError.invalidRules }
            return Self(id: id, kind: kind, target: code, applicationIdentifier: nil, enabled: enabled)
        case .application:
            guard (1...128).contains(trimmed.count), trimmed.utf8.count <= 512 else {
                throw ExternalProfileError.invalidRules
            }
            if let identifier = applicationIdentifier {
                guard Self.validApplicationIdentifier(identifier) else { throw ExternalProfileError.invalidRules }
                return Self(id: id, kind: kind, target: trimmed,
                            applicationIdentifier: identifier, enabled: enabled)
            }
            return Self(id: id, kind: kind, target: trimmed, applicationIdentifier: nil, enabled: enabled)
        }
    }
    private static func validApplicationIdentifier(_ value: String) -> Bool {
        (1...255).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                byte == 45 || byte == 46 || byte == 95
        }
    }
    private static func normalizedDomain(_ text: String, suffix: Bool) -> String? {
        return normalizedDomainValue(text, suffix: suffix)
    }
    /// Shared strict hostname normalization: lowercase, no "*." on exact, labels per RFC 1034.
    public static func normalizedDomainValue(_ text: String, suffix: Bool) -> String? {
        var value = text.lowercased()
        if suffix && value.hasPrefix("*.") { value.removeFirst(2) }
        while value.hasSuffix(".") { value.removeLast() }
        guard (1...253).contains(value.utf8.count), !value.contains("..") else { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return nil }
        for label in labels {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ byte in
                      (48...57).contains(byte) || (97...122).contains(byte) || byte == 45
                  }) else { return nil }
        }
        return value
    }
}

/// One named set of rules, as the flow policy compiles it.
public struct ExternalSavedProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var rules: [ExternalSavedRule]
    public init(id: UUID = UUID(), name: String, rules: [ExternalSavedRule] = []) {
        self.id = id; self.name = name; self.rules = rules
    }
    public func validated() throws -> Self {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...64).contains(title.count), title.utf8.count <= 256,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ExternalProfileError.invalidName
        }
        guard rules.count <= 64 else { throw ExternalProfileError.limitExceeded }
        guard Set(rules.map(\.id)).count == rules.count else { throw ExternalProfileError.invalidDocument }
        return try Self(id: id, name: title, rules: rules.map { try $0.validated() })
    }
    public var enabledRules: [ExternalSavedRule] { rules.filter(\.enabled) }
}
