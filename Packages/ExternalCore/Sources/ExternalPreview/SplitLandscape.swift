// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

/// The valley behind the state: a sunset in light mode, a night in dark mode. While nothing is
/// on, the sun has gone down and the colors are paler. Coordinates use a grid 330 wide, with
/// the shore of the lake at 201.
struct SplitLandscape: View, Equatable {
    let on: Bool
    /// Where the lake begins, from the top.
    let shore: CGFloat
    /// Without the details that a small picture has no room for.
    var small = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: Self, b: Self) -> Bool { a.on == b.on && a.shore == b.shore && a.small == b.small }

    private struct Palette {
        let top, mid, glow, light, peak, mauve, ridge, far, hill, wood, pine, deep: Color
        init(night: Bool) {
            let values = (night
                ? [0x25225D, 0x433A86, 0x965FA9, 0xF9A495, 0xAF81C3, 0x8964AC, 0x654D9D, 0x504691, 0x394089, 0x292C66, 0x1D1F53, 0x121332]
                : [0xB4B3FB, 0xDAD3FF, 0xFFD9D2, 0xFFF3CC, 0xE6BAD7, 0xC398D6, 0x9A81D5, 0x8068C2, 0x6956B3, 0x50409B, 0x382E81, 0x292262])
                .map { Color(splitHex: $0) }
            (top, mid, glow, light) = (values[0], values[1], values[2], values[3])
            (peak, mauve, ridge, far) = (values[4], values[5], values[6], values[7])
            (hill, wood, pine, deep) = (values[8], values[9], values[10], values[11])
        }
    }
    /// Wider windows show more of the valley, not taller mountains.
    private struct Grid {
        let x, y, tree: CGFloat
        let shore: CGFloat
        init(_ width: CGFloat, _ shore: CGFloat) {
            x = width / 330; y = min(x, 2.9) * 0.44; tree = min(x, 2.9) * 0.62; self.shore = shore
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x * self.x, y: shore + (y - 201) * self.y) }
    }

    var body: some View {
        let night = scheme == .dark, colors = Palette(night: night)
        GeometryReader { geo in
            let grid = Grid(geo.size.width, shore), size = min(geo.size.width, 1000)
            ZStack {
                Canvas { context, area in sky(&context, area, colors, night: night) }
                Circle().fill(RadialGradient(colors: [colors.light, colors.glow.opacity(0)], center: .center, startRadius: 0, endRadius: size * 0.23))
                    .overlay { Circle().fill(Color(splitHex: 0xFFFBE9)).frame(width: size * 0.088, height: size * 0.088) }
                    .frame(width: size * 0.46, height: size * 0.46)
                    .position(x: 235 * grid.x, y: shore - (on ? small ? 40 : 67.5 : 14) * grid.y)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: on)
                Canvas { context, area in valley(&context, area, grid, colors) }
            }.saturation(on ? 1 : 0.62).animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: on)
        }.clipped().accessibilityHidden(true)
    }

    private struct Random {
        var seed = 31
        mutating func next() -> CGFloat {
            seed = seed * 16807 % 2147483647
            return CGFloat(seed) / 2147483647
        }
    }

    /// The end of a gradient that is this much further along at the right edge than at the
    /// left one, however wide the window is.
    private func slope(_ size: CGSize, _ lean: CGFloat, from top: CGFloat = 0) -> CGPoint {
        let x = lean / max(size.width, 1), y = 1 / max(size.height, 1), length = (x * x + y * y) / (1 + lean * lean)
        return .init(x: x / length, y: top + y / length)
    }

    private func sky(_ context: inout GraphicsContext, _ size: CGSize, _ colors: Palette, night: Bool) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(.init(stops: [
            .init(color: colors.top, location: 0), .init(color: colors.mid, location: 0.38),
            .init(color: colors.glow, location: 0.62), .init(color: colors.light, location: 0.8)
        ]), startPoint: .zero, endPoint: slope(size, 0.12)))
        guard !small else { return }
        var random = Random()
        for _ in 0..<(night ? 96 : 16) {
            let x = random.next() * size.width, y = random.next() * shore * 0.62, radius = 0.4 + random.next()
            // Never behind words or buttons.
            guard !(x < 140 && y < 48), !(abs(x - size.width / 2) < 215 && y < 150), !(x > size.width - 120 && y < 56) else { continue }
            context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(0.8)))
        }
        var birds = Path()
        for (x, y, scale) in [(134.0, 116.0, 1.0), (167, 102, 0.9)] {
            birds.move(to: .init(x: x, y: y))
            birds.addQuadCurve(to: .init(x: x + 10 * scale, y: y + 5), control: .init(x: x + 7 * scale, y: y))
            birds.addQuadCurve(to: .init(x: x + 21 * scale, y: y - 2), control: .init(x: x + 13 * scale, y: y - 1))
        }
        context.stroke(birds, with: .color(colors.wood), style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
    }

    private func valley(_ context: inout GraphicsContext, _ size: CGSize, _ grid: Grid, _ colors: Palette) {
        func polygon(_ points: [CGFloat], _ color: Color) {
            var path = Path()
            path.addLines(stride(from: 0, to: points.count, by: 2).map { grid.point(points[$0], points[$0 + 1]) })
            path.closeSubpath()
            context.fill(path, with: .color(color))
        }
        var random = Random()
        for _ in 0..<48 { _ = random.next() }
        let pine: [CGFloat] = [0, -40, -4, -28, -2, -29, -6, -21, -3, -22, -8, -13, -4, -15, -10, 0, 9, 0, 4, -14, 8, -13, 3, -22, 6, -21, 2, -29, 4, -28]
        func forest(_ start: CGFloat, _ end: CGFloat, _ y1: CGFloat, _ y2: CGFloat, _ height: CGFloat, _ count: Int, _ color: Color) {
            var trees = Path()
            for i in 0..<count {
                let t = CGFloat(i) / CGFloat(count), foot = grid.point(start + (end - start) * t, y1 + (y2 - y1) * t)
                let scale = height * (random.next() * 0.82 + 0.28) * (1.25 - t) / 40 * grid.tree
                trees.addLines(stride(from: 0, to: pine.count, by: 2).map {
                    CGPoint(x: foot.x + pine[$0] * scale, y: foot.y + 2 + pine[$0 + 1] * scale)
                })
                trees.closeSubpath()
            }
            context.fill(trees, with: .color(color))
        }
        polygon([0,122,27,139,47,133,73,156,91,152,107,158,139,141,155,149,164,146,187,158,222,151,233,157,268,136,287,145,330,117,330,210,0,210], colors.peak)
        polygon([0,109,23,123,34,121,54,136,65,131,89,152,101,149,128,165,145,156,153,160,174,152,189,164,207,171,240,160,284,125,294,129,316,111,330,120,330,210,0,210], colors.mauve)
        polygon([0,128,12,132,24,144,59,147,76,158,99,163,126,175,143,172,171,182,195,177,206,181,251,172,290,149,300,152,330,133,330,222,0,222], colors.ridge)
        polygon([0,145,51,164,86,171,112,184,142,186,168,193,209,185,224,187,271,168,305,160,330,147,330,222,0,222], colors.far)
        polygon([0,159,46,178,103,192,146,202,185,201,213,195,244,196,297,174,330,168,330,222,0,222], colors.hill)

        context.fill(Path(CGRect(x: 0, y: shore, width: size.width, height: size.height - shore)), with: .linearGradient(.init(stops: [
            .init(color: colors.glow, location: 0), .init(color: colors.ridge, location: 0.35), .init(color: colors.wood, location: 1)
        ]), startPoint: .init(x: 0, y: shore), endPoint: slope(.init(width: size.width, height: size.height - shore), 0.1, from: shore)))
        for (x, length, tail, y) in [(0.2, 0.52, 0.2, 7.0), (0.3, 0.3, 0.14, 17)] {
            var light = Path()
            light.addLines([.init(x: size.width * x, y: shore + y), .init(x: size.width * (x + length), y: shore + y),
                            .init(x: size.width * (x + length - tail), y: shore + y + 2)])
            light.closeSubpath()
            context.fill(light, with: .color(colors.glow.opacity(0.6)))
        }
        polygon([0,175,32,186,77,201,139,210,0,212], colors.wood)
        polygon([330,177,280,194,247,199,216,206,330,212], colors.wood)
        forest(0, 118, 181, 206, 17, 64, colors.wood)
        forest(330, 228, 180, 202, 19, 60, colors.wood)
        polygon([0,186,41,202,70,213,105,224,140,262,0,262], colors.pine)
        polygon([330,190,287,205,262,212,235,222,196,262,330,262], colors.pine)
        forest(0, 104, 190, 224, 31, 44, colors.pine)
        forest(330, 232, 196, 220, 34, 42, colors.pine)
        polygon([0,206,50,222,96,246,120,290,0,290], colors.deep)
        polygon([330,204,286,220,246,242,214,290,330,290], colors.deep)
        forest(0, 92, 214, 246, 56, 38, colors.deep)
        forest(330, 244, 212, 242, 60, 36, colors.deep)
    }
}

