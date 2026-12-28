// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import SwiftUI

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

/// The signed product, and the development preview without the rights to change anything.
/// macOS opens no window when it starts the app as a login item; the menu bar shows the state.
@main
struct SplitProductApp: App {
    @NSApplicationDelegateAdaptor(SplitProductDelegate.self) private var delegate
    /// Not observed here: only the views that show it follow it, not the whole scene.
    private let product: SplitProduct
    @StateObject private var preferences: SplitPreferences

    init() {
        let product = SplitProduct(), preferences = SplitPreferences()
        self.product = product
        _preferences = StateObject(wrappedValue: preferences)
        SplitProductDelegate.opened = { product.resume() }
        SplitProductDelegate.quits = { endsSession in
            product.mayQuit(endsSession: endsSession, ask: { preferences.confirmQuit(connected: product.tunnel.locked) }, go: {
                if endsSession { NSApplication.shared.reply(toApplicationShouldTerminate: true) } else { NSApplication.shared.terminate(nil) }
            })
        }
    }

    var body: some Scene {
        Window("VPN Splitter", id: "splitter") {
            SplitHome(product: product)
                .preferredColorScheme(preferences.appearance.scheme)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    healDegeneratedWindows()
                }
        }
        .defaultSize(width: 860, height: 752)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("VPN") { SplitCommands(product: product) }
            CommandGroup(replacing: .appTermination) {
                Button("退出 VPN Splitter") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            }
        }
        MenuBarExtra(isInserted: $preferences.menuBar) {
            SplitMenu(product: product).preferredColorScheme(preferences.appearance.scheme)
        } label: { SplitMenuLabel(product: product) }
            .menuBarExtraStyle(.window)
        Settings {
            SplitSettings(product: product, preferences: preferences).preferredColorScheme(preferences.appearance.scheme)
        }
    }
}

private struct SplitCommands: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("开启") { product.startFromControl() }
            .disabled(!product.switchable || product.position != .off || product.needsFile)
        Button("关闭") { product.turn(.off) }.keyboardShortcut(".", modifiers: .command).disabled(product.position == .off)
        Divider()
        Button("添加应用…") { ask(.add(.application)) }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(!changeable)
        // Preserve both shortcuts. Both open the same mixed domain/IP editor.
        Button("添加域名…") { ask(.add(.site)) }.keyboardShortcut("n", modifiers: .command).disabled(!changeable)
        Button("添加 IP…") { ask(.add(.address)) }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!changeable)
        Button("添加地区…") { ask(.add(.region)) }.disabled(!changeable)
        Divider()
        Button("规则试算…") { ask(.simulate) }.keyboardShortcut("t", modifiers: .command)
        Button("查网站走哪条路…") { ask(.question) }.keyboardShortcut("k", modifiers: .command)
        Button("帮助") { ask(.help) }
    }
    private var changeable: Bool { product.editable && !product.needsFile }
    private func ask(_ request: SplitProduct.Request) {
        product.request = request
        openWindow(id: "splitter")
    }
}

private struct SplitMenuLabel: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        Image(systemName: product.needsUser ? "exclamationmark.triangle" : product.current == nil ? "arrow.triangle.branch" : "arrow.triangle.branch.circle.fill")
            .accessibilityLabel("VPN Splitter，" + product.summary.title)
    }
}

/// The small panel in the menu bar: the state, the switch and the ways into the window.
struct SplitMenu: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let summary = product.headline
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                SplitLandscape(on: summary.tone != .off, shore: 104, small: true).equatable()
                VStack(spacing: 3) {
                    HStack(spacing: 8) {
                        Text(summary.title).font(.system(size: 20, weight: .bold))
                        if summary.tone == .busy { ProgressView().controlSize(.mini) }
                    }
                    Text(summary.detail).font(.system(size: 13, weight: .medium)).foregroundStyle(SplitStyle.skyMuted).multilineTextAlignment(.center).lineLimit(2)
                }.foregroundStyle(SplitStyle.sky).padding(.horizontal, 20).padding(.top, 19).accessibilityElement(children: .combine)
            }.frame(height: 138)
            SplitModeSwitch(product: product, small: true).padding(.top, -26)
            VStack(spacing: 2) {
                if let notice = product.notice { SplitNotice(text: notice.text, warning: notice.warning).padding(.bottom, 6) }
                if summary.recovers { SplitRow(title: "检查并清理", symbol: "wrench.and.screwdriver") { product.power.recover() } }
                if product.power.state == .asking || product.tunnel.phase == .authorizing {
                    SplitRow(title: "打开系统设置…", symbol: "checkmark.shield") { product.split.openExtensionSettings() }
                }
                if product.sources.count > 1 { sources }
                SplitRow(title: "查网站走哪条路", symbol: "magnifyingglass") { product.request = .question; show() }
                if !product.needsFile { SplitRow(title: "规则试算", symbol: "arrow.triangle.branch") { product.request = .simulate; show() } }
                SplitRow(title: "打开 VPN Splitter", symbol: "macwindow") { show() }
                SplitRow(title: "设置…", symbol: "gearshape") { NSApp.activate(); openSettings() }
                SplitRow(title: "退出", symbol: "xmark.circle") { NSApp.terminate(nil) }
            }.padding(10).padding(.top, 4)
        }.frame(width: 352).background(SplitStyle.background).tint(SplitStyle.tint)
    }
    private var sources: some View {
        HStack(spacing: 11) {
            Image(systemName: "shield").font(.system(size: 14)).frame(width: 20)
            Text("使用的 VPN")
            Spacer()
            Picker("使用的 VPN", selection: Binding(get: { product.source }, set: { product.look(at: $0) })) {
                ForEach(product.sources, id: \.self) { Text($0.name).tag($0) }
            }.labelsHidden().fixedSize()
        }.font(.system(size: 13.5)).padding(.horizontal, 10).frame(height: 34)
    }
    private func show() {
        openWindow(id: "splitter")
        NSApp.activate()
    }
}
#else
@main
struct ExternalUnsupportedPlatform {
    static func main() { print("VPN Splitter needs macOS 26 or later.") }
}
#endif
