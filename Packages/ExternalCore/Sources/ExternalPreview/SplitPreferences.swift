// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import ExternalCore
import SwiftUI

enum SplitAppearance: String, CaseIterable {
    case light = "浅色", dark = "深色", system = "跟随系统"
    var scheme: ColorScheme? {
        switch self { case .light: .light; case .dark: .dark; case .system: nil }
    }
}

@MainActor
final class SplitPreferences: ObservableObject {
    private let store: UserDefaults
    @Published var language: SplitLanguage {
        didSet {
            store.set(language.rawValue, forKey: "splitLanguage")
            language.apply()
        }
    }
    @Published var appearance: SplitAppearance { didSet { store.set(appearance.rawValue, forKey: "splitAppearance") } }
    @Published private var menuBarVisible: Bool
    var menuBar: Bool {
        get { menuBarVisible }
        set {
            // MenuBarExtra can echo isInserted while updating the scene. A didSet
            // guard is too late because @Published already invalidated the scene.
            guard newValue != menuBarVisible else { return }
            menuBarVisible = newValue
            store.set(newValue, forKey: "splitMenuBar")
        }
    }
    @Published var remind: Bool { didSet { store.set(remind, forKey: "splitQuitReminder") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        language = store.string(forKey: "splitLanguage").flatMap(SplitLanguage.init(rawValue:)) ?? .chinese
        appearance = store.string(forKey: "splitAppearance").flatMap(SplitAppearance.init(rawValue:)) ?? .system
        menuBarVisible = store.object(forKey: "splitMenuBar") as? Bool ?? true
        remind = store.object(forKey: "splitQuitReminder") as? Bool ?? true
        language.apply()
    }

    /// `connected` when the VPN itself ends with the app, not only what goes around it.
    func confirmQuit(connected: Bool) -> Bool {
        guard remind else { return true }
        let alert = NSAlert()
        alert.messageText = connected ? L("退出并断开 VPN？") : L("退出并关闭分流？")
        alert.informativeText = connected ? L("VPN 会一起断开，网络恢复为直接连接。") : L("清单里的应用和网站会重新走原来的 VPN。")
        alert.addButton(withTitle: L("退出"))
        alert.addButton(withTitle: L("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Sleep of a display can leave a window almost without a size, or where no screen is. After
/// waking up it gets its usual size again. The panel of the menu bar is not such a window.
@MainActor
func healDegeneratedWindows() {
    for window in NSApplication.shared.windows where window.styleMask.contains(.titled) && window.canBecomeMain {
        let frame = window.frame
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
        if frame.width < 400 || frame.height < 300 || !onScreen {
            window.setFrame(NSRect(x: 100, y: 100, width: 860, height: 752), display: true)
        }
    }
}
#endif
