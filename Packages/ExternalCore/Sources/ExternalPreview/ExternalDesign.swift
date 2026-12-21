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
    static let tint = adaptive(0x6251E7, 0xB1A5FF)
    static let action = Color(splitHex: 0x6655EB)
    static let background = adaptive(0xF8F8FC, 0x1D1D29)
    static let paper = adaptive(0xFFFFFF, 0x282837)
    static let ink = adaptive(0x202033, 0xF4F3FD)
    static let muted = adaptive(0x67687E, 0xB8B7CF)
    static let separator = adaptive(0xE9E9F1, 0x393948)
    static let wash = adaptive(0xF2F2F8, 0x333344)
    static let amber = adaptive(0x995413, 0xFFCA84)
    static let mint = adaptive(0x0B8261, 0x69DFB6)
    static let gradient = LinearGradient(colors: [Color(splitHex: 0x8471FF), Color(splitHex: 0x5540DB)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct SplitPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0, content: content)
            .background(SplitStyle.paper, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(SplitStyle.separator))
    }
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
                    .frame(width: 36, height: 22)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18)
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

struct SplitPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 16).frame(minHeight: 36)
            .background(SplitStyle.gradient, in: .rect(cornerRadius: 10))
            .shadow(color: SplitStyle.action.opacity(0.16), radius: 3, y: 2)
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.82 : 1)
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

extension Notification.Name {
    static let splitShowApplications = Self("VPNSplitter.Applications")
    static let splitFocusTarget = Self("VPNSplitter.FocusTarget")
}

