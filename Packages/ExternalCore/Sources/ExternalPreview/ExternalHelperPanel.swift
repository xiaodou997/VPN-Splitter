// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppKit
import ExternalCore
import ExternalControl

@MainActor
final class ExternalHelperModel: ObservableObject {
    @Published private(set) var registration = "未检查"
    @Published private(set) var message = "首次开启需要系统授权。只读预览版不申请权限。"
    @Published private(set) var response: ExternalControlReply?
    @Published private(set) var busy = false
    @Published var confirmed = false
    var verifyOtherSession: (@MainActor () async throws -> Void)?
    private let client = ExternalHelperClient()
    private var operation: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var generation = UUID()
    private var selection: (UUID, UUID, String)?
    @Published private(set) var cleanupUnconfirmed = false
    @Published private(set) var feedback: String?
    var prepared: Bool { response?.result.state == .prepared }
    var active: Bool { response?.result.state == .active }
    var needsRecovery: Bool { cleanupUnconfirmed && !active && !prepared }
    var locksRules: Bool { prepared || cleanupUnconfirmed || busy }
    func dismissFeedback() { feedback = nil }
    init() {
        client.onDisconnect = { [weak self] error in
            self?.invalidate()
            self?.report(error)
        }
    }
    var canApply: Bool { !busy && confirmed && response?.canApply == true && response?.result.state == .prepared }
    var canClearRecovery: Bool {
        !busy && response?.result.state == .recoveryRequired &&
            response?.result.code == "recoveryAbsent" &&
            (response?.result.recoveryCandidates ?? 0) > 0 &&
            response?.result.recoveryPresent == 0
    }
    func refresh() { registration = client.registrationStatus() }
    func probeTransport() {
        guard !locksRules else { return }
        invalidate()
        perform { [self] in
            let hello = try await client.connect()
            let status = try await client.send(.init(.status, instance: client.instance))
            guard status.instance == hello.instance else { throw ExternalControlError.invalidResponse }
            response = status
            message = "Helper 通信只读探针通过：签名校验、root 对端检查、hello 与 status 往返均成功；服务状态 \(status.result.state.rawValue) / \(status.result.code)。没有应用路由。"
            client.close()
        }
    }
    func register() {
        guard !locksRules else { return }
        let alert = NSAlert(); alert.messageText = "允许 VPN Splitter 管理直连规则？"
        alert.informativeText = "macOS 需要管理员批准辅助服务。授权后仍要确认具体的直连目标，不会自动开启分流。"
        alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "申请授权")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try client.register(); refresh(); message = "注册请求已提交；请检查系统授权状态，尚未应用分流。" }
        catch { report(error) }
    }
    func openSettings() { client.openApprovalSettings() }
    func auditRecovery() {
        guard !busy, !active, !prepared else { return }
        perform { [self] in
            if !client.isConnected { _ = try await client.connect() }
            accept(try await client.send(.init(.recoveryAudit, instance: client.instance)))
        }
    }
    func clearRecovery() {
        guard canClearRecovery else { return }
        let alert = NSAlert(); alert.messageText = "清除本工具的恢复标记？"
        alert.informativeText = "Helper 会重新采集当前网络；只有全部候选及更具体路由仍不存在时才删除 marker。不会删除任何路由或修改 DNS。"
        alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "重新核查并清除标记")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        perform { [self] in
            guard client.isConnected else { throw ExternalControlError.disconnected }
            accept(try await client.send(.init(.recoveryClear, instance: client.instance)))
        }
    }
    func unregister() {
        guard !locksRules else { return }
        let alert = NSAlert(); alert.messageText = "注销 External Helper？"
        alert.informativeText = "将先查询服务，只有无活动会话且无未确认清理时才请求注销。不会删除恢复记录。"
        alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "查询并注销")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        perform { [self] in
            try await client.unregisterAfterCleanStatus(); response = nil; refresh()
            message = "系统注销请求完成；没有删除路由或恢复记录。"
        }
    }
    private func savedSelection(_ profiles: ExternalProfilesModel) async throws -> (UUID, UUID, String) {
        try Task.checkCancellation()
        guard profiles.mode == .external, !profiles.busy, !profiles.hasUnsavedChanges, !profiles.editor.mustReload,
              let profile = profiles.editor.workspace.selected, let revision = profiles.editor.workspace.revision else {
            throw ExternalControlError.staleSelection
        }
        let rules = try profile.routeExecutionRulesText()
        guard !rules.isEmpty else { throw ExternalControlError.staleSelection }
        let before = profiles.editor.workspace; let id = profiles.changeID
        let store = try ExternalProfileStore.applicationStore()
        let disk = try await store.load()
        try Task.checkCancellation()
        guard disk == before, profiles.changeID == id, !profiles.hasUnsavedChanges,
              !profiles.busy, !profiles.editor.mustReload else { throw ExternalControlError.staleSelection }
        return (profile.id, revision, rules)
    }
    func prepare(_ profiles: ExternalProfilesModel) {
        guard !locksRules else { return }
        invalidate()
        message = "正在检查规则和当前网络…"
        perform { [self] in
            try await verifyOtherSession?()
            let selected = try await savedSelection(profiles)
            _ = try await client.connect()
            let reply = try await client.send(.init(.prepare, instance: client.instance,
                profile: selected.0, revision: selected.1, rules: selected.2))
            guard !Task.isCancelled else { throw ExternalControlError.disconnected }
            selection = selected; accept(reply)
            if reply.result.state == .prepared {
                let pattern = reply.result.diagnostic.hasPrefix("topology=segmentedDefault") ? "检测到分段默认路由。" : ""
                message = pattern + "Helper 预检通过，尚未应用。请核对提案，确认窗口最长 15 秒。"
                watch()
            } else {
                if reply.result.state == .refused {
                    let code = reply.result.code
                    let reason = code == ExternalControlError.routeLimit.rawValue
                        ? "每次最多 8 条路由，网段须为 /24 至 /32。请缩小方案范围。"
                        : ExternalError(rawValue: code)?.message ?? "请先检测当前网络并核对已保存方案。"
                    feedback = reason
                    message = "Helper 拒绝预检（\(code)）。" + reason
                }
                selection = nil; client.close()
            }
        }
    }
    func apply(_ profiles: ExternalProfilesModel) {
        guard canApply, let ticket = response?.ticket, let selected = selection else { return }
        confirmed = false
        perform { [self] in
            try await verifyOtherSession?()
            let current = try await savedSelection(profiles)
            guard current.0 == selected.0, current.1 == selected.1, current.2 == selected.2 else { throw ExternalControlError.staleSelection }
            cleanupUnconfirmed = true // From submission until an actual clean terminal reply.
            message = "正在请求应用；尚未确认添加，超时不会视为没有写入。"
            let reply = try await client.send(.init(.apply, instance: client.instance,
                profile: selected.0, revision: selected.1, ticket: ticket))
            try Task.checkCancellation()
            accept(reply)
        }
    }
    func stop() {
        guard client.isConnected else { invalidate(); return }
        if busy { invalidate(); return } // Channel loss revokes even a pending native start.
        perform { [self] in accept(try await client.send(.init(.stop, instance: client.instance))) }
    }
    func invalidate() {
        generation = UUID(); operation?.cancel(); operation = nil; monitor?.cancel(); monitor = nil
        client.close(); busy = false; confirmed = false; selection = nil; response = nil; feedback = nil
        message = cleanupUnconfirmed ? "连接已撤销；系统清理尚未确认，请保留恢复记录。不能把断开连接当成路由已恢复。" : "尚未应用；请用已保存方案重新预检。"
    }
    func confirmQuit() -> Bool {
        guard cleanupUnconfirmed else { invalidate(); return true }
        let alert = NSAlert(); alert.messageText = "分流会话尚未确认清理"
        alert.informativeText = "建议先请求停止并检查结果。强制退出不能保证撤销，恢复记录会保留。"
        alert.addButton(withTitle: "返回"); alert.addButton(withTitle: "请求停止"); alert.addButton(withTitle: "撤销连接并退出")
        switch alert.runModal() {
        case .alertSecondButtonReturn: stop(); return false
        case .alertThirdButtonReturn: invalidate(); return true
        default: return false
        }
    }
    private func accept(_ value: ExternalControlReply) {
        // Retain the one-shot ticket only during prepared; status cannot create one.
        var reply = value
        if value.result.state == .prepared, let old = response { reply.ticket = old.ticket; reply.proposals = old.proposals }
        response = reply
        switch value.result.state {
        case .active:
            feedback = value.result.diagnostic.contains("domain_refresh_truncated=yes")
                ? "域名地址超过上限，部分地址未能直连。" : nil
            cleanupUnconfirmed = true
            #if EXTERNAL_HELPER_SUSTAINED
            message = "路由已添加并读回（持续试用），实际出口仍需验证。请保持本应用运行，停止、失联或网络变化时请求撤销。"
            #else
            message = "路由添加响应及读回通过，最多 60 秒；实际目标流量尚未验证。"
            #endif
        case .closed:
            cleanupUnconfirmed = value.result.owned != 0
            if value.result.code == "recoveryCleared" {
                cleanupUnconfirmed = false
                message = "恢复标记已在新鲜零残留审计后清除；没有删除路由或修改 DNS。可以重新预检。"
            } else {
                message = "会话结束：\(value.result.code)，剩余回执 \(value.result.owned)，快照 \(value.result.comparison)。不是全系统恢复保证。"
            }
            switch value.result.code {
            case "notApplied": feedback = "确认已过期。请重新点击开启分流。"
            case "networkChanged": feedback = "网络已变化，分流已停止。请检查网络后重新开启。"
            case "none", "noSession", "recoveryCleared": feedback = nil
            default: feedback = "分流未能继续，请在诊断中查看原因。"
            }
            monitor?.cancel(); monitor = nil; client.close()
        case .recoveryRequired:
            cleanupUnconfirmed = true
            if value.result.code == "recoveryAbsent" {
                message = "恢复核查：候选 \(value.result.recoveryCandidates) 条，当前未发现候选或更具体路由。可执行二次核查后仅清除本工具 marker。"
            } else if value.result.code == "recoveryPresent" {
                message = "恢复核查：候选 \(value.result.recoveryCandidates) 条，仍发现 \(value.result.recoveryPresent) 条存在/歧义。不会提供强制删除。"
            } else {
                message = "需要恢复：\(value.result.code)。不要重复应用或删除标记。"
            }
            monitor?.cancel(); monitor = nil
        case .idle:
            if value.result.code == "noRecovery", value.result.owned == 0 {
                cleanupUnconfirmed = false
            }
            // Idle peers expire after 30s on the Helper. End this completed read-only
            // exchange so the next user action performs a fresh authenticated hello.
            client.close()
            message = value.result.code == "noRecovery"
                ? "Helper 只读核查完成：当前没有待恢复会话（noRecovery）。未应用分流。"
                : "Helper 已连接：空闲（\(value.result.code)）。未应用分流。"
        case .refused:
            feedback = "操作未完成，请检查系统授权和网络状态。"
            message = "Helper 拒绝：\(value.result.code)。"
        default: break
        }
    }
    private func report(_ error: any Error) {
        let code = (error as? ExternalControlError)?.rawValue ?? (error as? ExternalProfileError)?.rawValue ?? "unavailable"
        client.close(); monitor?.cancel(); monitor = nil
        response = nil; selection = nil; confirmed = false
        let detail: String
        if cleanupUnconfirmed {
            detail = "清理未确认，请在恢复页核查并保留恢复记录。"
        } else if code == ExternalControlError.serviceNotEnabled.rawValue {
            detail = "请在应用设置中检查 Helper 状态，完成系统授权后测试通信。"
        } else if code == ExternalControlError.authentication.rawValue {
            detail = "请从“应用程序”打开签名控制版，确认 App 和 Helper 来自同一构建。"
        } else {
            detail = "没有提交应用，请保留签名检查。"
        }
        feedback = detail
        message = "操作未完成（\(code)）。" + detail
    }
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; let id = generation
        operation = Task { @MainActor [self] in
            defer { if generation == id { busy = false; operation = nil } }
            do { try await work() }
            catch { if generation == id { report(error) } }
        }
    }
    private func watch() {
        monitor?.cancel()
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.client.isConnected else { return }
                if self.busy { continue }
                self.perform { [self] in self.accept(try await self.client.send(.init(.status, instance: self.client.instance))) }
            }
        }
    }
}

