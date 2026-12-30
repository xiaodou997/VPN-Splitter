// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

extension RulePath {
    var symbol: String { self == .vpn ? "shield" : "arrow.up.right" }
    var color: Color { self == .vpn ? SplitStyle.tint : SplitStyle.direct }
    var lineColor: Color { self == .vpn ? SplitStyle.vpnLine : SplitStyle.directLine }
}

/// Shared coordinates keep the split, labels, scrolling nodes and fixed last row aligned.
struct ForkLayout {
    static let margin: CGFloat = 30
    static let gap: CGFloat = 12
    static func table(contentWidth: CGFloat) -> Self {
        // Preserve room for names in the smallest window. Wider tables give the
        // trailing controls some space without pulling the routes to the edge.
        Self(width: 176, diameter: 31, trailing: min(310, max(228, floor(contentWidth * 0.33))))
    }
    static let menu = Self(width: 120, diameter: 25)
    let width: CGFloat
    let diameter: CGFloat
    private(set) var trailing: CGFloat = 0
    var inset: CGFloat { trailing + Self.gap }

    func x(_ path: RulePath) -> CGFloat { width * (path == .vpn ? 0.25 : 0.75) }

    func branch(_ path: RulePath, height: CGFloat) -> Path {
        Path { p in
            p.move(to: CGPoint(x: width / 2, y: 0))
            p.addCurve(to: CGPoint(x: x(path), y: height),
                       control1: CGPoint(x: width / 2, y: height * 0.6),
                       control2: CGPoint(x: x(path), y: height * 0.4))
        }
    }

    func columns<Content: View>(@ViewBuilder _ content: (RulePath) -> Content) -> some View {
        HStack(spacing: 0) {
            content(.vpn).frame(width: width / 2)
            content(.direct).frame(width: width / 2)
        }
    }
}

struct ForkLines: View {
    let layout: ForkLayout
    var branch = false
    let running: Bool
    var highlight: RulePath?

    var body: some View {
        Canvas { context, size in
            for path in RulePath.allCases {
                let x = layout.x(path)
                let line = branch ? layout.branch(path, height: size.height) : Path { p in
                    p.move(to: .init(x: x, y: 0))
                    p.addLine(to: .init(x: x, y: size.height))
                }
                let lit = running && (highlight == nil || highlight == path)
                context.stroke(line, with: .color(lit ? path.lineColor : SplitStyle.idle),
                               style: StrokeStyle(lineWidth: layout.width > 150 ? 3 : 2, lineCap: .round))
            }
        }.frame(width: layout.width).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct ForkLabels: View {
    let layout: ForkLayout
    let running: Bool
    var body: some View {
        layout.columns { path in
            HStack(spacing: 5) {
                if layout.width > 150 { Image(systemName: path.symbol) }
                Text(path.name)
            }.font(.system(size: layout.width > 150 ? 14 : 12, weight: .semibold))
                .foregroundStyle(running ? path.color : SplitStyle.muted)
                .frame(height: 29).background(SplitStyle.paper)
        }
    }
}

struct ForkMark: View {
    let path: RulePath
    var size: CGFloat = 31
    var enabled = true
    var running = true
    var locked = false
    var body: some View {
        let tint = enabled && running ? path.color : SplitStyle.muted
        Image(systemName: locked ? "lock" : path.symbol)
            .font(.system(size: size * 0.49, weight: .semibold))
            .foregroundStyle(enabled ? SplitStyle.contrast : tint)
            .frame(width: size, height: size)
            .background(enabled ? tint : SplitStyle.paper, in: .circle)
            .overlay(Circle().strokeBorder(tint, lineWidth: enabled ? 0 : 1.7))
            .background(Circle().fill(SplitStyle.paper).padding(-3))
            .accessibilityLabel(path.name)
    }
}
#endif
