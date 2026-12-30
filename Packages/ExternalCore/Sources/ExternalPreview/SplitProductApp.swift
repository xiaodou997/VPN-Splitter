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
        let preferences = SplitPreferences(), product = SplitProduct()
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
                .environment(\.locale, preferences.language.locale)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    healDegeneratedWindows()
                }
        }
        .defaultSize(width: 860, height: 752)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) { RuleFileCommands(product: product) }
            CommandGroup(after: .appInfo) {
                Button(L("复制版本信息") + " · " + ProductVersion.current.display) { _ = ProductVersion.current.copy() }
            }
            CommandMenu("VPN") { SplitCommands(product: product) }
            CommandMenu(L("规则")) { RuleCommands(product: product) }
            CommandGroup(replacing: .help) { HelpCommands(product: product) }
            CommandGroup(replacing: .appTermination) {
                Button(L("退出 VPN Splitter")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            }
        }
        MenuBarExtra(isInserted: $preferences.menuBar) {
            SplitMenu(product: product).preferredColorScheme(preferences.appearance.scheme)
                .environment(\.locale, preferences.language.locale)
        } label: { SplitMenuLabel(product: product).environment(\.locale, preferences.language.locale) }
            .menuBarExtraStyle(.window)
        Settings {
            SplitSettings(product: product, preferences: preferences).preferredColorScheme(preferences.appearance.scheme)
                .environment(\.locale, preferences.language.locale)
        }
    }
}

private struct SplitCommands: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        Picker(L("使用哪个 VPN"), selection: Binding(get: { product.source }, set: { product.look(at: $0) })) {
            ForEach(product.sources, id: \.self) { Text($0.name).tag($0) }
        }.pickerStyle(.inline)
        Divider()
        Button(L("开启")) { product.startFromControl() }
            .disabled(!product.switchable || product.position != .off || product.needsFile)
        Button(L("关闭")) { product.turn(.off) }.keyboardShortcut(".", modifiers: .command).disabled(product.position == .off)
        Divider()
        WindowCommand(L("连接与规则…"), .overview, product)
        if product.source != .app { WindowCommand(L("管理连接…"), .connections, product) }
    }
}

/// Menu actions and toolbar buttons enter the same window workflow, including
/// confirmation, revision checks and validation. Opening the window does not start a VPN.
private struct WindowCommand: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.openWindow) private var openWindow
    let title: String
    let request: SplitProduct.Request
    init(_ title: String, _ request: SplitProduct.Request, _ product: SplitProduct) {
        self.title = title; self.request = request; self.product = product
    }
    var body: some View {
        Button(title) {
            product.request = request
            openWindow(id: "splitter")
            NSApp.activate()
        }
    }
}

private struct RuleFileCommands: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        WindowCommand(L("添加配置文件…"), .connect(nil), product).disabled(product.sources.count < 2)
        Divider()
        WindowCommand(L("导入规则…"), .importRules, product).keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(!product.editable || product.needsFile)
        WindowCommand(L("导出当前规则…"), .exportRules, product).keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!product.editable || product.needsFile || product.rules.isEmpty)
    }
}

private struct RuleCommands: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        Group {
            WindowCommand(L("添加应用…"), .add(.application), product).keyboardShortcut("a", modifiers: [.command, .shift])
            WindowCommand(L("添加域名…"), .add(.site), product).keyboardShortcut("n")
            WindowCommand(L("添加 IP…"), .add(.address), product).keyboardShortcut("n", modifiers: [.command, .shift])
            WindowCommand(L("添加地区…"), .add(.region), product)
            Divider()
            WindowCommand(L("搜索规则"), .find, product).keyboardShortcut("f")
            WindowCommand(L("批量管理"), .batch, product).disabled(product.rules.isEmpty)
            WindowCommand(L("撤销规则修改"), .undoRule, product).keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!product.lists.canUndo(product.way, source: product.source))
            WindowCommand(L("管理方案…"), .plan, product).keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            WindowCommand(L("规则测试…"), .simulate, product).keyboardShortcut("t")
        }.disabled(!product.editable || product.needsFile)
        WindowCommand(L("查网站走哪条路…"), .question, product).keyboardShortcut("k")
    }
}

