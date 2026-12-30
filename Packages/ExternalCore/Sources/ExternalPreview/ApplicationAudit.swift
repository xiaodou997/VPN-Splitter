// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import CryptoKit
import ExternalCore

/// One rule owner. Paths, designated requirements and CodeDirectory hashes stay in memory.
struct ApplicationFamily: Equatable, Sendable {
    var builds: [ExternalInstalledApplication]
    let problem: String?
    var first: ExternalInstalledApplication { builds[0] }
    var multiple: Bool { builds.count > 1 }
    // Identity comparisons must not depend on the language of the version suffix.
    struct Build: Equatable, Sendable {
        let name: String
        let version: String?

        static func labels(_ builds: [Self]) -> [String] {
            builds.enumerated().map { index, build in
                let version = build.version.map { " · " + $0 } ?? ""
                return build.name + version + (builds.count > 1 ? L("（版本 \(index + 1)）") : "")
            }
        }
    }
    var metadata: [Build] { builds.map { Build(name: $0.displayName, version: $0.version) } }
    var versions: [String] { Build.labels(metadata) }

    /// The link handler is not a second installation of the command. A rule naming the
    /// handler must still be explicitly changed by the user before it can match the tool.
    static func candidates(_ apps: [ExternalInstalledApplication]) -> [ExternalInstalledApplication] {
        if apps.contains(where: \.command) {
            return apps.filter { $0.command || !isHandler($0.displayName, id: $0.id) }
        }
        return apps
    }

    static func isHandler(_ name: String, id: String) -> Bool {
        id == "com.anthropic.claude-code" && name.caseInsensitiveCompare("Claude Code URL Handler") == .orderedSame
    }

    init?(_ apps: [ExternalInstalledApplication]) {
        let items = Self.candidates(apps).sorted { $0.location.path < $1.location.path }
        guard let first = items.first else { return nil }
        builds = items
        if items.contains(where: { $0.identity != .developer }),
           items.count != 1 || first.command || !first.components.isEmpty || first.team != nil {
            problem = L("本地应用的标识与其他程序冲突，无法确认来源")
            return
        }
        if let bad = items.first(where: { item in
            if item.problem != nil { return true }
            return item.identity == .unsigned ? item.verifiedCode != nil : item.verifiedCode?.count != 20
        }) {
            problem = bad.problem ?? L("无法核实应用签名")
            return
        }
        guard !Self.isHandler(first.displayName, id: first.id) else {
            problem = L("仅用于打开链接，请选择 Claude Code 命令行程序")
            return
        }
        guard items.allSatisfy({ $0.id == first.id && $0.team == first.team && $0.command == first.command }) else {
            problem = L("签名标识相同，但开发者或程序类型不同，不能合并")
            return
        }
        // An unsigned bundle is selectable for a disabled draft, never a flow identity.
        if first.identity == .unsigned { problem = nil; return }
        var seen = Set<Data>()
        builds = items.filter { item in
            guard let code = item.verifiedCode else { return false }
            return seen.insert(code).inserted
        }
        if builds.count > 1, first.team?.isEmpty != false {
            problem = L("多个版本没有可核实的共同开发者")
            return
        }
        problem = nil
    }

    var components: [ApplicationComponent] {
        var result: [ApplicationComponent] = []
        var seen: [String: Set<Data>] = [:]
        for app in builds {
            guard let code = app.verifiedCode else { continue }
            let main = ApplicationComponent(name: app.executableName ?? app.displayName, identifier: app.id,
                                            code: code, kind: "main", nativeIdentity: app.nativeIdentity)
            for part in [main] + app.components where seen[part.identifier, default: []].insert(part.code).inserted {
                result.append(part)
            }
        }
        return result
    }
}

/// User consent stays local to this list and row. Copying or importing a plan does not
/// authorize other installed versions. SplitData removes the entire preference domain.
struct ApplicationConsent {
    let list: UUID
    let defaults: UserDefaults

    private func key(_ row: UUID) -> String { "applicationVersions.v1.\(list.uuidString).\(row.uuidString)" }

    func record(_ family: ApplicationFamily, row: UUID, includeVersions: Bool) {
        guard family.problem == nil else { return }
        if let binding = localBinding(family.first, row: row) {
            defaults.set(["owner": family.first.id, "build": binding], forKey: key(row))
            return
        }
        guard let team = family.first.team, !team.isEmpty else { return }
        let old = defaults.dictionary(forKey: key(row))
        let keep = old?["owner"] as? String == family.first.id && old?["team"] as? String == team &&
            old?["multiple"] as? Bool == true
        defaults.set(["owner": family.first.id, "team": team, "multiple": keep || includeVersions], forKey: key(row))
    }

    // Bind confirmation to this exact row without writing the raw CodeDirectory hash to preferences.
    private func localBinding(_ app: ExternalInstalledApplication, row: UUID) -> Data? {
        guard app.identity.needsPin, let code = app.verifiedCode, code.count == 20 else { return nil }
        return Data(SHA256.hash(data: Data((key(row) + "." + app.identity.rawValue + "." + app.id).utf8) + code))
    }

