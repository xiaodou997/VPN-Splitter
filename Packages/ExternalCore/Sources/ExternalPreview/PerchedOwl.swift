// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

/// The window and the icon exporter share this bird in the original 185 × 106 coordinates.
struct PerchedOwl: View {
    var awake: Bool

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 185, y: size.height / 106)
            var perch = Path()
            perch.move(to: .init(x: 4, y: 81))
            perch.addQuadCurve(to: .init(x: 107, y: 86), control: .init(x: 59, y: 74))
            perch.addQuadCurve(to: .init(x: 181, y: 73), control: .init(x: 155, y: 98))
            perch.move(to: .init(x: 140, y: 89.75))
            perch.addQuadCurve(to: .init(x: 155, y: 48), control: .init(x: 161, y: 75))
            perch.move(to: .init(x: 27, y: 79))
            perch.addQuadCurve(to: .init(x: 16, y: 55), control: .init(x: 30, y: 66))
            context.stroke(perch, with: .color(SplitStyle.action), style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round))
            for (x, y, angle) in [(155.0,61.0,-0.76), (155,69,-2.25), (25,65,-2.55), (27,73,-1.08)] {
                let leaf = Path { p in
                    p.move(to: .zero)
                    p.addQuadCurve(to: .init(x: 22, y: 0), control: .init(x: 12, y: -10))
                    p.addQuadCurve(to: .zero, control: .init(x: 11, y: 9))
                }
                context.fill(leaf.applying(CGAffineTransform(translationX: x, y: y).rotated(by: angle)),
                             with: .color(Color(splitHex: 0x8EAC84)))
            }
            if awake {
                Self.sparkle(&context, x: 41, y: 28)
                Self.sparkle(&context, x: 133, y: 17)
            }
            Self.drawBird(&context, awake: awake)
        }.frame(width: 124, height: 71).accessibilityHidden(true)
    }

    static func sparkle(_ context: inout GraphicsContext, x: CGFloat, y: CGFloat, radius: CGFloat = 7) {
        context.stroke(Path { p in
            p.move(to: .init(x: x - radius, y: y))
            p.addLine(to: .init(x: x + radius, y: y))
            p.move(to: .init(x: x, y: y - radius))
            p.addLine(to: .init(x: x, y: y + radius))
        }, with: .color(Color(splitHex: 0xE59841)), style: .init(lineWidth: 2.5, lineCap: .round))
    }

    static func drawBird(_ context: inout GraphicsContext, awake: Bool) {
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
        fill(Path { p in
            p.move(to: .init(x: 57, y: 37))
            p.addQuadCurve(to: .init(x: 55, y: 11), control: .init(x: 54, y: 29))
            p.addLine(to: .init(x: 74, y: 22))
            p.addQuadCurve(to: .init(x: 103, y: 22), control: .init(x: 91, y: 17))
            p.addLine(to: .init(x: 121, y: 11))
            p.addQuadCurve(to: .init(x: 119, y: 37), control: .init(x: 123, y: 23))
            p.addCurve(to: .init(x: 57, y: 37), control1: .init(x: 144, y: 99), control2: .init(x: 29, y: 95))
        }, 0x7C659E, outlined: true)
        // Keep the belly below the bridge of the eyes and tuck the wing behind the rim.
        fill(Path(ellipseIn: CGRect(x: 65, y: 43, width: 47, height: 38)), 0xE9DBEE)
        fill(Path { p in
            p.move(to: .init(x: 60, y: 47))
            p.addQuadCurve(to: .init(x: 48, y: 67), control: .init(x: 52, y: 59))
            p.addQuadCurve(to: .init(x: 67, y: 56), control: .init(x: 58, y: 70))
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
    }
}
#endif
