// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
import SwiftUI

/// The upper part of the window: which VPN, what the state is, and where the traffic goes.
struct SplitHero: View {
    static let height: CGFloat = 326
    @ObservedObject var product: SplitProduct
    let help: () -> Void
    let settings: () -> Void
    let open: (SplitProduct.Request) -> Void
    @State private var details = false

    var body: some View {
        let summary = product.summary, on = summary.tone != .off
        ZStack(alignment: .top) {
            SplitLandscape(on: on || product.needsFile, shore: 250).equatable()
            if summary.vpn != nil || summary.direct != nil {
                SplitRoutes(vpn: carries(summary.vpn), direct: carries(summary.direct), moving: summary.tone == .on)
                    .frame(width: 400, height: 60).padding(.top, 236)
            }
            HStack {
                Spacer()
                tool("帮助", "questionmark.circle", help)
                tool("设置", "gearshape", settings)
            }.padding(.horizontal, 18).padding(.top, 17)
            SplitSources(product: product).padding(.top, 14)
            VStack(spacing: 5) {
                HStack(spacing: 12) {
                    SplitMascot(size: 42)
                    Text(summary.title).font(.system(size: 31, weight: .bold)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.7)
                    if summary.tone == .busy { ProgressView().controlSize(.small) }
                }.frame(height: 42)
                Text(summary.detail).font(.system(size: 14.5, weight: .medium)).foregroundStyle(SplitStyle.skyMuted)
                    .multilineTextAlignment(.center).lineLimit(2)
            }.foregroundStyle(SplitStyle.sky).padding(.horizontal, 90).padding(.top, 72)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
            HStack(alignment: .top) {
                if let text = summary.vpn { vpn(text) }
                Spacer()
                if let text = summary.direct {
                    SplitNode(symbol: "arrow.right", color: SplitStyle.mint, title: "直接连接", detail: text, idle: !carries(text)) {
                        if product.shownIsOn, product.way == .except { pile }
                    }.frame(width: 224)
                }
            }.padding(.horizontal, 36).padding(.top, 181)
        }.frame(height: Self.height)
    }

    private func carries(_ text: String?) -> Bool { text.map { !["没有流量", "没有使用", "没有连接"].contains($0) } ?? false }
    private func tool(_ name: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).frame(width: 34, height: 34).contentShape(.rect)
        }.buttonStyle(.plain).foregroundStyle(SplitStyle.sky).help(name).accessibilityLabel(name)
    }
    /// The VPN of another application is only shown; one from a file opens what there is to it.
    @ViewBuilder private func vpn(_ text: String) -> some View {
        if let draft = product.connection {
            Button { details.toggle() } label: {
                SplitNode(symbol: "shield", color: SplitStyle.tint, title: draft.name, detail: text, idle: false) {
                    if product.shownIsOn, product.way == .only { pile }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(SplitStyle.muted)
                }
            }.buttonStyle(.plain).frame(width: 250).accessibilityHint("服务器、流量和其他连接")
                .popover(isPresented: $details, arrowEdge: .bottom) {
                    ConnectionCard(product: product, draft: draft) { details = false; if let request = $0 { open(request) } }
                }
        } else {
            SplitNode(symbol: "shield", color: SplitStyle.tint, title: product.source == .app ? "原来的 VPN" : product.source.name,
                      detail: text, idle: !carries(text)) { EmptyView() }.frame(width: 224)
        }
    }
    private var pile: some View { SplitPile(rules: product.effect.rules) }
}