/// The same valley as the approved artwork. Coordinates use a 330 × 262 design grid.
struct SplitLandscape: View {
    var tall = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let night = scheme == .dark
        let extended = tall
        Canvas { ctx, size in
            let colors = (night
                ? [0x25225D,0x433A86,0x965FA9,0xF9A495,0xAF81C3,0x8964AC,0x654D9D,0x504691,0x394089,0x292C66,0x1D1F53,0x121332]
                : [0xB4B3FB,0xDAD3FF,0xFFD9D2,0xFFF3CC,0xE6BAD7,0xC398D6,0x9A81D5,0x8068C2,0x6956B3,0x50409B,0x382E81,0x292262]
            ).map { Color(splitHex: $0) }
            let extra: CGFloat = extended ? 168 : 0
            let scale = size.width / 330 * (extended ? 1.24 : 1)
            ctx.translateBy(x: (size.width - 330 * scale) / 2, y: 0)
            ctx.scaleBy(x: scale, y: size.height / (262 + extra))
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x-r, y: y-r, width: r*2, height: r*2))
            }
            var seed = 31
            func random() -> CGFloat {
                seed = seed * 16807 % 2147483647
                return CGFloat(seed) / 2147483647
            }
            let sky = Path(CGRect(x: 0, y: 0, width: 330, height: 262 + extra))
            ctx.fill(sky, with: .linearGradient(.init(stops: [
                .init(color: colors[0], location: 0), .init(color: colors[1], location: 0.46),
                .init(color: colors[2], location: 0.72), .init(color: colors[3], location: 1)
            ]), startPoint: .zero, endPoint: .init(x: 72, y: 262 + extra)))
            for _ in 0..<(night ? 72 : 16) {
                ctx.fill(dot(random()*330, random()*(125+extra), 0.3+random()*0.8), with: .color(.white.opacity(0.76)))
            }
            ctx.translateBy(x: 0, y: extra)
            ctx.fill(dot(235,138,112), with: .radialGradient(.init(colors: [colors[3],colors[2].opacity(0)]),
                     center: .init(x: 235, y: 138), startRadius: 0, endRadius: 112))
            ctx.fill(dot(235,138,22), with: .color(Color(splitHex: 0xFFFBE9)))
            func polygon(_ points: [CGFloat], _ color: Color) {
                var path = Path()
                for i in stride(from: 0, to: points.count, by: 2) {
                    let p = CGPoint(x: points[i], y: points[i+1])
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
                ctx.fill(path, with: .color(color))
            }
            let mist = Color.white.opacity(night ? 0.15 : 0.48)
            polygon([0,119,86,119,67,116,53,116,48,113,30,112,20,108,0,108], mist)
            polygon([245,100,330,100,330,86,317,88,306,93,283,93,272,97], mist)
            polygon([88,138,168,138,149,135,126,135,116,133], mist)
            polygon([0,122,27,139,47,133,73,156,91,152,107,158,139,141,155,149,164,146,187,158,222,151,233,157,268,136,287,145,330,117,330,210,0,210], colors[4])
            polygon([0,109,23,123,34,121,54,136,65,131,89,152,101,149,128,165,145,156,153,160,174,152,189,164,207,171,240,160,284,125,294,129,316,111,330,120,330,210,0,210], colors[5])
            polygon([0,128,12,132,24,144,59,147,76,158,99,163,126,175,143,172,171,182,195,177,206,181,251,172,290,149,300,152,330,133,330,222,0,222], colors[6])
            polygon([0,145,51,164,86,171,112,184,142,186,168,193,209,185,224,187,271,168,305,160,330,147,330,222,0,222], colors[7])
            polygon([0,159,46,178,103,192,146,202,185,201,213,195,244,196,297,174,330,168,330,222,0,222], colors[8])
            ctx.fill(Path(CGRect(x: 0, y: 201, width: 330, height: 62)),
                     with: .linearGradient(.init(colors:[colors[2], colors[6], colors[9]]),
                                           startPoint:.init(x:160,y:201),endPoint:.init(x:170,y:262)))
            polygon([67,207,240,207,178,208], colors[2])
            polygon([62,221,144,221,105,222], colors[2])
            func forest(_ start: CGFloat, _ end: CGFloat, _ y1: CGFloat, _ y2: CGFloat,
                        _ height: CGFloat, _ layer: Int, _ count: Int) {
                polygon([start,y1,end,y2,start,y2+8], colors[layer])
                let pine: [CGFloat] = [0,-40,-4,-28,-2,-29,-6,-21,-3,-22,-8,-13,-4,-15,-10,0,9,0,4,-14,8,-13,3,-22,6,-21,2,-29,4,-28]
                for i in 0..<count {
                    let t = CGFloat(i)/CGFloat(count)
                    let x = start+(end-start)*t, y = y1+(y2-y1)*t+2*sin(t*18)
                    let h = height*(random()*0.82+0.28)*(1.25-t)/40
                    polygon(pine.indices.map { ($0.isMultiple(of: 2) ? x : y) + pine[$0]*h }, colors[layer])
                }
            }
            forest(0,112,179,208,15,9,68)
            forest(330,234,178,203,17,9,62)
            forest(0,104,186,224,29,10,46)
            forest(330,230,196,222,32,10,45)
            polygon([0,212,76,230,153,258,238,244,330,211,330,264,0,264], colors[11])
            forest(0,135,217,255,52,11,52)
            forest(330,202,218,255,57,11,46)
            for point in [CGPoint(x:102,y:114),CGPoint(x:118,y:106),CGPoint(x:70,y:108)] {
                let x = point.x, y = point.y
                var path = Path()
                path.move(to: .init(x:x-5,y:y-3))
                path.addQuadCurve(to:point, control:.init(x:x-1,y:y-3))
                path.addQuadCurve(to:.init(x:x+5,y:y-4), control:.init(x:x+2,y:y-4))
                ctx.stroke(path, with:.color(colors[9]), lineWidth:1.4)
            }
            guard !extended else { return }
            for (x,y) in [(57.0,172.0),(277.0,166.0)] {
                var route = Path()
                route.move(to:.init(x:x,y:y))
                route.addCurve(to:.init(x:165,y:241), control1:.init(x:x<165 ? 70 : 251,y:220),
                               control2:.init(x:x<165 ? 109 : 216,y:172))
                ctx.stroke(route, with:.color(.white.opacity(0.92)), style:.init(lineWidth:1.6,lineCap:.round,dash:[3,5]))
                ctx.fill(dot(x,y,10), with:.color(.white.opacity(0.32)))
                ctx.fill(dot(x,y,6), with:.color(.white))
                ctx.fill(dot(x,y,3.5), with:.color(SplitStyle.action))
            }
        }.accessibilityHidden(true)
    }
}
#endif
