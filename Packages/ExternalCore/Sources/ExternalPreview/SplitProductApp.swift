// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import SwiftUI

/// The signed product and the development builds share their models but no screen: the
/// product creates nothing it does not use (ADR-EX-UI-02).
@main
enum ExternalPreviewLaunch {
    @MainActor static func main() {
        if ApplicationSplit.available { SplitProductApp.main() } else { ExternalPreviewApp.main() }
    }
}

@MainActor
final class SplitProductDelegate: NSObject, NSApplicationDelegate {
    static var opened: (() -> Void)?
    static var quits: ((_ endsSession: Bool) -> NSApplication.TerminateReply)?
    func applicationDidFinishLaunching(_ notification: Notification) { Self.opened?() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.quits?(LoginStart.endsSession(NSAppleEventManager.shared().currentAppleEvent)) ?? .terminateNow
    }
}

/// macOS opens no window when it starts the app as a login item; the menu bar shows the state.
struct SplitProductApp: App {
    @NSApplicationDelegateAdaptor(SplitProductDelegate.self) private var delegate
    /// Not observed here: only the views that show it follow it, not the whole scene.
    private let product: SplitProduct
    @StateObject private var preferences: ConsumerPreferences

    init() {
        let product = SplitProduct(), preferences = ConsumerPreferences()
        self.product = product
        _preferences = StateObject(wrappedValue: preferences)
        SplitProductDelegate.opened = { product.resume() }
        SplitProductDelegate.quits = { endsSession in
            product.mayQuit(endsSession: endsSession,
                            ask: { preferences.confirmQuit(connection: product.tunnel.locked, endsConnection: product.tunnel.locked, endsSplit: true) },
                            go: {
                                if endsSession { NSApplication.shared.reply(toApplicationShouldTerminate: true) } else { NSApplication.shared.terminate(nil) }
                            })
        }
    }

    var body: some Scene {
        Window("VPN Splitter", id: "splitter") {
            SplitHome(product: product, preferences: preferences)
                .preferredColorScheme(preferences.appearance.scheme)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    healDegeneratedWindows()
                }
        }
        .defaultSize(width: 700, height: 680)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("分流") { SplitCommands(product: product) }
            CommandGroup(replacing: .appTermination) {
                Button("退出 VPN Splitter") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            }
        }
        MenuBarExtra(isInserted: $preferences.menuBar) {
            SplitMenu(product: product)
        } label: { SplitMenuLabel(product: product) }
        Settings {
            SplitSettings(product: product, preferences: preferences).preferredColorScheme(preferences.appearance.scheme)
        }
    }
}

private struct SplitCommands: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SplitPressButton(product: product).keyboardShortcut(".", modifiers: .command)
        Divider()
        Button("添加应用…") { ask(.applications) }.keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(!product.editable || !product.editor.takesApplications)
        Button("添加网站或 IP…") { ask(.targets) }.keyboardShortcut("n", modifiers: .command)
            .disabled(!product.editable || !product.editor.takesTargets)
        Divider()
        Button("查网站走哪条路…") { ask(.question) }.keyboardShortcut("k", modifiers: .command)
        Button("打不开怎么办？") { ask(.help) }
    }
    private func ask(_ request: SplitProduct.Request) {
        product.request = request
        openWindow(id: "splitter")
    }
}

/// One wording for the same press in every menu.
private struct SplitPressButton: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        let summary = product.summary
        Button(product.managed ? summary.isOn ? "断开 VPN" : "连接 VPN" : summary.isOn ? "关闭分流" : "开启分流") { product.press() }
            .disabled(summary.press == .none)
    }
}

private struct SplitMenuLabel: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        Image(systemName: product.needsUser ? "exclamationmark.triangle" : "arrow.triangle.branch")
            .accessibilityLabel("VPN Splitter，" + product.summary.title)
    }
}

struct SplitMenu: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let summary = product.summary
        Text(summary.title)
        Text(product.notice?.text ?? summary.detail)
        Divider()
        if summary.recovers { Button("检查并清理") { product.power.recover() } } else { SplitPressButton(product: product) }
        if product.power.state == .asking || product.tunnel.phase == .authorizing {
            Button("打开系统设置…") { product.split.openExtensionSettings() }
        }
        Button("打开 VPN Splitter") { show() }
        Button("打不开怎么办？") { product.request = .help; show() }
        Button("设置…") { NSApp.activate(); openSettings() }
        Divider()
        Button("退出 VPN Splitter") { NSApp.terminate(nil) }
    }
    private func show() {
        openWindow(id: "splitter")
        NSApp.activate()
    }
}
#endif