/// The two ways out of the switch, as moving dashes. Core Animation moves them, so an open
/// window costs the app nothing.
struct SplitRoutes: NSViewRepresentable {
    /// Whether each side carries something.
    let vpn: Bool, direct: Bool
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Lines { Lines() }
    func updateNSView(_ view: Lines, context: Context) { view.show(vpn, direct, moving: moving && !reduceMotion) }

    final class Lines: NSView {
        private let lines = [CAShapeLayer(), CAShapeLayer()]
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for line in lines {
                line.fillColor = nil; line.strokeColor = NSColor.white.cgColor; line.lineCap = .round; line.lineDashPattern = [5, 8]
                layer?.addSublayer(line)
            }
        }
        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            // From the middle of the lower edge to the cards at both sides.
            let (x, y) = (bounds.midX, bounds.maxY)
            for (line, side) in zip(lines, [-1.0, 1.0]) {
                let path = CGMutablePath()
                path.move(to: .init(x: x, y: y))
                path.addCurve(to: .init(x: x + side * 168, y: y - 56), control1: .init(x: x + side * 38, y: y - 34),
                              control2: .init(x: x + side * 100, y: y - 14))
                line.path = path
            }
        }
        func show(_ vpn: Bool, _ direct: Bool, moving: Bool) {
            for (line, on) in zip(lines, [vpn, direct]) {
                line.opacity = on ? 0.95 : 0.4; line.lineWidth = on ? 2.6 : 2
                guard on, moving else { line.removeAnimation(forKey: "flow"); continue }
                guard line.animation(forKey: "flow") == nil else { continue }
                let flow = CABasicAnimation(keyPath: "lineDashPhase")
                flow.fromValue = 0; flow.toValue = -26; flow.duration = 1.6; flow.repeatCount = .infinity
                flow.isRemovedOnCompletion = false // It goes on when the window comes back.
                line.add(flow, forKey: "flow")
            }
        }
    }
}
#endif
