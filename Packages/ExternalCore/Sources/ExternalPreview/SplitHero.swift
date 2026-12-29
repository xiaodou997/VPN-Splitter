// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
import SwiftUI

struct SplitHero: View {
    static let height: CGFloat = 100
    @ObservedObject var product: SplitProduct
    let layout: ForkLayout
    let highlight: RulePath?
    let open: (SplitProduct.Request) -> Void
    @State private var details = false

    var body: some View {
        let summary = product.headline
        HStack(spacing: ForkLayout.gap) {
            PerchedOwl(awake: summary.tone == .on || summary.tone == .busy)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(summary.title).font(.system(size: 29, weight: .bold))
                        .foregroundStyle(summary.tone == .attention ? SplitStyle.amber : SplitStyle.ink)
                        .lineLimit(1).minimumScaleFactor(0.67)
                    if summary.tone == .busy { ProgressView().controlSize(.small) }
                }
                Text(summary.detail).font(.system(size: 13.5)).foregroundStyle(SplitStyle.muted)
                    .lineLimit(3).minimumScaleFactor(0.9).help(summary.detail)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
            if !product.needsFile {
                ForkSwitch(product: product, layout: layout, highlight: highlight)
                connection.frame(width: layout.trailing, alignment: .trailing)
            }
        }.frame(height: Self.height)
    }

    @ViewBuilder private var connection: some View {
        if let draft = product.connection {
            Button { details.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc")
                    Text(draft.name).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }.frame(maxWidth: 180, alignment: .trailing)
            }.buttonStyle(.plain).help("服务器、流量和其他连接")
                .popover(isPresented: $details) {
                    ConnectionCard(product: product, draft: draft) { details = false; if let request = $0 { open(request) } }
                }
        } else { Color.clear.frame(height: 1) }
    }
}

struct SplitSources: View {
    @ObservedObject var product: SplitProduct
    var body: some View {
        HStack(spacing: 1) {
            ForEach(product.sources, id: \.self) { source in
                let selected = product.source == source, on = product.current?.source == source
                Button { product.look(at: source) } label: {
                    HStack(spacing: 6) {
                        if on { Circle().fill(Color(splitHex: 0x1AAB80)).frame(width: 7, height: 7) }
                        Text(source.name).font(.system(size: 13, weight: selected ? .semibold : .medium)).lineLimit(1)
                    }.frame(width: 94, height: 28)
                        .foregroundStyle(selected ? SplitStyle.ink : SplitStyle.muted)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8).fill(SplitStyle.paper)
                                    .shadow(color: .black.opacity(0.13), radius: 1.5, y: 1)
                            }
                        }.contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                 .accessibilityValue(on ? L("正在使用") : "")
            }
        }.padding(3).background(SplitStyle.groove, in: .rect(cornerRadius: 11))
            .accessibilityElement(children: .contain).accessibilityLabel("使用哪个 VPN")
    }
}

struct ForkSwitch: View {
    @ObservedObject var product: SplitProduct
    let layout: ForkLayout
    var highlight: RulePath?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let on = product.position != .off
        let small = layout.width == ForkLayout.menu.width
        let size: CGFloat = small ? 34 : 43
        let label = product.source == .app ? L("分流") : L("VPN 连接")
        VStack(spacing: 0) {
            Spacer().frame(height: small ? 0 : 29)
            Button {
                let value = !on
                if value { product.startFromControl() } else { product.turn(.off) }
            } label: {
                ZStack {
                    Capsule().fill(on ? SplitStyle.action : SplitStyle.idle)
                    HStack(spacing: 0) {
                        if on { Spacer() }
                        Circle().fill(SplitStyle.contrast).frame(width: size-8, height: size-8).padding(4)
                        if !on { Spacer() }
                    }
                    Image(systemName: "power").font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(SplitStyle.contrast).offset(x: (on ? -1 : 1) * size * 0.42)
                }.frame(width: 1.84 * size, height: size).contentShape(.capsule)
                    .animation(reduced ? nil : .easeInOut(duration: 0.16), value: on)
            }.buttonStyle(.plain).disabled(!product.switchable || product.needsFile)
                .help(on ? L("关闭") : L("开启")).accessibilityLabel(label)
                .accessibilityValue(on ? L("开启") : L("关闭"))
            ForkLines(layout: layout, branch: true, running: product.headline.tone == .on, highlight: highlight)
        }.frame(width: layout.width)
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
