// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import SwiftUI
import SystemConfiguration
import ExternalCore

extension Notification.Name {
    static let splitNetworkChanged = Self("VPNSplitter.NetworkChanged")
}

/// Subscription only. Changes are coalesced, never polled, and never authorize
/// a mutation. Each capture still goes through the bounded snapshot reader.
@MainActor
final class ExternalNetworkEvents: ObservableObject {
    private var store: SCDynamicStore?
    private var pending: Task<Void, Never>?

    @discardableResult
    func subscribe() -> Bool {
        if store != nil { return true }
        guard let source = SCDynamicStoreCreate(nil, "VPN Splitter" as CFString, { _, _, _ in
            NotificationCenter.default.post(name: .splitNetworkChanged, object: nil)
        }, nil) else { return false }
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/DNS"]
        let patterns = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Interface/[^/]+/IPv4",
                        "State:/Network/Service/[^/]+/DNS"]
        guard SCDynamicStoreSetNotificationKeys(source, keys as CFArray, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(source, DispatchQueue.main) else { return false }
        store = source
        return true
    }

    func schedule(_ capture: @escaping @MainActor () -> Void) {
        pending?.cancel()
        pending = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            capture()
        }
    }

    func stop() {
        pending?.cancel(); pending = nil
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }
}

struct ExternalDetection: ViewModifier {
    // Keep the ad-hoc development preview manual unless explicitly enabled.
    static var defaultOn: Bool {
        if ApplicationSplit.available { return true }
        if Bundle.main.object(forInfoDictionaryKey: "VPNUnifiedTrial") as? Bool == true { return hasEmbeddedHelper }
        return Bundle.main.bundleIdentifier == "io.github.xiaodou997.VPNSplitter.ExternalControl" && hasEmbeddedHelper
    }
    static let hasEmbeddedHelper = Bundle.main.object(forInfoDictionaryKey: "VPNUnifiedTrial") as? Bool != false && FileManager.default.fileExists(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchServices/VPNExternalHelper").path)
    @AppStorage("automaticVPNDetection") var automatic = Self.defaultOn
    @StateObject private var events = ExternalNetworkEvents()
    @ObservedObject var model: ExternalModel
    @ObservedObject var helper: ExternalHelperModel
    let externalSelected: Bool
    @State private var asleep = false

    func body(content: Content) -> some View {
        content
            .onAppear { update() }
            .onChange(of: automatic) { update() }
            .onChange(of: externalSelected) { update() }
            .onDisappear { events.stop() }
            .onReceive(NotificationCenter.default.publisher(for: .splitNetworkChanged)) { _ in
                guard externalSelected, !asleep, automatic else { return }
                model.cancel()
                if helper.response?.result.state == .prepared && !helper.cleanupUnconfirmed { helper.invalidate() }
                requestCheck()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if externalSelected && automatic && !asleep && model.preview == nil { requestCheck() }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                asleep = true; events.stop()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                asleep = false; update()
            }
    }
    private func requestCheck() {
        events.schedule { [weak model] in model?.detect(previewRules: false) }
    }
    private func update() {
        guard automatic && !asleep && externalSelected else { events.stop(); model.notificationsUnavailable = false; model.cancel(); return }
        model.notificationsUnavailable = !events.subscribe()
        requestCheck()
    }
}

struct DetectionPreference: View {
    @AppStorage("automaticVPNDetection") var automatic = ExternalDetection.defaultOn
    var body: some View {
        Section("网络") {
            Toggle("自动检测 VPN", isOn: $automatic)
            Text("使用已有 VPN 时，在打开应用和网络变化时只读检测。不会自动开启分流。").foregroundStyle(.secondary)
        }
    }
}

extension ExternalModel {
    var detectionTitle: String {
        if busy { return "正在检测网络…" }
        switch detectionError {
        case .tunnelUnknown: return "未检测到可用 VPN"
        case .tunnelAmbiguous, .physicalAmbiguous: return "检测到多条网络路径"
        case .physicalUnknown: return "无法确认本机网络"
        case .unsupportedTopology: return "当前 VPN 路径暂不支持"
        case .some: return "网络状态待确认"
        case nil: break
        }
        if pattern.isEmpty { return "尚未检查连接" }
        return observation == nil ? "上次检测到 VPN 路径" : "已检测到 VPN"
    }
}
#endif
