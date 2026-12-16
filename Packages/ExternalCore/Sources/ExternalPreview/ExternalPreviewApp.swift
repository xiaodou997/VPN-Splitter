// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppKit
import ExternalCore

@MainActor
final class ExternalModel: ObservableObject {
    @Published var rules = "" { didSet {
        if preview != nil { message = "规则已修改，旧预览已失效；请重新检测并预览。" }
        preview = nil
    } }
    @Published private(set) var observation: ExternalObservation?
    @Published private(set) var preview: ExternalCore.ExternalPreview?
    @Published private(set) var busy = false
    @Published private(set) var message = "先连接原 VPN，再检测当前网络。只读，无需开发签名或管理员授权。"
    private let reader = ExternalSystemReader()
    private var operation: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var token = UUID()
    func detect(previewRules: Bool) {
        guard !busy else { return }
        preview = nil; observation = nil; expiry?.cancel()
        let id = UUID(); token = id; let text = rules
        busy = true; message = "正在只读检测，未修改网络…"
        // Make the existing strong capture explicit; the separate expiry task stays weak.
        operation = Task { @MainActor [self] in
            defer { if token == id { busy = false; operation = nil } }
            do {
                let value = try await reader.capture()
                guard token == id, !Task.isCancelled else { return }
                observation = value
                if previewRules {
                    preview = try ExternalPlanner.preview(text, observation: value, now: ProcessInfo.processInfo.systemUptime)
                    message = "已预览方案中的 IPv4 地址和网段，尚未应用。域名由 Helper 预检时解析。"
                } else {
                    let topology = try ExternalPlanner.topology(value, now: ProcessInfo.processInfo.systemUptime)
                    message = "已识别\(topology.pattern.rawValue)，可继续预检。实际出口仍需验证。"
                }
            } catch {
                guard token == id, !Task.isCancelled else { return }
                preview = nil
                if let diagnostic = error as? ExternalRouteParseDiagnostic {
                    message = diagnostic.message
                } else {
                    let failure = error as? ExternalError ?? .readFailed
                    message = failure.message + "（" + failure.rawValue + "）"
                }
            }
            guard token == id, observation != nil else { return }
            // A result is a dated observation, never a live status. Clear even a failed
            // diagnostic snapshot after its remaining freshness window.
            let age = observation.map { ProcessInfo.processInfo.systemUptime - $0.capturedAtUptime } ?? 30
            expiry = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, 30 - age))) } catch { return }
                guard let self, self.token == id else { return }
                self.preview = nil; self.observation = nil
                self.message = "快照已过期，请重新检测；没有路由需要撤销。"
            }
        }
    }
    func cancel() {
        token = UUID(); operation?.cancel(); operation = nil; expiry?.cancel(); expiry = nil
        busy = false; preview = nil; observation = nil
        message = "只读检测已取消，旧结果不再显示；未停止原 VPN，未写路由或 DNS。"
    }
}

@main
struct ExternalPreviewApp: App {
    @NSApplicationDelegateAdaptor(ExternalTerminationDelegate.self) private var delegate
    @StateObject private var model: ExternalModel
    @StateObject private var profiles: ExternalProfilesModel
    @StateObject private var helper: ExternalHelperModel
    @StateObject private var flowBridge: ExternalFlowBridgeModel
    @StateObject private var watchdog: ExternalWatchdogModel
    @State private var section: ExternalSidebarSection? = .overview
    init() {
        let network = ExternalModel()
        let documents = ExternalProfilesModel()
        let control = ExternalHelperModel()
        let flow = ExternalFlowBridgeModel()
        let monitor = ExternalWatchdogModel()
        _model = StateObject(wrappedValue: network)
        _profiles = StateObject(wrappedValue: documents)
        _helper = StateObject(wrappedValue: control)
        _flowBridge = StateObject(wrappedValue: flow)
        _watchdog = StateObject(wrappedValue: monitor)
        ExternalTerminationDelegate.shouldTerminate = { [weak network, weak documents, weak control] in
            guard documents?.confirmDiscard() != false, control?.confirmQuit() != false else { return false }
            network?.cancel(); return true
        }
    }
    var body: some Scene {
        WindowGroup("VPN-Splitter · 第三方 VPN") {
            ExternalRootView(model: model, profiles: profiles, helper: helper,
                             flowBridge: flowBridge, watchdog: watchdog, selection: $section)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                    model.cancel(); helper.invalidate(); watchdog.stop()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    model.cancel(); helper.invalidate(); watchdog.stop()
                    healDegeneratedWindows()
                }
        }
        .defaultSize(width: 1080, height: 720)
        .restorationBehavior(.disabled)
        .commands {
            CommandMenu("导航") {
                Button("概览") { section = .overview }.keyboardShortcut("1", modifiers: .command)
                Button("规则") { section = .rules }.keyboardShortcut("2", modifiers: .command)
                Button("分流会话") { section = .session }.keyboardShortcut("3", modifiers: .command)
                Button("恢复") { section = .recovery }.keyboardShortcut("4", modifiers: .command)
                Button("Flow 实验") { section = .flow }.keyboardShortcut("5", modifiers: .command)
            }
            CommandMenu("规则") {
                Button("新建方案") { section = .rules; profiles.newProfile() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("保存方案") { profiles.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!profiles.canSave)
                Button("重新载入方案") { profiles.reload() }
                    .disabled(profiles.busy)
            }
            CommandMenu("分流") {
                Button("检测当前网络") { section = .session; model.detect(previewRules: false) }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.busy)
                Button(watchdog.running ? "停止 VPN 监测" : "开始 VPN 监测（只读）") {
                    section = .overview
                    if watchdog.running { watchdog.stop() } else { watchdog.start() }
                }
                Button("预览 IPv4 地址和网段") {
                    section = .session
                    model.rules = profiles.enabledRules
                    model.detect(previewRules: true)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(model.busy || profiles.busy || profiles.editor.mustReload ||
                          profiles.hasUnsavedChanges || profiles.enabledRules.isEmpty)
                Divider()
                Button("停止 / 撤销当前会话") { helper.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                Button("核查恢复状态") { section = .recovery; helper.auditRecovery() }
                    .disabled(helper.busy)
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出 VPN-Splitter") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        Settings {
            ExternalSettingsView(helper: helper)
        }
    }
}

/// Display sleep can leave windows restored at a collapsed geometry on a vanished
/// display (the "phantom mini window" defect, ex-int-10 run4: 125x124 at negative
/// origin, unreadable AX tree). Wake resets any window that shrank below a usable
/// size or landed outside every visible screen back to the default frame.
@MainActor
private func healDegeneratedWindows() {
    let fallback = NSRect(x: 100, y: 100, width: 1080, height: 720)
    for window in NSApplication.shared.windows {
        let frame = window.frame
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
        if frame.width < 400 || frame.height < 300 || !onScreen {
            window.setFrame(fallback, display: true)
        }
    }
}
#else
import Foundation
@main
struct ExternalUnsupportedPlatform {
    static func main() { print("External preview requires macOS 26+; no network read was performed.") }
}
#endif
