// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

extension Color {
    init(splitHex value: Int) {
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255,
                  green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

enum SplitStyle {
    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let v = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let tint = adaptive(0x1E64B3, 0x89C3FF)
    static let direct = adaptive(0xBE571C, 0xFFAD77)
    static let action = adaptive(0x24334E, 0xE5EDFF)
    static let contrast = adaptive(0xFFFFFF, 0x162036)
    static let background = adaptive(0xF7F9FC, 0x161B23)
    static let paper = adaptive(0xFFFFFF, 0x191D25)
    static let ink = adaptive(0x1C2536, 0xEDF2F9)
    static let muted = adaptive(0x606D80, 0xB1BECE)
    static let separator = adaptive(0xE3E7EF, 0x363D49)
    static let wash = adaptive(0xEDF2FA, 0x293344)
    static let groove = adaptive(0xE9ECF2, 0x121821)
    static let amber = adaptive(0x995413, 0xFFCA84)
    static let mint = adaptive(0x0B8261, 0x69DFB6)
    static let idle = adaptive(0xC3CBD5, 0x566174)
    static let network = adaptive(0x7268B0, 0xB5A8FC)
    static let policyTrack = adaptive(0xF0F3F7, 0x30343B)
    static let directFill = adaptive(0xFFEBD5, 0x53391E)
    static let vpnFill = adaptive(0xDEEDFF, 0x203D62)
    static let offFill = adaptive(0xDFE4EB, 0x515964)
}

struct SplitPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0, content: content)
            .background(SplitStyle.paper, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(SplitStyle.separator))
    }
}

struct SplitLine: View {
    var body: some View { SplitStyle.separator.frame(height: 1) }
}

struct SplitIcon: View {
    let symbol: String
    var color: Color = SplitStyle.tint
    var size: CGFloat = 39
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(color).frame(width: size, height: size)
            .background(color.opacity(0.11), in: .rect(cornerRadius: size * 0.30))
            .accessibilityHidden(true)
    }
}

struct SplitNotice: View {
    let text: String
    var warning = false
    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: warning ? "exclamationmark.triangle" : "info.circle")
        }
        .font(.system(size: 13)).lineSpacing(3)
        .foregroundStyle(warning ? SplitStyle.amber : SplitStyle.tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background((warning ? Color.orange : SplitStyle.tint).opacity(0.09), in: .rect(cornerRadius: 12))
    }
}

/// The native switch becomes neutral gray in a background window. Keep the
/// selected state legible when the user is comparing two windows.
struct SplitSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label
                Capsule().fill(configuration.isOn ? SplitStyle.action : SplitStyle.muted.opacity(0.30))
                    .frame(width: 40, height: 24)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(SplitStyle.contrast).frame(width: 20, height: 20)
                            .shadow(color: .black.opacity(0.15), radius: 1, y: 1).padding(2)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isOn)
            }.contentShape(.rect)
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.65)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
    }
}

struct DialogActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.85)
            .foregroundStyle(primary ? SplitStyle.contrast : SplitStyle.ink)
            .frame(width: 116, height: 36)
            .background(primary ? SplitStyle.action : SplitStyle.wash, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.78 : 1)
    }
}

struct SplitPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .foregroundStyle(SplitStyle.contrast).padding(.horizontal, 14).frame(minHeight: 36)
            .background(SplitStyle.action, in: .rect(cornerRadius: 10))
            .shadow(color: SplitStyle.action.opacity(0.16), radius: 3, y: 2)
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.82 : 1)
    }
}

/// For a second action next to a text field.
struct SplitQuietStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold)).foregroundStyle(SplitStyle.tint)
            .padding(.horizontal, 14).frame(height: 34).background(SplitStyle.tint.opacity(configuration.isPressed ? 0.2 : 0.12), in: .rect(cornerRadius: 10))
            .opacity(enabled ? 1 : 0.55)
    }
}

struct SplitMascot: View {
    let size: CGFloat
    var body: some View {
        Group {
            if let image = NSImage(named: "mascot-owl") ?? NSImage(named: "BrandMascot") {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "arrow.triangle.branch").font(.system(size: size * 0.62))
                    .foregroundStyle(SplitStyle.action)
            }
        }.frame(width: size, height: size).background(.white).clipShape(.circle).accessibilityHidden(true)
    }
}

struct SplitHeading: View {
    let symbol: String
    let title: String
    var body: some View {
        HStack(spacing: 13) {
            SplitIcon(symbol: symbol)
            Text(title).font(.system(size: 22, weight: .bold))
            Spacer()
        }
    }
}

struct SplitFact: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(SplitStyle.muted)
            Spacer(minLength: 15)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.padding(12)
    }
}
#endif