    func check(_ family: ApplicationFamily, row: UUID) -> ApplicationIssue.Reason? {
        if let saved = defaults.dictionary(forKey: key(row)), saved["owner"] as? String == family.first.id {
            if let build = saved["build"] as? Data {
                guard family.first.identity.needsPin else { return .signer }
                return build == localBinding(family.first, row: row) ? nil : .localBuild
            }
            guard family.first.identity == .developer, saved["team"] as? String == family.first.team else { return .signer }
            if saved["multiple"] as? Bool == true { return nil }
        }
        if family.first.identity.needsPin { return .localBuild }
        return family.multiple ? .confirm : nil
    }
}

struct ApplicationIssue: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case invalid(String), handler, confirm, signer, localBuild, unsigned
    }
    let id: UUID
    let number: Int
    let name: String
    let reason: Reason
    var detail: String {
        switch reason {
        case .invalid(let text): text
        case .handler: L("这是打开链接的启动器。请改用已验签的 Claude Code 命令行程序。")
        case .confirm: L("发现同一开发者的多个版本，需确认是否一起处理。")
        case .localBuild: L("请编辑这条规则，确认使用当前主程序。更新后需要重新确认。")
        case .unsigned: L("主程序没有签名，无法识别连接来源。请先停用规则，或安装有签名的版本后重新选择。")
        case .signer: L("开发者签名已变化，请核实来源后移除并重新添加。")
        }
    }
    var label: String { L("第 \(number) 条「\(name)」") }
}

struct ApplicationIssues: Error, Sendable {
    let items: [ApplicationIssue]
    var message: String {
        guard let first = items.first else { return L("请重新检查应用规则。") }
        return first.label + "：" + first.detail + (items.count > 1 ? L(" 另有 \(items.count - 1) 条需要处理。") : "")
    }
}

/// Both the advisory UI and actual session authorizations use this evaluation.
/// The UI snapshot is never used as proof when opening a session.
struct ApplicationAudit: Sendable {
    let list: SplitList
    let families: [String: ApplicationFamily]
    var issues: [ApplicationIssue] = []

    init(list: SplitList, installed: [ExternalInstalledApplication], defaults: UserDefaults? = nil) {
        self.list = list
        families = Dictionary(grouping: installed, by: \.id).compactMapValues(ApplicationFamily.init)
        let consent = defaults.map { ApplicationConsent(list: list.id, defaults: $0) }
        let previous = defaults.flatMap { store -> [ApplicationReview.Preference]? in
            let key = "applicationComponents.v2." + list.id.uuidString
            let data = store.data(forKey: key) ?? store.data(forKey: "applicationComponents.v1." + list.id.uuidString)
            guard let data, data.count <= 4 * 1024 * 1024 else { return nil }
            return try? JSONDecoder().decode([ApplicationReview.Preference].self, from: data)
        } ?? []
        let direct = Dictionary(grouping: list.enabledRules.filter { $0.kind == .application }, by: \.applicationIdentifier)
        for (i, rule) in list.rules.enumerated() {
            guard rule.enabled, let owner = rule.sourceApp else { continue }
            let reason: ApplicationIssue.Reason?
            if owner.identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") {
                reason = .invalid(L("不能选择 VPN Splitter 自身"))
            } else if rule.kind == .application, direct[owner.identifier, default: []].count > 1 {
                reason = .invalid(L("同一个应用有重复规则，请保留一条"))
            } else if let family = families[owner.identifier] {
                if ApplicationFamily.isHandler(owner.name, id: owner.identifier) {
                    reason = family.first.command && family.problem == nil ? .handler :
                        .invalid(L("这是打开链接的启动器，未找到已验签的 Claude Code 命令行程序"))
                } else if let problem = family.problem { reason = .invalid(problem) }
                else if family.first.identity == .unsigned { reason = .unsigned }
                else if let saved = previous.first(where: { $0.rule == rule.id && $0.owner == owner.identifier }),
                        saved.team != family.first.team { reason = .signer }
                else if !family.builds.contains(where: { $0.displayName == owner.name }) {
                    reason = .invalid(L("应用名称已变化，请重新选择"))
                } else if let consent { reason = consent.check(family, row: rule.id) }
                else if family.first.identity.needsPin { reason = .localBuild }
                else { reason = family.multiple ? .confirm : nil }
            } else { reason = .invalid(L("未找到应用，请确认已安装或重新选择")) }
            if let reason { issues.append(.init(id: rule.id, number: i + 1, name: owner.name, reason: reason)) }
        }
    }

    static func scan(_ list: SplitList) async throws -> Self {
        let ids = Set(list.enabledRules.compactMap { $0.sourceApp?.identifier })
        let installed = ids.isEmpty ? [] : try await ExternalApplicationCatalog.shared.scan(verifying: ids)
        try Task.checkCancellation()
        return .init(list: list, installed: installed, defaults: .standard)
    }

    func requireValid() throws {
        guard issues.isEmpty else { throw ApplicationIssues(items: issues) }
    }
}
#endif
