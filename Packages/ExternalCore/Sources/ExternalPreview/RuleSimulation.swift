// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import SwiftUI

/// All test inputs, including addresses from SiteQuery, stay inside this sheet.
struct RuleSimulation: View {
    @ObservedObject var product: SplitProduct
    @Environment(\.dismiss) private var dismiss
    @State var input = SimulationInput()
    @State var result: RuleTest?
    @State private var error: String?
    @State private var confirm = false

    private var apps: [RuleApplication] {
        var seen = Set<String>()
        return product.rules.compactMap(\.sourceApp).filter { seen.insert($0.identifier).inserted }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SplitIcon(symbol: "flask")
                VStack(alignment: .leading) {
                    Text("规则测试").font(.system(size: 18, weight: .semibold))
                    Text(product.planName + " · " + product.source.name).font(.callout).foregroundStyle(SplitStyle.muted)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭")
            }.padding(.horizontal, 22).frame(height: 66)
            SplitLine()
            HStack(spacing: 22) {
                inputs
                RuleTestOutput(product: product, result: result)
            }.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 22).padding(.vertical, 14)
            if let error { SplitNotice(text: error, warning: true).padding(.horizontal, 22).padding(.bottom, 8) }
            if let result, !result.trace.hits.isEmpty {
                matches(result).padding(.horizontal, 22).padding(.bottom, 10)
            }
            SplitLine()
            VStack(alignment: .leading, spacing: 3) {
                if product.needsReconnection {
                    Text("测试使用修改后的规则，当前连接需重连后才会采用。").foregroundStyle(SplitStyle.amber)
                }
                if result?.trace.needsHostname == true {
                    Label(product.webApplies
                          ? L("自动识别只核对新的网页连接。加密名称、连接复用或缺少 DNS 记录时，仍可能跟随原 VPN。")
                          : product.way == .except
                          ? L("实际连接若缺少域名，且其他条件无法确定走法，会沿用原来的 VPN 路径。")
                          : L("实际连接若缺少域名，且其他条件无法确定走法，分流会拒绝该连接。"),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SplitStyle.amber)
                }
                Label("仅按输入和当前方案离线推算。不查询 DNS、不保存输入，也不验证实际出口。", systemImage: "info.circle")
                    .foregroundStyle(SplitStyle.muted)
            }.font(.callout).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 10)
                .background(SplitStyle.background)
        }.frame(width: 710).background(SplitStyle.paper)
            .onChange(of: input) { reset() }
            .onChange(of: product.rules) { reset() }
            .onChange(of: product.tryIPv6) { reset() }
            .onChange(of: product.source) { dismiss() }
            .onChange(of: product.way) { dismiss() }
            .onChange(of: product.plan?.id) { dismiss() }
            .alert("确认更改方案顺序？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("确认更改") {
                    guard let result else { return }
                    do { try result.apply(product); dismiss() }
                    catch { self.error = RuleListEditor.message(error) }
                }
            } message: {
                if let move = result?.preview {
                    Text(L("把第 \(move.from + 1) 条移到第 \(move.to + 1) 条之前。此更改会影响使用该方案的所有来源。"))
                }
            }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("测试条件").font(.headline)
                Spacer()
                Menu("取自规则") {
                    ForEach(Array(product.rules.enumerated()), id: \.element.id) { index, rule in
                        Button("\(index + 1) · \(rule.displayTarget)") {
                            input = SimulationInput(rule: rule)
                            reset()
                        }.disabled(!rule.enabled)
                    }
                }.fixedSize().disabled(product.rules.isEmpty)
            }
            field(L("来源应用")) {
                Picker("来源应用", selection: $input.application) {
                    Text("其他应用").tag("")
                    ForEach(apps, id: \.identifier) { item in Text(item.label).tag(item.identifier) }
                }.labelsHidden().fixedSize(horizontal: false, vertical: true)
            }
            field(L("访问域名或 IP")) {
                TextField("例如 api.github.com", text: $input.host).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 10) {
                field(L("目的地区")) {
                    Picker("目的地区", selection: $input.region) {
                        let code = input.region.isEmpty ? result?.trace.region : nil
                        Text(code.map { L("按 IP · ") + RegionName.of($0) } ?? L("按 IP 自动判断")).tag("")
                        if let catalog = product.regions {
                            ForEach(catalog.common + catalog.others) { area in Text(area.name).tag(area.code) }
                        }
                    }.labelsHidden()
                }
                field(L("目标 IP（选填）")) {
                    TextField("IPv4 或 IPv6", text: $input.address).textFieldStyle(.roundedBorder)
                }
            }
            Button { run() } label: {
                Label(result == nil ? L("开始测试") : L("重新测试"), systemImage: result == nil ? "play" : "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
        }.frame(width: 320)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder _ control: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12.5, weight: .medium))
            control().controlSize(.large).frame(maxWidth: .infinity).accessibilityLabel(title)
        }.frame(maxWidth: .infinity)
    }

    private func matches(_ test: RuleTest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(test.preview == nil ? L("匹配顺序") : L("预览匹配顺序")).font(.headline)
                Text(test.preview == nil ? L("从上往下，首次匹配决定走法") : L("尚未更改方案")).foregroundStyle(SplitStyle.muted)
            }.font(.callout)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(test.trace.hits) { hit in
                        let path = hit.rule.path(product.way), winner = test.trace.winner == hit.id
                        HStack(spacing: 10) {
                            Text(String(format: "%02d", hit.index + 1)).monospacedDigit().foregroundStyle(SplitStyle.muted).frame(width: 28)
                            RuleBadge(rule: hit.rule, size: 23)
                            Text(hit.rule.displayTarget).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Label(path.name, systemImage: path.symbol).foregroundStyle(path.color)
                            if test.trace.winner != nil, !winner, test.preview == nil {
                                Button("试试优先") { run(prefer: hit.id) }.frame(width: 107)
                            } else {
                                Text(winner ? L("首条匹配") : test.trace.winner == nil ? L("条件相符，优先级待确认") : L("也匹配"))
                                    .font(.caption).frame(width: 107)
                            }
                        }.padding(.horizontal, 10).frame(height: 36)
                            .foregroundStyle(winner ? path.color : SplitStyle.ink)
                            .background(winner ? path.color.opacity(0.09) : .clear, in: .rect(cornerRadius: 9))
                    }
                }
            }.frame(height: CGFloat(min(3, test.trace.hits.count)) * 38).scrollBounceBehavior(.basedOnSize)
            if let before = test.prior {
                HStack {
                    Text(product.prediction(before)).foregroundStyle(before.path?.color ?? SplitStyle.muted)
                    Image(systemName: "arrow.right")
                    Text(product.prediction(test.trace)).foregroundStyle(test.trace.path?.color ?? SplitStyle.muted)
                    Spacer()
                    Button("还原顺序") { run() }
                    Button("应用此顺序…") { confirm = true }
                        .buttonStyle(SplitPrimaryStyle()).disabled(!product.editable)
                }
            }
        }
    }

    private func reset() { result = nil; confirm = false; error = nil }

    private func run(prefer: UUID? = nil) {
        reset()
        guard !input.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !input.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !input.application.isEmpty || !input.region.isEmpty else {
            error = L("请先选择应用、输入目标或选择地区。")
            return
        }
        do { result = try RuleTest(product, input: input.normalized(), prefer: prefer) }
        catch { self.error = L("请检查域名和单个 IP 的格式，不能使用通配符或网段测试。") }
    }
}

