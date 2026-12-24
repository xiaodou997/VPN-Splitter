// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppKit
import ExternalCore

@MainActor
final class ExternalProfilesModel: ObservableObject {
    @Published private(set) var editor = ExternalProfileEditor()
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    @Published private(set) var message = "正在载入本机规则方案，不检测网络…"
    @Published private(set) var changeID = UUID()
    @Published var batchText = ""
    private var store: ExternalProfileStore?
    private var operation: Task<Void, Never>?
    /// Another list is on disk now, and in this editor.
    var onSaved: (() -> Void)?
    var mode: SplitRuleMode { store?.mode ?? .external }
    var hasUnsavedChanges: Bool { editor.isDirty || !batchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Read-only overview preview input: literal IPv4 rules only; domain rows resolve in the Helper.
    var enabledRules: String { mode == .external ? (try? editor.draft?.validated().routePreviewRulesText()) ?? "" : "" }
    var hasEnabledFlowRules: Bool { (try? editor.draft?.validated().hasEnabledFlowRules) ?? false }
    var hasRouteUnsupportedRules: Bool { (try? editor.draft?.validated().hasEnabledRouteUnsupportedRules) ?? false }
    var routeExecutionRules: String { mode == .external ? (try? editor.draft?.validated().routeExecutionRulesText()) ?? "" : "" }
    var canRouteExecute: Bool { !hasRouteUnsupportedRules && !routeExecutionRules.isEmpty }
    var canSave: Bool { editor.loaded && editor.draft != nil && !editor.mustReload && !busy }

    init(store: ExternalProfileStore? = nil) {
        do { self.store = try store ?? ExternalProfileStore.applicationStore() }
        catch { message = (error as? ExternalProfileError ?? .unsafeStorage).message; return }
        // Automatic LOCAL document loading only; no topology/collector/Helper calls.
        reload()
    }
    func confirmedWorkspace() async throws -> ExternalProfileWorkspace {
        guard let store, mode == .external, !busy, !hasUnsavedChanges, editor.loaded, !editor.mustReload,
              let value = try? await store.load(), value == editor.workspace, value.selected == editor.draft,
              !busy, !hasUnsavedChanges, !editor.mustReload else { throw ExternalProfileError.staleRevision }
        return value
    }

    func confirmDiscard() -> Bool {
        if busy {
            let alert = NSAlert(); alert.messageText = "正在保存或载入"
            alert.informativeText = "请在本次本地事务结束后再关闭或切换。"
            alert.addButton(withTitle: "返回"); _ = alert.runModal(); return false
        }
        guard hasUnsavedChanges else { return true }
        let alert = NSAlert(); alert.messageText = "放弃未保存修改？"
        alert.informativeText = "当前编辑和尚未加入列表的内容会丢弃；已保存文件保持不变。"
        alert.addButton(withTitle: "继续编辑"); alert.addButton(withTitle: "放弃修改")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func forgetFailure() { failure = nil }
    func reload() {
        guard !busy, confirmDiscard() else { return }
        transact { store, _ in try await store.load() }
    }
    func newProfile() {
        guard !busy, confirmDiscard() else { return }
        do {
            try editor.new(discard: true); batchText = ""; changeID = UUID()
            message = "新方案尚未保存。保存规则不会修改网络。"
        } catch { report(error) }
    }
    func select(_ id: UUID) {
        guard !busy, confirmDiscard() else { return }
        do {
            let candidate = try editor.workspace.selecting(id)
            guard editor.loaded, !editor.mustReload else { throw ExternalProfileError.staleRevision }
            transact { store, before in try await store.save(candidate, expectedRevision: before.workspace.revision) }
        } catch { report(error) }
    }
    func save() {
        guard canSave else { return }
        guard batchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请先将输入加入规则列表，或清空该输入；不会在保存时忽略它。"; return
        }
        do {
            let candidate = try editor.candidate()
            transact { store, before in try await store.save(candidate, expectedRevision: before.workspace.revision) }
        } catch { report(error) }
    }
    /// Commit one complete user action. Never replace an unfinished draft or
    /// carry a failed edit through a subsequent convenience action.
    func insert(_ rules: [ExternalSavedRule], asNew name: String? = nil) throws {
        guard !busy, editor.loaded, !editor.mustReload, !hasUnsavedChanges else {
            throw ExternalProfileError.unsavedChanges
        }
        try mode.validate(rules)
        var next = editor
        if name != nil || next.draft == nil {
            let base = name ?? "日常使用"
            var title = base
            var suffix = 2
            while next.workspace.profiles.contains(where: { $0.name == title }) {
                title = String(base.prefix(58)) + " \(suffix)"
                suffix += 1
            }
            try next.new(name: title)
        }
        try next.edit { $0.rules += rules }
        _ = try next.candidate()
        editor = next
        changeID = UUID()
        save()
    }
    func replace(_ id: UUID, with rule: ExternalSavedRule) throws {
        guard !busy, canSave, !hasUnsavedChanges else { throw ExternalProfileError.unsavedChanges }
        try mode.validate([rule])
        let updated = try rule.validated()
        try editor.edit { profile in
            guard let i = profile.rules.firstIndex(where: { $0.id == id }) else {
                throw ExternalProfileError.missingProfile
            }
            profile.rules[i] = ExternalSavedRule(id: id, kind: updated.kind, target: updated.target,
                applicationIdentifier: updated.applicationIdentifier, enabled: updated.enabled)
        }
        changeID = UUID()
        save()
    }
    func duplicate() {
        guard !busy, let draft = editor.draft else { return }
        guard batchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请先加入或清空批量输入；复制不会忽略待加入内容。"; return
        }
        if editor.isDirty {
            let alert = NSAlert(); alert.messageText = "复制当前编辑到新方案？"
            alert.informativeText = "当前规则（包括未保存修改）会保留在新副本中；原已保存方案不变。"
            alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "复制当前编辑")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do {
            let copy = draft.duplicated(name: String(draft.name.prefix(55)) + " 副本")
            try editor.new(name: copy.name, discard: true)
            try editor.edit { $0.name = copy.name; $0.rules = copy.rules }
            batchText = ""; changeID = UUID(); message = "副本尚未保存，不会自动应用。"
        } catch { report(error) }
    }
    func deleteSelected() {
        guard !busy, let id = editor.draft?.id, editor.workspace.profiles.contains(where: { $0.id == id }),
              !editor.mustReload else { return }
        let alert = NSAlert(); alert.messageText = "删除这套已保存方案？"
        alert.informativeText = "删除成功后不会自动选择或应用其他方案。当前未保存编辑也会丢弃。"
        alert.addButton(withTitle: "取消"); alert.addButton(withTitle: "删除方案")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            let candidate = try editor.workspace.deleting(id)
            transact { store, before in try await store.save(candidate, expectedRevision: before.workspace.revision) }
        } catch { report(error) }
    }
    func discard() {
        guard !busy, confirmDiscard() else { return }
        editor.discarded(); batchText = ""; changeID = UUID(); failure = nil
        message = editor.mustReload ? "当前编辑已放弃，仍需重新载入磁盘版本。" : "已恢复本窗口上次载入的方案，未改网络。"
    }
    func editName(_ text: String) { mutate { $0.name = text } }
    func editRule(_ id: UUID, text: String? = nil, enabled: Bool? = nil) {
        mutate { profile in
            guard let index = profile.rules.firstIndex(where: { $0.id == id }) else { return }
            if let text {
                if profile.rules[index].kind == .application, text != profile.rules[index].target {
                    profile.rules[index].applicationIdentifier = nil
                }
                profile.rules[index].target = text
            }
            if let enabled { profile.rules[index].enabled = enabled }
        }
    }
    func bindApplication(_ id: UUID, app: ExternalInstalledApplication) {
        mutate { profile in
            guard let index = profile.rules.firstIndex(where: { $0.id == id }),
                  profile.rules[index].kind == .application else { return }
            profile.rules[index].target = app.displayName
            profile.rules[index].applicationIdentifier = app.signingIdentifier
        }
        message = "已选择应用 \(app.displayName)；执行身份使用 Signing ID，不保存应用路径。尚未保存或应用。"
    }
    func moveRule(_ id: UUID, by offset: Int) { mutate { $0.move(id, by: offset) } }
    func removeRule(_ id: UUID) { mutate { $0.rules.removeAll { $0.id == id } } }
    func addBatch() {
        guard !busy else { return }
        do {
            try editor.edit { try $0.appendBatch(batchText) }
            batchText = ""; changeID = UUID()
            message = hasRouteUnsupportedRules
                ? "已加入规则。域名关键字/应用规则已保存为正式类型，但 Route Bypass 不能执行；等待 Flow Bypass。"
                : (hasEnabledFlowRules
                    ? "已加入规则。域名规则将在 Helper 预检时经系统解析展开为 IPv4 直连路由；DOMAIN-SUFFIX 仅解析 apex 域名本身。"
                    : "已加入编辑列表；CIDR 已规范化，尚未保存或应用。")
        } catch { report(error) }
    }
    private func mutate(_ body: (inout ExternalSavedProfile) -> Void) {
        guard !busy else { return }
        do { try editor.edit(body); changeID = UUID(); message = "编辑尚未保存，旧预览已失效。" }
        catch { report(error) }
    }
    private func report(_ error: any Error) {
        let failure = error as? ExternalProfileError ?? .readFailed
        self.failure = failure.message
        editor.failed(failure); changeID = UUID(); message = failure.message + "（" + failure.rawValue + "）"
    }
    private func transact(_ work: @escaping @Sendable (ExternalProfileStore, ExternalProfileEditor) async throws -> ExternalProfileWorkspace) {
        guard !busy, let store else { return }
        busy = true; failure = nil; let before = editor
        operation = Task { @MainActor [self] in
            defer { busy = false; operation = nil }
            do {
                let value = try await work(store, before)
                let changed = value.revision != before.workspace.revision
                try editor.saved(value); batchText = ""; changeID = UUID()
                defer { if changed { Task { @MainActor in onSaved?() } } }
                message = "本机方案已载入 / 保存。没有读取凭据、修改网络或执行分流。"
            } catch { report(error) }
        }
    }
}

/// Covers Dock/menu/keyboard quit; closing a window leaves shared in-memory edits
/// with the application. An OS forced termination is not a document-save guarantee.
@MainActor
final class ExternalTerminationDelegate: NSObject, NSApplicationDelegate {
    static var shouldTerminate: (@MainActor () -> Bool)?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.shouldTerminate?() == false ? .terminateCancel : .terminateNow
    }
}
#endif
