// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

enum SplitStyle {
    static let tint = Color.indigo
    static let background = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.115, alpha: 1)
            : NSColor(srgbRed: 0.965, green: 0.966, blue: 0.981, alpha: 1)
    })
    static let paper = Color(nsColor: .controlBackgroundColor)
    static let separator = Color(nsColor: .separatorColor).opacity(0.6)
}

struct SplitPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0, content: content)
            .background(SplitStyle.paper, in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(SplitStyle.separator, lineWidth: 0.6))
    }
}

struct SplitIcon: View {
    let symbol: String
    var color: Color = SplitStyle.tint
    var body: some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .medium))
            .foregroundStyle(color).frame(width: 34, height: 34)
            .background(color.opacity(0.11), in: .rect(cornerRadius: 10))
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
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(warning ? .orange : SplitStyle.tint)
        }
        .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background((warning ? Color.orange : SplitStyle.tint).opacity(0.09), in: .rect(cornerRadius: 11))
    }
}

/// Static vector artwork. No network resources, timers or per-frame animation.
struct SplitLandscape: View {
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let night = scheme == .dark
        let ink = active ? Color.teal : Color.indigo
        Canvas { context, size in
            let w = size.width, h = size.height
            let sky = Path(CGRect(origin: .zero, size: size))
            context.fill(sky, with: .linearGradient(.init(colors: night
                ? [Color(red: 0.09, green: 0.10, blue: 0.21), ink.opacity(0.5)]
                : [ink.opacity(0.10), Color(red: 1, green: 0.87, blue: 0.75)]),
                startPoint: .zero, endPoint: .init(x: w * 0.2, y: h)))
            context.fill(Path(ellipseIn: .init(x: w * 0.67, y: h * 0.31, width: 49, height: 49)),
                         with: .color(.white.opacity(night ? 0.63 : 0.90)))
            let hills: [[CGFloat]] = [
                [0.43, 0.40, 0.54, 0.49, 0.64, 0.51, 0.57, 0.47, 0.39],
                [0.48, 0.57, 0.53, 0.67, 0.73, 0.65, 0.63, 0.57, 0.53],
                [0.57, 0.60, 0.69, 0.73, 0.82, 0.76, 0.68, 0.69, 0.59],
                [0.69, 0.75, 0.76, 0.86, 0.94, 0.87, 0.83, 0.76, 0.72],
                [0.77, 0.80, 0.89, 0.94, 1.04, 0.98, 0.93, 0.87, 0.77]
            ]
            for (layer, points) in hills.enumerated() {
                var hill = Path()
                hill.move(to: .init(x: 0, y: h * points[0]))
                for i in 1..<points.count {
                    let x = w * CGFloat(i) / 8
                    hill.addCurve(to: .init(x: x, y: h * points[i]),
                                  control1: .init(x: x - w / 14, y: h * points[i - 1]),
                                  control2: .init(x: x - w / 18, y: h * points[i]))
                }
                hill.addLine(to: .init(x: w, y: h))
                hill.addLine(to: .init(x: 0, y: h))
                hill.closeSubpath()
                context.fill(hill, with: .color(ink.opacity(0.21 + Double(layer) * 0.085)))
                context.fill(hill, with: .color(Color(red: 0.055, green: 0.08, blue: 0.21)
                    .opacity(Double(layer) * (night ? 0.17 : 0.105))))
            }
            let origin = CGPoint(x: w * 0.5, y: h)
            for (x, y) in [(0.16, 0.58), (0.84, 0.64)] {
                let end = CGPoint(x: w * x, y: h * y)
                var route = Path()
                route.move(to: origin)
                route.addCurve(to: end, control1: .init(x: origin.x, y: h * 0.68),
                               control2: .init(x: end.x, y: end.y + 57))
                context.stroke(route, with: .color(.white.opacity(0.84)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3, 5]))
                context.fill(Path(ellipseIn: .init(x: end.x - 5, y: end.y - 5, width: 10, height: 10)), with: .color(.white))
                context.fill(Path(ellipseIn: .init(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(ink))
            }
        }.accessibilityHidden(true)
    }
}
#endif
#if os(macOS)
extension Notification.Name {
    static let splitFocusTarget = Self("VPNSplitter.FocusTarget")
}
#endif
