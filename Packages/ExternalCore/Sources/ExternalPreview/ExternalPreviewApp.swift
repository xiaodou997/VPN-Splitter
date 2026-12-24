// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import AppKit
import ExternalCore

@MainActor
final class ExternalModel: ObservableObject {
    @Published var rules = "" { didSet {
        if busy && previewRequested && oldValue != rules { cancel() }
        if preview != nil { message = "规则已修改，旧预览已失效；请重新检测并预览。" }
        preview = nil
    } }
    @Published private(set) var observation: ExternalObservation?
    @Published private(set) var preview: ExternalCore.ExternalPreview?
    @Published private(set) var busy = false
    @Published private(set) var message = "先连接原 VPN，再检测当前网络。只读，无需开发签名或管理员授权。"
    @Published private(set) var detectionError: ExternalError?
    @Published private(set) var pattern = ""
    @Published var notificationsUnavailable = false
    private var previewRequested = false
    private let reader = ExternalSystemReader()
    private var operation: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var token = UUID()
    func detect(previewRules: Bool) {
        guard !busy else { return }
        preview = nil; observation = nil; expiry?.cancel()
        previewRequested = previewRules
        let id = UUID(); token = id; let text = rules
        pattern = ""; detectionError = nil
        busy = true; message = "正在只读检测，未修改网络…"
        // Make the existing strong capture explicit; the separate expiry task stays weak.
        operation = Task { @MainActor [self] in
            defer { if token == id { busy = false; operation = nil } }
            do {
                let value = try await reader.capture()
                guard token == id, !Task.isCancelled else { return }
                observation = value
                if previewRules {
                    let result = try ExternalPlanner.preview(text, observation: value, now: ProcessInfo.processInfo.systemUptime)
                    preview = result; pattern = result.topology.pattern.rawValue
                    message = "已预览方案中的 IPv4 地址和网段，尚未应用。域名由 Helper 预检时解析。"
                } else {
                    let topology = try ExternalPlanner.topology(value, now: ProcessInfo.processInfo.systemUptime)
                    pattern = topology.pattern.rawValue
                    message = "已识别\(topology.pattern.rawValue)，可继续预检。实际出口仍需验证。"
                }
            } catch {
                guard token == id, !Task.isCancelled else { return }
                preview = nil
                if let observation, previewRules,
                   let valid = try? ExternalPlanner.topology(observation, now: ProcessInfo.processInfo.systemUptime) {
                    pattern = valid.pattern.rawValue
                } else { detectionError = error as? ExternalError ?? .readFailed }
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
                self.message = "快照已过期，请重新检测。"
            }
        }
    }
    func cancel() {
        token = UUID(); operation?.cancel(); operation = nil; expiry?.cancel(); expiry = nil
        busy = false; preview = nil; observation = nil; pattern = ""; detectionError = nil
        message = "只读检测已取消，旧结果不再显示；未停止原 VPN，未写路由或 DNS。"
    }
}

@main
struct ExternalPreviewApp: App {
    @NSApplicationDelegateAdaptor(ExternalTerminationDelegate.self) private var delegate
    @StateObject private var split: ApplicationSplit
    @StateObject private var sites: SiteSplit
    @StateObject private var wireGuard: WireGuardConnection
    @StateObject private var preferences: ConsumerPreferences
    @StateObject private var model: ExternalModel
    @StateObject private var profiles: ExternalProfilesModel
    @StateObject private var connections: ConnectionSelection
    @StateObject private var tunnel: UnifiedTunnel
    @StateObject private var helper: ExternalHelperModel
    @StateObject private var flowBridge: ExternalFlowBridgeModel
    @StateObject private var watchdog: ExternalWatchdogModel
    @State private var section: ExternalSidebarSection = .rules
    init() {
        let apps = ApplicationSplit()
        _split = StateObject(wrappedValue: apps)
        let sites = SiteSplit(routes: apps.routes)
        _sites = StateObject(wrappedValue: sites)
        let prefs = ConsumerPreferences()
        _preferences = StateObject(wrappedValue: prefs)
        let network = ExternalModel()
        let documents = ExternalProfilesModel()
        let files = WireGuardConnection.files()
        let connection = WireGuardConnection(split: apps, files: files)
        _wireGuard = StateObject(wrappedValue: connection)
        let modes = ConnectionSelection(files: files)
        _connections = StateObject(wrappedValue: modes)
        let control = ExternalHelperModel()
        let managed = UnifiedTunnel()
        _tunnel = StateObject(wrappedValue: managed)
        if managed.integrated {
            control.verifyOtherSession = { [weak managed] in
                guard let managed else { throw UnifiedFailure.disabled }
                try await managed.verifyExternal()
            }
        }
        let flow = ExternalFlowBridgeModel()
        let monitor = ExternalWatchdogModel()
        _model = StateObject(wrappedValue: network)
        _profiles = StateObject(wrappedValue: documents)
        _helper = StateObject(wrappedValue: control)
        _flowBridge = StateObject(wrappedValue: flow)
        _watchdog = StateObject(wrappedValue: monitor)
        ExternalTerminationDelegate.shouldTerminate = { [weak network, weak documents, weak control, weak modes, weak managed, weak prefs, weak apps, weak sites, weak connection] in
            if let apps, let sites {
                let parts = SplitParts(apps: apps, sites: sites)
                if parts.canStop {
                    if confirmSplitStop(managed: false) { parts.stop() }
                    return false
                }
                if parts.stopping { return false }
            }
            if let connection, connection.locked || connection.quitting {
                guard connection.quitting || prefs?.confirmQuit(wireGuard: true, endsConnection: true) != false else { return false }
                // The extension also removes the tunnel by itself once this app is gone.
                // Selected programs are different: this app has to release them first.
                let waits = connection.stop { NSApplication.shared.terminate(nil) }
                network?.cancel(); return !waits
            }
            if managed?.submitted == true || managed?.working == true {
                guard prefs?.confirmQuit(wireGuard: true) != false else { return false }
                managed?.stop()
                return false
            }
            let mandatory = control?.cleanupUnconfirmed == true
            guard modes?.busy != true, modes?.selected?.rules.confirmDiscard() != false,
                  documents?.confirmDiscard() != false, control?.confirmQuit() != false else { return false }
            if managed?.recovery == true {
                let alert = NSAlert()
                alert.messageText = "网络设置还需要检查"
                alert.informativeText = "退出后将保留待检查记录，下次打开时仍需核查。"
                alert.addButton(withTitle: "返回检查")
                alert.addButton(withTitle: "保留记录并退出")
                guard alert.runModal() == .alertSecondButtonReturn else { return false }
            } else if !mandatory && prefs?.confirmQuit(wireGuard: false) == false { return false }
            network?.cancel(); return true
        }
    }
    private var parts: SplitParts { .init(apps: split, sites: sites) }
    private var current: ExternalProfilesModel { connections.selected?.rules ?? profiles }