extension SimulationInput {
    func normalized() throws -> Self {
        var value = self
        if !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value.host = ""
            try value.setTarget(host)
            if value.host.isEmpty && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ExternalProfileError.invalidRules
            }
        }
        return value
    }
}

extension SplitProduct {
    func prediction(_ trace: RuleTrace) -> String {
        guard let path = trace.path else { return L("暂时无法判断") }
        if path == .direct { return L("预计直连") }
        return source == .app ? L("预计跟随原 VPN") : L("预计走 VPN")
    }
}

private struct RuleTestOutput: View {
    @ObservedObject var product: SplitProduct
    let result: RuleTest?
    private var path: RulePath? { result?.trace.path }
    private let layout = ForkLayout(width: 256, diameter: 34)
    private func color(_ path: RulePath) -> Color {
        path == .vpn ? Color(splitHex: 0x79C1FF) : Color(splitHex: 0xFFB268)
    }
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(result?.preview == nil ? L("测试结果") : L("调整后预览")).font(.headline)
                Spacer()
                Text("离线").font(.caption).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.white.opacity(0.1), in: .rect(cornerRadius: 6))
            }
            VStack(spacing: 0) {
                Image(systemName: "laptopcomputer").font(.system(size: 17))
                    .frame(width: 34, height: 34).background(.white.opacity(0.12), in: .circle)
                    .overlay(Circle().stroke(.white.opacity(0.23)))
                Canvas { context, size in
                    for candidate in RulePath.allCases {
                        let lit = candidate == path
                        context.stroke(layout.branch(candidate, height: size.height),
                                       with: .color(lit ? color(candidate) : .white.opacity(0.32)),
                                       style: .init(lineWidth: lit ? 3 : 2, dash: lit ? [] : [3, 4]))
                    }
                }.frame(width: layout.width, height: 46)
                layout.columns { candidate in
                    let lit = path == candidate
                    VStack(spacing: 6) {
                        Image(systemName: candidate.symbol).font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(lit ? Color(splitHex: 0x152438) : .white.opacity(0.6))
                            .frame(width: layout.diameter, height: layout.diameter)
                            .background(lit ? color(candidate) : .white.opacity(0.08), in: .circle)
                            .overlay(Circle().stroke((lit ? color(candidate) : .white).opacity(0.23), lineWidth: lit ? 6 : 1))
                        Text(candidate.name).font(.callout).foregroundStyle(lit ? color(candidate) : .white.opacity(0.65))
                    }
                }
            }.padding(.vertical, 5).accessibilityHidden(true)
            Text(result.map { product.prediction($0.trace) } ?? L("等待测试"))
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(path.map(color) ?? .white)
            Text(result?.trace.message ?? L("输入条件后，点击「开始测试」"))
                .font(.callout).foregroundStyle(.white.opacity(0.83)).lineLimit(3).truncationMode(.middle)
                .multilineTextAlignment(.center).help(result?.trace.message ?? "")
        }.foregroundStyle(.white).padding(15).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RadialGradient(colors: [Color(splitHex: 0x254469), Color(splitHex: 0x101C31)], center: .center, startRadius: 0, endRadius: 230)
                Canvas { context, size in
                    for x in stride(from: 6.0, to: size.width, by: 14) {
                        for y in stride(from: 50.0, to: min(180, size.height), by: 14) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)), with: .color(.white.opacity(0.15)))
                        }
                    }
                }
            }.clipShape(.rect(cornerRadius: 15))
    }
}
#endif