struct ExternalHelperSessionPanel: View {
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var profiles: ExternalProfilesModel

    var body: some View {
        if let response = helper.response, response.result.state == .prepared {
            VStack(alignment: .leading, spacing: 16) {
                Text("确认开启分流").font(.system(size: 25, weight: .bold))
                Text("以下 IPv4 目标将直接连接，其他流量沿用原 VPN 设置。请核对地址和出口。")
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    SplitPanel {
                        ForEach(Array(response.proposals.enumerated()), id: \.offset) { index, route in
                            if index > 0 { Divider().padding(.leading, 60) }
                            HStack {
                                SplitIcon(symbol: route.sourceDomain == nil ? "network" : "globe")
                                VStack(alignment: .leading, spacing: 3) {
                                    if let source = route.sourceDomain { Text(source).fontWeight(.medium) }
                                    Text(route.destination).font(.body.monospaced())
                                    Text("经 \(route.interface) 连接至网关 \(route.gateway)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.textSelection(.enabled)
                                Spacer()
                                Text(route.disposition == "wouldAdd" ? "新增直连" : "已有直连，保持原样")
                                    .font(.callout).foregroundStyle(.secondary)
                            }.padding(13)
                        }
                    }
                }
                if profiles.hasEnabledFlowRules {
                    SplitNotice(text: "网站按解析出的 IP 分流。共享这些地址的其他网站也可能直连。域名后缀仅匹配填写的域名本身。", warning: true)
                }
                if response.result.diagnostic.contains("truncated=yes") {
                    SplitNotice(text: "解析地址超过上限，仅列出的目标会直连。", warning: true)
                }
                if !response.canApply {
                    SplitNotice(text: "当前版本只能预览，不能开启分流。")
                }
                HStack {
                    Text("确认窗口最长 15 秒").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { helper.invalidate() }.keyboardShortcut(.cancelAction).disabled(helper.cleanupUnconfirmed)
                    #if EXTERNAL_HELPER_SUSTAINED
                    let title = "确认开启"
                    #else
                    let title = "确认开启 60 秒"
                    #endif
                    Button(title) {
                        helper.confirmed = true
                        helper.apply(profiles)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(helper.busy || !response.canApply || response.ticket == nil ||
                              profiles.hasUnsavedChanges || profiles.busy || profiles.editor.mustReload)
                }.controlSize(.large)
            }
        }
    }
}

struct ExternalRecoveryPanel: View {
    @ObservedObject var helper: ExternalHelperModel
    var body: some View {
        GroupBox("恢复与异常处理") {
            VStack(alignment: .leading, spacing: 12) {
                Text(helper.message).textSelection(.enabled)
                if let result = helper.response?.result, result.state == .recoveryRequired {
                    LabeledContent("恢复候选") { Text("\(result.recoveryCandidates)") }
                    LabeledContent("仍存在 / 歧义") { Text("\(result.recoveryPresent)") }
                }
                HStack {
                    Button("核查恢复状态（只读）") { helper.auditRecovery() }
                    Button("重新核查并清除恢复标记") { helper.clearRecovery() }
                        .disabled(!helper.canClearRecovery)
                }.disabled(helper.busy || helper.prepared || helper.active)
                Text("不会在这里强制删除路由。只有两次新鲜观察均确认候选不存在时，才删除本工具的恢复标记。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ExternalHelperSettingsPanel: View {
    @ObservedObject var helper: ExternalHelperModel
    var body: some View {
        GroupBox("系统 Helper") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("注册状态") { Text(helper.registration) }
                Text(helper.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Button("检查状态") { helper.refresh() }
                    Button("测试 Helper 通信（只读）") { helper.probeTransport() }
                        .disabled(helper.cleanupUnconfirmed)
                    Button("申请系统授权") { helper.register() }
                    Button("打开系统设置") { helper.openSettings() }
                    Button("注销 Helper") { helper.unregister() }.disabled(helper.cleanupUnconfirmed)
                }.disabled(helper.locksRules)
                Text("系统授权只允许控制 App 与 Helper 建立受限连接；不会自动应用任何分流规则。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Compatibility wrapper for focused tests and older call sites.
struct ExternalHelperPanel: View {
    @ObservedObject var helper: ExternalHelperModel
    @ObservedObject var profiles: ExternalProfilesModel
    var body: some View {
        VStack(spacing: 16) {
            ExternalHelperSessionPanel(helper: helper, profiles: profiles)
            ExternalRecoveryPanel(helper: helper)
            ExternalHelperSettingsPanel(helper: helper)
        }
    }
}
#endif
