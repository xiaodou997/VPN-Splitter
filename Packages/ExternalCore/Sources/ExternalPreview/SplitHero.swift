// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
import SwiftUI

/// The upper part of the window: which VPN, what the state is, and where the traffic goes.
struct SplitHero: View {
    static let height: CGFloat = 184
    @ObservedObject var product: SplitProduct
    let help: () -> Void
    let settings: () -> Void
    let open: (SplitProduct.Request) -> Void
    @State private var details = false

    var body: some View {
        let summary = product.headline, on = summary.tone != .off
        ZStack(alignment: .top) {
            SplitLandscape(on: on || product.needsFile, shore: 149).equatable()
            HStack(spacing: 2) {
                Spacer()
                tool(L("帮助"), "questionmark.circle", help)
                tool(L("设置"), "gearshape", settings)
            }.padding(.horizontal, 20).padding(.top, 9)
            SplitSources(product: product).padding(.top, 9)
            VStack(spacing: 3) {
                HStack(spacing: 9) {
                    SplitMascot(size: 33)
                    Text(summary.title).font(.system(size: 24, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                    if summary.tone == .busy { ProgressView().controlSize(.small) }
                }
                Text(summary.detail).font(.system(size: 13.5, weight: .medium)).foregroundStyle(SplitStyle.skyMuted)
                    .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(SplitStyle.sky).padding(.horizontal, 68).padding(.top, 51)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
            ZStack {
                if summary.vpn != nil || summary.direct != nil {
                    SplitRoutes(vpn: carries(summary.vpn), direct: carries(summary.direct), moving: summary.tone == .on)
                        .padding(.horizontal, 190).frame(height: 10)
                }
                HStack {
                    if let text = summary.vpn { vpn(text) }
                    Spacer()
                    if let text = summary.direct {
                        Button { open(.overview) } label: {
                            SplitNode(symbol: "arrow.right", color: SplitStyle.mint, title: L("直接连接"), detail: text, idle: !carries(text)) {
                                if !product.effect.ordered, product.shownIsOn, product.way == .except { pile }
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(SplitStyle.muted)
                            }
                        }.buttonStyle(.plain).frame(width: 219).accessibilityHint("连接与规则")
                    }
                }
                SplitModeSwitch(product: product)
            }.padding(.horizontal, 24).padding(.top, 119)
        }.frame(height: Self.height)
    }

    private func carries(_ text: String?) -> Bool { text.map { ![L("没有流量"), L("没有使用"), L("没有连接")].contains($0) } ?? false }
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
                    if !product.effect.ordered, product.shownIsOn, product.way == .only { pile }
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(SplitStyle.muted)
                }
            }.buttonStyle(.plain).frame(width: 226).accessibilityHint("服务器、流量和其他连接")
                .popover(isPresented: $details, arrowEdge: .bottom) {
                    ConnectionCard(product: product, draft: draft) { details = false; if let request = $0 { open(request) } }
                }
        } else {
            Button { open(.overview) } label: {
                SplitNode(symbol: "shield", color: SplitStyle.tint, title: product.source == .app ? L("原来的 VPN") : product.source.name,
                          detail: text, idle: !carries(text)) {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(SplitStyle.muted)
                }
            }.buttonStyle(.plain).frame(width: 219).accessibilityHint("连接与规则")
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
                        }.padding(.horizontal, 16).frame(height: 27)
                            .foregroundStyle(shown ? SplitStyle.ink : SplitStyle.skyMuted)
                            .background { if shown { RoundedRectangle(cornerRadius: 9).fill(SplitStyle.paper).shadow(color: .black.opacity(0.13), radius: 2, y: 1) } }
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(shown ? .isSelected : []).accessibilityValue(on ? L("正在使用") : "")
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
            SplitIcon(symbol: symbol, color: idle ? SplitStyle.muted : color, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            trailing()
        }.foregroundStyle(SplitStyle.ink).padding(.horizontal, 13).frame(height: 49)
            .background(SplitStyle.glass.opacity(0.95), in: .rect(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.15)))
            .shadow(color: Color(splitHex: 0x2A2063).opacity(0.18), radius: 9, y: 5).contentShape(.rect)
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

/// Power and default path are independent choices (ADR-RULE-ORDER-01).
struct SplitModeSwitch: View {
    @ObservedObject var product: SplitProduct
    var small = false
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let on = product.position != .off
        HStack(spacing: 4) {
            ForEach([false, true], id: \.self) { value in
                let selected = on == value
                Button {
                    if !selected { withAnimation(reduced ? nil : .easeInOut(duration: 0.2)) {
                        if value { product.startFromControl() } else { product.turn(.off) }
                    } }
                } label: {
                    Label(value ? L("开启") : L("关闭"), systemImage: value ? "power" : "pause.circle")
                        .font(.system(size: small ? 14 : 14.5, weight: .semibold))
                        .foregroundStyle(selected && value ? Color.white : selected ? SplitStyle.ink : SplitStyle.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: small ? 12 : 10)
                                    .fill(value ? AnyShapeStyle(SplitStyle.gradient) : AnyShapeStyle(SplitStyle.wash))
                                    .matchedGeometryEffect(id: "power", in: space)
                            }
                        }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(small ? 6 : 4).frame(width: small ? 290 : 226, height: small ? 52 : 50)
            .background(SplitStyle.paper, in: .rect(cornerRadius: small ? 17 : 14))
            .overlay(RoundedRectangle(cornerRadius: small ? 17 : 14).strokeBorder(SplitStyle.tint.opacity(0.14)))
            .shadow(color: Color(splitHex: 0x35247A).opacity(0.16), radius: 6, y: 3)
            .disabled(!product.switchable || product.needsFile)
            .accessibilityElement(children: .contain).accessibilityLabel(product.source == .app ? L("分流") : L("VPN 连接"))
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
                        if let server = details.server { fact(L("服务器"), server) }
                        fact(L("本次连接"), details.duration(at: context.date))
                        fact(L("流量"), details.amount).help("只计算经过这个 VPN 的数据。")
                    }
                }.font(.system(size: 13)).padding(10)
                Divider().padding(.horizontal, 10).padding(.vertical, 4)
            }
            ForEach(product.source.kind.map(product.connections.all) ?? []) { other in
                row(other.name, checked: other.id == draft.id) { product.use(other); done(nil) }
            }
            Divider().padding(.horizontal, 10).padding(.vertical, 4)
            row(L("添加配置文件…")) { done(.connect(nil)) }
            if draft.openVPN.map({ $0.needsAccount || $0.lockedKey }) == true { row(L("账号和密码…")) { done(.account(draft)) } }
            row(L("管理连接…")) { done(.connections) }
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