/// Three choices next to each other. Looking at one switches nothing.
private struct SplitSources: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        if product.sources.count > 1 {
            HStack(spacing: 3) {
                ForEach(product.sources, id: \.self) { source in
                    let shown = source == product.source, on = product.current?.source == source
                    Button { product.look(at: source) } label: {
                        HStack(spacing: 7) {
                            if on { Circle().fill(Color(splitHex: 0x1FAE7F)).frame(width: 7, height: 7) }
                            Text(source.name).font(.system(size: 13.5, weight: shown ? .semibold : .medium))
                        }.padding(.horizontal, 16).frame(height: 32)
                            .foregroundStyle(shown ? SplitStyle.ink : SplitStyle.skyMuted)
                            .background { if shown { RoundedRectangle(cornerRadius: 9).fill(SplitStyle.paper).shadow(color: .black.opacity(0.13), radius: 2, y: 1) } }
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(shown ? .isSelected : []).accessibilityValue(on ? "正在使用" : "")
                }
            }.padding(4).background(SplitStyle.glass.opacity(0.36), in: .rect(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.28)))
                .accessibilityElement(children: .contain).accessibilityLabel("使用哪个 VPN")
        }
    }
}

/// One end of a way: what is there, and what goes there.
private struct SplitNode<Trailing: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String
    let idle: Bool
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 11) {
            SplitIcon(symbol: symbol, color: color, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            trailing()
        }.foregroundStyle(SplitStyle.ink).padding(.horizontal, 13).frame(height: 58)
            .background(SplitStyle.glass.opacity(0.95), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.15)))
            .shadow(color: Color(splitHex: 0x2A2063).opacity(0.18), radius: 9, y: 5).opacity(idle ? 0.66 : 1).contentShape(.rect)
            .accessibilityElement(children: .combine)
    }
}

/// The first of the selected ones, half over each other.
private struct SplitPile: View {
    let rules: [ExternalSavedRule]
    var body: some View {
        HStack(spacing: -7) {
            ForEach(rules.sorted { $0.kind == .application && $1.kind != .application }.prefix(3)) { rule in
                if rule.kind == .application { ExternalAppIcon(identifier: rule.applicationIdentifier, size: 24) }
                else if rule.kind == .region {
                    Text(rule.target).font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(SplitStyle.tint)
                        .frame(width: 24, height: 24).background(SplitStyle.wash, in: .rect(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SplitStyle.paper, lineWidth: 1.5))
                } else {
                    Image(systemName: SplitKind(rule.kind).symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(SplitStyle.tint)
                        .frame(width: 24, height: 24).background(SplitStyle.wash, in: .rect(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SplitStyle.paper, lineWidth: 1.5))
                }
            }
        }.accessibilityHidden(true)
    }
}

/// Off, everything except, only: the one switch of the app.
struct SplitModeSwitch: View {
    @ObservedObject var product: SplitProduct
    var small = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space

    var body: some View {
        let now = product.position, enabled = product.switchable, corner: CGFloat = small ? 13 : 17, inset: CGFloat = small ? 5 : 6
        HStack(spacing: 0) {
            ForEach(SplitPosition.allCases, id: \.self) { position in
                let on = position == now && !product.needsFile
                Button { withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.12)) { product.turn(position) } } label: {
                    HStack(spacing: 10) {
                        if !small { Image(systemName: symbol(position)).font(.system(size: 18, weight: .medium)) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(position.name).font(.system(size: small ? 14 : 15, weight: .semibold))
                                .foregroundStyle(on && position != .off ? .white : faded(position) ? SplitStyle.muted : SplitStyle.ink)
                            if !small { Text(detail(position)).font(.system(size: 12)).opacity(0.88) }
                        }
                    }.foregroundStyle(on && position != .off ? .white : SplitStyle.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: corner).fill(position == .off ? AnyShapeStyle(SplitStyle.wash) : AnyShapeStyle(SplitStyle.gradient))
                                    .shadow(color: position == .off ? .clear : SplitStyle.action.opacity(0.4), radius: 6, y: 4)
                                    .matchedGeometryEffect(id: "place", in: space)
                            }
                        }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(position.name).accessibilityHint(product.obstacle(position) ?? detail(position))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }.padding(inset).frame(width: small ? 320 : 528, height: small ? 52 : 70)
            .background(SplitStyle.paper, in: .rect(cornerRadius: corner + inset))
            .overlay(RoundedRectangle(cornerRadius: corner + inset).strokeBorder(SplitStyle.tint.opacity(0.14)))
            .background(RoundedRectangle(cornerRadius: corner + inset + 7).fill(.white.opacity(0.22)).padding(small ? -5 : -7))
            .shadow(color: Color(splitHex: 0x35247A).opacity(0.22), radius: 13, y: 9)
            .disabled(!enabled).accessibilityElement(children: .contain).accessibilityLabel("VPN 状态")
    }
    private func faded(_ position: SplitPosition) -> Bool { !product.switchable || product.obstacle(position) != nil }
    private func symbol(_ position: SplitPosition) -> String {
        guard product.obstacle(position) == nil else { return "lock" }
        return switch position { case .off: "power"; case .except: "globe"; case .only: "arrow.triangle.branch" }
    }
    private func detail(_ position: SplitPosition) -> String {
        switch position { case .off: product.source == .app ? "不分流" : "不连接"; case .except: "选中的除外"; case .only: "只有选中的" }
    }
}

