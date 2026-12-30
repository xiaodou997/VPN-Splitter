// SPDX-License-Identifier: MIT
#if os(macOS)
import AppKit
import ExternalCore
import SwiftUI

/// Read the running bundle, even if a newer build has already replaced it on disk.
struct ProductVersion: Equatable {
    let version: String?
    let build: String?
    static let current: Self = {
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app" else { return Self(info: [:]) }
        return Self(info: bundle.infoDictionary ?? [:])
    }()

    init(info: [String: Any]) {
        func value(_ key: String) -> String? {
            guard let raw = info[key] as? String, !raw.isEmpty, raw.utf8.count <= 64,
                  raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter || ".+-".contains($0)) })
            else { return nil }
            return raw
        }
        version = value("CFBundleShortVersionString")
        build = value("CFBundleVersion")
    }

    var display: String {
        switch (version, build) {
        case let (v?, b?): "v\(v) (\(b))"
        case let (v?, nil): "v\(v)"
        case let (nil, b?): b
        default: L("开发版")
        }
    }
    var report: String { "VPN Splitter " + display }

    @MainActor @discardableResult
    func copy(to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        return board.setString(report, forType: .string)
    }
}

struct VersionButton: View {
    var version = ProductVersion.current
    @State private var copied = false
    var body: some View {
        Button {
            copied = version.copy()
        } label: {
            HStack(spacing: 6) {
                Text(version.display).monospacedDigit()
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 14)
            }
        }.buttonStyle(.plain).help(copied ? L("已复制版本信息") : L("复制版本信息"))
            .accessibilityLabel(L("复制版本信息") + " " + version.report)
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
            }
    }
}

/// Keep saved application names and signatures independent of the display language.
extension RuleApplication {
    var label: String {
        if identifier == "com.anthropic.claude-code", name == "Claude Code（命令行）" {
            return L("Claude Code（命令行）")
        }
        if identifier.hasPrefix("com.apple."), name.hasSuffix("（命令行）") {
            return String(name.dropLast("（命令行）".count)) + L("（命令行）")
        }
        return name
    }
}

/// SwiftUI localizes literal view titles itself. Use the same table for model strings
/// and AppKit commands. Never turn user-provided text into a localization key.
func L(_ value: String.LocalizationValue) -> String {
    let language = SplitLanguage.current
    return String(localized: value, bundle: language.bundle, locale: language.locale)
}
#endif
