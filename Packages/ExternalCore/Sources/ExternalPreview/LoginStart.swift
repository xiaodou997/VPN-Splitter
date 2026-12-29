// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import Carbon
import ServiceManagement

/// Opens the app after a login and goes on with what was on before, when the user wants
/// that (ADR-EX-UI-04). macOS keeps the choice. The app keeps only what was on when the
/// session ended, and only for the next start.
@MainActor
final class LoginStart: ObservableObject {
    struct System {
        /// macOS would open the app from where it is now, so it has to be at its place.
        var installed: Bool
        var status: @MainActor () -> SMAppService.Status
        var register: @MainActor () throws -> Void
        var unregister: @MainActor () throws -> Void
        var openSettings: @MainActor () -> Void

        @MainActor static let app = Self(
            installed: Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path == "/Applications",
            status: { SMAppService.mainApp.status }, register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() }, openSettings: { SMAppService.openSystemSettingsLoginItems() })
        /// A build that is not the product.
        @MainActor static let absent = Self(installed: false, status: { .notRegistered }, register: {}, unregister: {}, openSettings: {})
    }

    @Published private(set) var status: SMAppService.Status
    @Published private(set) var failed = false
    private let system: System
    private let defaults: UserDefaults
    private let key = "splitWasOnAtLogout"

    init(_ system: System, defaults: UserDefaults = .standard) {
        self.system = system; self.defaults = defaults
        status = system.status()
    }

    var isOn: Bool { status == .enabled }
    var changeable: Bool { system.installed || isOn }
    var detail: String {
        if failed { return L("没有设置成功，请重试。") }
        if !changeable { return L("请先把 VPN Splitter 放进「应用程序」文件夹，再从那里打开。") }
        if status == .requiresApproval { return L("macOS 里关闭了它。请在「系统设置 → 通用 → 登录项与扩展」里允许 VPN Splitter。") }
        return L("注销、重启或关机时分流或 VPN 正开着，下次登录后就自动继续。")
    }

    /// The user can also change it in System Settings.
    func refresh() {
        let now = system.status()
        if now != status { status = now }
    }
    func set(_ on: Bool) {
        // An answer such as "already registered" is no failure, so only the result counts.
        if on { try? system.register() } else { try? system.unregister() }
        refresh()
        failed = isOn != on && status != .requiresApproval
        if on, status == .requiresApproval { system.openSettings() }
    }
    /// For an uninstall.
    func remove() throws {
        refresh()
        guard status == .enabled || status == .requiresApproval else { return }
        try system.unregister()
        refresh()
    }

    /// `name` is what was on when macOS ended the session, or nil.
    func remember(_ name: String?) {
        refresh()
        if let name, isOn { defaults.set(name, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    /// What `remember` got, once.
    func take() -> String? {
        guard let name = defaults.string(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        refresh()
        return isOn ? name : nil
    }

    /// Whether macOS asks the app to quit because the user logs out, restarts or shuts down.
    static func endsSession(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication,
              let reason = event.attributeDescriptor(forKeyword: kAEQuitReason) ??
                event.paramDescriptor(forKeyword: kAEQuitReason) else { return false }
        return [kAEReallyLogOut, kAERestart, kAEShutDown].contains { reason.typeCodeValue == $0 || reason.enumCodeValue == $0 }
    }
}
#endif
