// SPDX-License-Identifier: MIT
import SwiftUI

/// Square companion to the window's wide illustration. macOS supplies the outer mask.
struct OwlIcon: View {
    let pixels: Int

    private var tiny: Bool { pixels <= 16 }
    private var compact: Bool { pixels <= 32 }

    var body: some View {
        ZStack {
            LinearGradient(colors: [0xA9D4FF, 0xE2EBFF, 0xD6C3FF].map { Color(splitHex: $0) },
                           startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                // Focus on the bird at (88.5, 49) without stretching the 185 × 106 scene.
                let scale = size.width / (tiny ? 94 : compact ? 100 : 108)
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -88.5, y: -49)
                if !compact {
                    PerchedOwl.sparkle(&context, x: 45, y: 33, radius: 4)
                    PerchedOwl.sparkle(&context, x: 131, y: 21, radius: 4.8)
                }
                perch(&context)
                context.drawLayer { layer in
                    if !compact {
                        layer.addFilter(.shadow(color: Color(splitHex: 0x392851).opacity(0.22), radius: 3, y: 3))
                    }
                    layer.drawLayer { PerchedOwl.drawBird(&$0, awake: true) }
                }
            }
        }
    }

    private func perch(_ context: inout GraphicsContext) {
        var branch = Path()
        branch.move(to: .init(x: 25, y: 86))
        branch.addCurve(to: .init(x: 150, y: 76), control1: .init(x: 69, y: 66), control2: .init(x: 107, y: 97))
        context.stroke(branch, with: .color(Color(splitHex: 0x493955)),
                       style: .init(lineWidth: compact ? 4 : 3.1, lineCap: .round))
        guard !tiny else { return }
        let leaf = Path { p in
            p.move(to: .zero)
            p.addQuadCurve(to: .init(x: 16, y: 0), control: .init(x: 7, y: -9))
            p.addQuadCurve(to: .zero, control: .init(x: 9, y: 9))
        }
        context.fill(leaf.applying(CGAffineTransform(translationX: 54, y: 78.5)
            .rotated(by: -2.60).scaledBy(x: 0.9, y: 0.9)), with: .color(Color(splitHex: 0x398FF1)))
        context.fill(leaf.applying(CGAffineTransform(translationX: 119, y: 83.5)
            .rotated(by: -0.78)), with: .color(Color(splitHex: 0xF88D4C)))
    }
}
