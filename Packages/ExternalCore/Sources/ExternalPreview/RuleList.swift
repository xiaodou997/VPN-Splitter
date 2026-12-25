// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppCore
import ExternalCore
import PolicyCore
import ProviderConfiguration

/// What the user can do with one saved list. Every action checks its input first, then
/// saves the whole list, so no screen keeps a half-finished change.
@MainActor
struct RuleListEditor {
    let profiles: ExternalProfilesModel
    /// The connection whose addresses a list may use. Nil for an existing VPN.
    var metadata: ManagedConnectionMetadata?

    private var mode: SplitRuleMode { profiles.mode }
    private var rules: [ExternalSavedRule] { profiles.editor.draft?.rules ?? [] }

    /// Only the applications of a list that uses them can be added.
    var takesApplications: Bool { mode == .external || mode.listsApplications }
    var takesTargets: Bool { !mode.listsApplications }

    /// `besides`: what stays in the same list. Nil is the whole list as it is now.
    func check(_ targets: [String], besides: [ExternalSavedRule]? = nil) throws {
        guard mode.managed else {
            for target in targets {
                if let block = try? IPv4CIDR(target), block.prefixLength < ExternalSites.widestPrefix {
                    throw ExternalSites.Problem.tooWide(target)
                }
            }
            return
        }
        guard !targets.isEmpty, !mode.listsApplications else { return }
        guard let metadata else { throw ExternalProfileError.wireGuardRules }
        _ = try metadata.review(targets: targets.joined(separator: "\n"), scope: mode.scope)
        let sites = (besides ?? rules).filter { $0.enabled && $0.kind == .domain }.map(\.target) + targets.filter(ManagedTrafficRules.isSite)
        guard Set(sites).count <= ManagedTrafficRules.maximumSites else { throw ManagedWireGuardInputError.siteLimit }
    }
    func contains(_ rule: ExternalSavedRule, excluding: UUID? = nil) -> Bool {
        rules.contains { $0.id != excluding && $0.kind == rule.kind && $0.target == rule.target }
    }

    /// One entry or one per line. What the list already has is skipped.
    func add(_ text: String) throws {
        var new: [ExternalSavedRule] = []
        for rule in try ExternalRuleTransfer.textRules(text, mode: mode)
        where !contains(rule) && !new.contains(where: { $0.kind == rule.kind && $0.target == rule.target }) {
            new.append(rule)
        }
        guard !new.isEmpty else { throw RuleInputError.duplicate }
        try mode.validate(new)
        try check(new.filter(\.enabled).map(\.target))
        try profiles.insert(new)
    }
    func add(_ applications: [ExternalInstalledApplication]) throws {
        try profiles.insert(ApplicationChoices.additions(applications, existing: rules, enabled: true))
    }
    func edit(_ rule: ExternalSavedRule, _ text: String) throws {
        var edited = rule.kind == .ipCIDR || rule.kind == .domain ? try ExternalRuleTransfer.target(text)
            : try ExternalSavedRule(kind: rule.kind, target: text).validated()
        guard !contains(edited, excluding: rule.id) else { throw RuleInputError.duplicate }
        edited.enabled = rule.enabled
        try mode.validate([edited])
        if edited.enabled { try check([edited.target], besides: rules.filter { $0.id != rule.id }) }
        try profiles.replace(rule.id, with: edited)
    }
    func enable(_ rule: ExternalSavedRule, _ on: Bool) throws {
        if on { try check([rule.target]) }
        profiles.editRule(rule.id, enabled: on)
        profiles.save()
    }
    func remove(_ rule: ExternalSavedRule) {
        profiles.removeRule(rule.id)
        profiles.save()
    }

    static func message(_ error: any Error) -> String {
        (error as? ExternalSites.Problem)?.message ?? (error as? ManagedWireGuardInputError)?.consumerMessage ??
            (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "没有完成，清单没有改动。请重试。"
    }
}

/// What a row says about its entry right now. Empty when there is nothing worth saying.
struct RuleRowStatus: Equatable {
    enum Tone { case quiet, good, attention }
    var text = ""
    var tone = Tone.quiet