/// What there is to a VPN from a file: how it does, and which other ones are saved.
struct ConnectionCard: View {
    @ObservedObject var product: SplitProduct
    let draft: ProfileDraft
    let done: (SplitProduct.Request?) -> Void
    private var tunnel: ManagedConnection { product.tunnel }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if tunnel.running, let details = tunnel.details {
                TimelineView(.periodic(from: details.since, by: 60)) { context in
                    VStack(spacing: 8) {
                        if let server = details.server { fact("服务器", server) }
                        fact("本次连接", details.duration(at: context.date))
                        fact("流量", details.amount).help("只计算经过这个 VPN 的数据。")
                    }
                }.font(.system(size: 13)).padding(10)
                Divider().padding(.horizontal, 10).padding(.vertical, 4)
            }
            ForEach(product.source.kind.map(product.connections.all) ?? []) { other in
                row(other.name, checked: other.id == draft.id) { product.use(other); done(nil) }
            }
            Divider().padding(.horizontal, 10).padding(.vertical, 4)
            row("添加配置文件…") { done(.connect(nil)) }
            if draft.openVPN.map({ $0.needsAccount || $0.lockedKey }) == true { row("账号和密码…") { done(.account(draft)) } }
            row("管理连接…") { done(.connections) }
        }.padding(8).frame(width: 292).background(SplitStyle.paper)
            .onAppear { tunnel.watched = true }.onDisappear { tunnel.watched = false }
    }
    private func fact(_ title: String, _ value: String) -> some View {
        HStack(spacing: 14) {
            Text(title).foregroundStyle(SplitStyle.muted)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }.accessibilityElement(children: .combine)
    }
    private func row(_ title: String, checked: Bool = false, _ action: @escaping () -> Void) -> some View { SplitRow(title: title, checked: checked, action: action) }
}

/// A line of a small panel that does something.
struct SplitRow<Trailing: View>: View {
    let title: String
    var symbol: String?
    var checked = false
    let action: () -> Void
    let trailing: Trailing
    @State private var hovers = false

    init(title: String, symbol: String? = nil, checked: Bool = false, action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.symbol = symbol; self.checked = checked; self.action = action; self.trailing = trailing()
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                if let symbol { Image(systemName: symbol).font(.system(size: 14)).frame(width: 20) }
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                trailing
                if checked { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(SplitStyle.tint) }
            }.font(.system(size: 13.5)).foregroundStyle(SplitStyle.ink).padding(.horizontal, 10).frame(height: 34)
                .background(hovers ? SplitStyle.tint.opacity(0.13) : .clear, in: .rect(cornerRadius: 9)).contentShape(.rect)
        }.buttonStyle(.plain).onHover { hovers = $0 }.accessibilityAddTraits(checked ? .isSelected : [])
    }
}
#endif
