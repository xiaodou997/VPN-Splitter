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

/// The perched owl uses the original design's 185 × 106 drawing coordinates.
struct PerchedOwl: View {
    var awake: Bool
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 185, y: size.height / 106)
            let ink = Color(splitHex: 0x493955)
            func stroke(_ line: Path, _ color: Color, width: CGFloat = 2.5) {
                context.stroke(line, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func fill(_ path: Path, _ color: Int, outlined: Bool = false) {
                context.fill(path, with: .color(Color(splitHex: color)))
                if outlined { stroke(path, ink) }
            }
            func ellipse(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Int, outlined: Bool = false) {
                fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)), color, outlined: outlined)
            }
            var perch = Path()
            perch.move(to: .init(x: 4, y: 81))
            perch.addQuadCurve(to: .init(x: 107, y: 86), control: .init(x: 59, y: 74))
            perch.addQuadCurve(to: .init(x: 181, y: 73), control: .init(x: 155, y: 98))
            perch.move(to: .init(x: 140, y: 87))
            perch.addQuadCurve(to: .init(x: 155, y: 48), control: .init(x: 161, y: 75))
            perch.move(to: .init(x: 27, y: 79))
            perch.addQuadCurve(to: .init(x: 16, y: 55), control: .init(x: 30, y: 66))
            stroke(perch, SplitStyle.action, width: 3)
            for (x, y, angle) in [(155.0,61.0,-0.76), (155,69,-2.25), (25,65,-2.55), (27,73,-1.08)] {
                let leaf = Path { p in
                    p.move(to: .zero)
                    p.addQuadCurve(to: .init(x: 22, y: 0), control: .init(x: 12, y: -10))
                    p.addQuadCurve(to: .zero, control: .init(x: 11, y: 9))
                }
                fill(leaf.applying(CGAffineTransform(translationX: x, y: y).rotated(by: angle)), 0x8EAC84)
            }
            if awake {
                for (x,y) in [(41.0,28.0),(133,17)] {
                    stroke(Path { p in
                        p.move(to: .init(x: x-7, y: y)); p.addLine(to: .init(x: x+7, y: y))
                        p.move(to: .init(x: x, y: y-7)); p.addLine(to: .init(x: x, y: y+7))
                    }, Color(splitHex: 0xE59841))
                }
            }
            fill(Path { p in
                p.move(to: .init(x: 57, y: 37))
                p.addQuadCurve(to: .init(x: 55, y: 11), control: .init(x: 54, y: 29))
                p.addLine(to: .init(x: 74, y: 22))
                p.addQuadCurve(to: .init(x: 103, y: 22), control: .init(x: 91, y: 17))
                p.addLine(to: .init(x: 121, y: 11))
                p.addQuadCurve(to: .init(x: 119, y: 37), control: .init(x: 123, y: 23))
                p.addCurve(to: .init(x: 57, y: 37), control1: .init(x: 144, y: 99), control2: .init(x: 29, y: 95))
            }, 0x7C659E, outlined: true)
            fill(Path(ellipseIn: CGRect(x: 65, y: 34, width: 47, height: 47)), 0xE9DBEE)
            fill(Path { p in
                p.move(to: .init(x: 58, y: 48))
                p.addQuadCurve(to: .init(x: 48, y: 67), control: .init(x: 52, y: 59))
                p.addQuadCurve(to: .init(x: 67, y: 59), control: .init(x: 58, y: 70))
                p.move(to: .init(x: 115, y: 46))
                p.addQuadCurve(to: .init(x: 129, y: 49), control: .init(x: 119, y: 53))
                p.addQuadCurve(to: .init(x: 109, y: 62), control: .init(x: 126, y: 66))
            }, 0x706193, outlined: true)
            for x: CGFloat in [74,104] {
                ellipse(x, 43, 15, 0xFFF9E8, outlined: true)
                if awake {
                    ellipse(x-3, 44, 7, 0x32283E)
                    ellipse(x-5, 42, 2.2, 0xFFFFFF)
                } else {
                    stroke(Path { p in
                        p.move(to: .init(x: x-8, y: 44))
                        p.addQuadCurve(to: .init(x: x+8, y: 44), control: .init(x: x, y: 54))
                    }, ink, width: 3)
                }
            }
            fill(Path { p in
                p.addLines([.init(x: 84, y: 53), .init(x: 89, y: 60), .init(x: 94, y: 53), .init(x: 89, y: 50)])
                p.closeSubpath()
            }, 0xF3A038, outlined: true)
            for x: CGFloat in [73,79,96,102] {
                let y = x < 90 ? 78.0 : 81.0
                stroke(Path { $0.addLines([.init(x: x, y: y), .init(x: x, y: y+6)]) }, Color(splitHex: 0xE39A42), width: 4)
            }
        }.frame(width: 124, height: 71).accessibilityHidden(true)
    }
}
#endif