private struct HelpCommands: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        WindowCommand(L("VPN Splitter 帮助"), .help, product).keyboardShortcut("?", modifiers: .command)
        Button(L("复制版本信息")) { _ = ProductVersion.current.copy() }
    }
}

private struct SplitMenuLabel: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        Image(systemName: product.needsUser ? "exclamationmark.triangle" : product.current == nil ? "arrow.triangle.branch" : "arrow.triangle.branch.circle.fill")
            .accessibilityLabel(L("VPN Splitter，") + product.summary.title)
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
            let layout = ForkLayout.menu
            let running = summary.tone == .on
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title).font(.system(size: 18, weight: .bold)).lineLimit(2)
                    Text(product.source.name + " · " + product.planName).font(.callout)
                        .foregroundStyle(SplitStyle.muted).lineLimit(1).truncationMode(.middle)
                    if summary.tone == .busy { ProgressView().controlSize(.mini) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                ForkSwitch(product: product, layout: layout).frame(height: 60)
            }
            if !product.needsFile {
                let enabled = product.rules.filter(\.enabled)
                VStack(spacing: 0) {
                    HStack {
                        Text(L("已启用 \(enabled.count) 条规则")).font(.callout).foregroundStyle(SplitStyle.muted)
                        Spacer(minLength: 0)
                        ForkLabels(layout: layout, running: running)
                    }
                    ForEach(enabled.prefix(5)) { row in
                        HStack(spacing: 6) {
                            RuleBadge(rule: row, size: 22)
                            Text(row.displayTarget).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            layout.columns { path in
                                ZStack {
                                    if row.path(product.way) == path {
                                        ForkMark(path: path, size: layout.diameter, running: running)
                                    }
                                }
                            }
                        }.frame(height: 37).accessibilityElement(children: .combine)
                    }
                    HStack {
                        Text("其他所有连接").fontWeight(.semibold)
                        Spacer(minLength: 0)
                        layout.columns { path in
                            ZStack {
                                if product.way.fallback == path {
                                    ForkMark(path: path, size: layout.diameter, running: running, locked: product.source == .app)
                                        .accessibilityLabel(product.fallbackLabel)
                                }
                            }
                        }
                    }.frame(height: 39)
                }.background(alignment: .trailing) {
                    ForkLines(layout: layout, running: running).padding(.bottom, 19)
                }
            }
            Text(summary.detail).font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            Divider()
            VStack(spacing: 2) {
                if let notice = product.notice { SplitNotice(text: notice.text, warning: notice.warning).padding(.bottom, 6) }
                if summary.recovers { SplitRow(title: L("检查并清理"), symbol: "wrench.and.screwdriver") { product.power.recover() } }
                if product.power.state == .asking || product.tunnel.phase == .authorizing {
                    SplitRow(title: L("打开系统设置…"), symbol: "checkmark.shield") { product.split.openExtensionSettings() }
                }
                if product.sources.count > 1 { sources }
                SplitRow(title: L("查网站走哪条路"), symbol: "magnifyingglass") { product.request = .question; show() }
                if !product.needsFile { SplitRow(title: L("规则测试"), symbol: "flask") { product.request = .simulate; show() } }
                SplitRow(title: L("打开 VPN Splitter"), symbol: "macwindow") { show() }
                SplitRow(title: L("设置…"), symbol: "gearshape") { NSApp.activate(); openSettings() }
                SplitRow(title: L("退出"), symbol: "xmark.circle") { NSApp.terminate(nil) }
            }.padding(.top, 4)
        }.padding(16).frame(width: 352).background(SplitStyle.paper).tint(SplitStyle.tint)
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