    var body: some Scene {
        Window("VPN Splitter", id: "splitter") {
            ExternalRootView(model: model, profiles: profiles, connections: connections, tunnel: tunnel, helper: helper,
                             flowBridge: flowBridge, watchdog: watchdog, selection: $section, preferences: preferences, split: split, sites: sites, wireGuard: wireGuard)
                .preferredColorScheme(preferences.appearance.scheme)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                    split.stop(); sites.stop(); tunnel.stop(); model.cancel(); helper.invalidate(); watchdog.stop()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    split.stop(); sites.stop(); tunnel.stop(); model.cancel(); helper.invalidate(); watchdog.stop()
                    healDegeneratedWindows()
                }
        }
        .defaultSize(width: 980, height: 660)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("导航") {
                Button("分流规则") { section = .rules }.keyboardShortcut("1", modifiers: .command)
                Button("连接方式") { section = .connections }.keyboardShortcut("2", modifiers: .command)
                Button("诊断与监测") { section = .diagnostics }.keyboardShortcut("3", modifiers: .command)
                Button("恢复") { section = .recovery }.keyboardShortcut("4", modifiers: .command)
                #if DEBUG
                Button("Flow 实验") { section = .flow }.keyboardShortcut("5", modifiers: .command)
                    .disabled(connections.managed)
                #endif
            }
            CommandMenu("规则") {
                Button("查看应用") {
                    section = .rules
                    NotificationCenter.default.post(name: .splitShowApplications, object: nil)
                }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("新建方案") { section = .rules; current.newProfile() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(parts.locked || tunnel.locked || wireGuard.locked || helper.locksRules || connections.busy || current.busy)
                Button("保存方案") { current.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(parts.locked || tunnel.locked || wireGuard.locked || helper.locksRules || connections.busy || !current.canSave)
                Button("重新载入方案") { current.reload() }
                    .disabled(parts.locked || tunnel.locked || wireGuard.locked || helper.locksRules || connections.busy || current.busy)
            }
            CommandMenu("分流") {
                Button("检测当前网络") { section = .diagnostics; model.detect(previewRules: false) }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.busy)
                Button(watchdog.running ? "停止 VPN 监测" : "开始 VPN 监测（只读）") {
                    section = .diagnostics
                    if watchdog.running { watchdog.stop() } else { watchdog.start() }
                }
                if connections.managed {
                    Button("检查 WireGuard 分流范围") { section = .rules; connections.review() }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                        .disabled(tunnel.locked || wireGuard.locked || !connections.canReview || helper.locksRules)
                } else {
                    Button("预览 IPv4 地址和网段") {
                        section = .diagnostics
                        model.rules = profiles.enabledRules
                        model.detect(previewRules: true)
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(connections.busy || model.busy || profiles.busy || profiles.editor.mustReload ||
                              profiles.hasUnsavedChanges || profiles.hasRouteUnsupportedRules || profiles.enabledRules.isEmpty)
                }
                Divider()
                Button(wireGuard.locked ? wireGuard.title : tunnel.submitted ? "停止 WireGuard" : "关闭分流") {
                    if parts.canStop { parts.stop() } else if wireGuard.locked { wireGuard.stop() } else if tunnel.submitted { tunnel.stop() } else { helper.stop() }
                }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!helper.active && !helper.prepared && !tunnel.submitted && !parts.canStop &&
                              (!wireGuard.locked || wireGuard.phase == .stopping))
                Button("核查恢复状态") { section = .recovery; helper.auditRecovery() }
                    .disabled(tunnel.locked || !ExternalDetection.hasEmbeddedHelper || helper.busy || helper.prepared || helper.active)
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出 VPN-Splitter") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        MenuBarExtra("VPN Splitter", systemImage: "arrow.triangle.branch", isInserted: $preferences.menuBar) {
            ConsumerMenu(connections: connections, helper: helper, tunnel: tunnel, split: split, sites: sites, wireGuard: wireGuard, section: $section)
        }
        Settings {
            ExternalSettingsView(preferences: preferences, helper: helper, tunnel: tunnel,
                                 model: model, profiles: profiles, connections: connections, split: split, sites: sites, wireGuard: wireGuard, section: $section)
                .preferredColorScheme(preferences.appearance.scheme)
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
