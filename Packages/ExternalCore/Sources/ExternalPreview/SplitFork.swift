// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

extension RulePath {
    var symbol: String { self == .vpn ? "shield" : "arrow.up.right" }
    var color: Color { self == .vpn ? SplitStyle.tint : SplitStyle.direct }
}

/// The fork is only an illustration of the offline rule test.
struct ForkLayout {
    let width: CGFloat
    let diameter: CGFloat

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
#endif