    /// What the running split knows about one entry.
    struct Live {
        var state = SplitSwitch.State.off
        /// The half that runs this entry is on.
        var running = false
        var followsVPN = false
        var connections = 0
        var answers = 0
        /// Nil for an entry that is an address itself.
        var addresses: Int?
    }

    static func external(_ rule: ExternalSavedRule, _ live: Live) -> Self {
        if rule.kind == .domainKeyword { return .init(text: "不能执行，请改填完整域名", tone: .attention) }
        if rule.kind == .application, rule.applicationIdentifier == nil { return .init(text: "请重新选择这个应用", tone: .attention) }
        guard rule.enabled, live.state == .on else { return .init() }
        guard live.running else { return .init(text: "没有生效", tone: .attention) }
        if rule.kind == .application {
            if live.followsVPN { return .init(text: "跟随原 VPN（在高级设置里选的）") }
            if live.answers > 0 { return .init(text: "正在直接连接", tone: .good) }
            return live.connections > 0 ? .init(text: "已直接连接，还没有收到回应") : .init(text: "等它联网")
        }
        if let addresses = live.addresses {
            return addresses > 0 ? .init(text: "正在直接连接", tone: .good) : .init(text: "暂时查不到地址", tone: .attention)
        }
        return .init(text: "正在直接连接", tone: .good)
    }

    /// `site`: what the connection found out about the website of this entry.
    static func managed(_ rule: ExternalSavedRule, _ mode: SplitRuleMode, connected: Bool, site: ManagedSiteState? = nil) -> Self {
        if mode.listsApplications != (rule.kind == .application) { return .init(text: "在这种方式下不起作用") }
        if rule.kind == .application, rule.applicationIdentifier == nil { return .init(text: "请重新选择这个应用", tone: .attention) }
        guard rule.enabled, connected else { return .init() }
        if rule.kind == .domain {
            switch site ?? .looking {
            case .looking: return .init(text: "正在查地址")
            case .unanswered: return .init(text: "查不到地址，没有生效", tone: .attention)
            case .unusable:
                return .init(text: mode == .wireGuardBypass ? "它的地址不能直接连接，没有生效" : "它的地址不能走 VPN，没有生效", tone: .attention)
            case .used: break
            }
        }
        return .init(text: mode == .wireGuardBypass ? "直接连接" : "走 VPN", tone: .good)
    }
}

/// Shows a list from a file before it is added next to the existing ones.
struct RuleImportSheet: View {
    let incoming: ExternalSavedProfile
    let mode: SplitRuleMode
    /// Whether the selected VPN way can use saved applications.
    let applicationsRun: Bool
    let commit: () throws -> Void
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导入为新的清单").font(.title2.bold())
            Text("\(incoming.name) · 共 \(incoming.rules.count) 项，打开 \(incoming.enabledRules.count) 项")
            List(incoming.rules) { rule in
                HStack {
                    Text(rule.kind.displayName).foregroundStyle(.secondary)
                    Text(rule.target).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(effect(rule))
                }
            }.frame(height: 210)
            if incoming.enabledRules.contains(where: { !runs($0) }) {
                SplitNotice(text: "有项目不能执行。导入后请先关掉它们的开关。", warning: true)
            }
            Text("现有清单会保留，不会自动开启。").foregroundStyle(.secondary)
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("导入") {
                    do { try commit(); dismiss() } catch { self.error = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle())
            }
        }.frame(width: 430).padding(24)
    }

    private func runs(_ rule: ExternalSavedRule) -> Bool {
        mode.managed || rule.kind.routeResolvable || applicationsRun && rule.kind == .application
    }
    private func effect(_ rule: ExternalSavedRule) -> String {
        if !rule.enabled { return "关闭" }
        guard runs(rule) else { return "不支持" }
        return mode.managed && mode != .wireGuardBypass ? "走 VPN" : "不走 VPN"
    }
}
#endif
