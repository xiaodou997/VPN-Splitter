// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
@preconcurrency import UserNotifications

/// Tells the user with a notification of macOS that something ended without a press
/// (ADR-EX-UI-06). There is never more than one, and none of something that is over.
@MainActor
final class StopAlerts: ObservableObject {
    struct System {
        var status: @MainActor () async -> UNAuthorizationStatus
        /// Returns when the user has answered, or did not want to.
        var ask: @MainActor () async -> Void
        var show: @MainActor (SplitStop) -> Void
        var clear: @MainActor () -> Void
        var openSettings: @MainActor () -> Void
        /// The user has the main window in front of them.
        var watched: @MainActor () -> Bool
        var openWindow: @MainActor () -> Void

        /// A build that is not the product. macOS has no notifications for it.
        @MainActor static let absent = Self(status: { .notDetermined }, ask: {}, show: { _ in }, clear: {}, openSettings: {}, watched: { true }, openWindow: {})
    }

    @Published private(set) var status = UNAuthorizationStatus.notDetermined
    @Published private(set) var wanted: Bool
    /// The one that was sent, until it is taken back.
    private(set) var last: SplitStop?
    private let system: System
    private let defaults: UserDefaults
    private var asked = false
    private static let key = "splitStopAlerts"

    init(_ system: System, defaults: UserDefaults = .standard) {
        self.system = system; self.defaults = defaults
        wanted = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    var denied: Bool { status == .denied }
    var detail: String {
        if wanted, denied { return L("macOS 里关闭了它的通知。请在「系统设置 → 通知」里允许 VPN Splitter。") }
        return L("VPN 或分流自己停了时，用系统通知告诉你。") + (wanted && status == .notDetermined ? L("第一次打开 VPN 后，macOS 会问一次是否允许。") : "")
    }

    func set(_ on: Bool) {
        wanted = on
        defaults.set(on, forKey: Self.key)
        if on { prepare() } else { clear() }
    }
    /// The user can also change it in System Settings.
    func refresh() async {
        let now = await system.status()
        if now != status { status = now }
    }
    func openSettings() { system.openSettings() }

    /// Something works now, so there is something to tell about. macOS asks the user only once.
    func prepare() {
        guard wanted, !asked else { return }
        Task {
            await refresh()
            guard status == .notDetermined, !asked else { return }
            asked = true
            await system.ask()
            await refresh()
        }
    }
    /// `shown`: the main window, if it is open, has the reason on it.
    func tell(_ stop: SplitStop, shown: Bool) {
        clear()
        guard wanted, !(shown && system.watched()) else { return }
        last = stop
        system.show(stop)
    }
    /// It is on again, or the user did something about it.
    func clear() {
        guard last != nil else { return }
        last = nil
        system.clear()
    }
    func openWindow() { system.openWindow() }
}

extension StopAlerts.System {
    private static let name = "stopped"

    /// `opened` follows a click on the notification.
    @MainActor static func app(opened: @escaping @MainActor () -> Void) -> Self {
        let center = UNUserNotificationCenter.current()
        StopAlertClicks.shared.opened = opened
        center.delegate = StopAlertClicks.shared
        return .init(status: { await center.notificationSettings().authorizationStatus },
                     ask: { _ = try? await center.requestAuthorization(options: .alert) },
                     show: { stop in
                         let content = UNMutableNotificationContent()
                         content.title = stop.title; content.body = stop.text
                         center.add(.init(identifier: name, content: content, trigger: nil))
                     }, clear: {
                         center.removePendingNotificationRequests(withIdentifiers: [name])
                         center.removeDeliveredNotifications(withIdentifiers: [name])
                     }, openSettings: {
                         let id = Bundle.main.bundleIdentifier ?? ""
                         if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id) { NSWorkspace.shared.open(url) }
                     }, watched: {
                         // A window in the Dock still counts as visible.
                         NSApp.isActive && NSApp.windows.contains { $0.identifier?.rawValue == "splitter" && $0.isVisible && !$0.isMiniaturized }
                     }, openWindow: {
                         // Like a click in the Dock: SwiftUI brings the main window back, also when it was never open.
                         NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
                     })
    }
}

private final class StopAlertClicks: NSObject, UNUserNotificationCenterDelegate {
    @MainActor static let shared = StopAlertClicks()
    @MainActor var opened: (() -> Void)?

    /// Whether the user sees it anyway was decided before.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        show([.banner, .list])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier { Task { @MainActor in StopAlertClicks.shared.opened?() } }
        done()
    }
}
#endif
