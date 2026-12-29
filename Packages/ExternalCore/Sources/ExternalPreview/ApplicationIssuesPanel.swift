// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore

struct ApplicationIssuesPanel: View {
    @ObservedObject var product: SplitProduct
    let audit: ApplicationAudit
    let locate: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStart = false
    @State private var working = false
    @State private var failure: String?

    private var ids: Set<UUID> { Set(audit.issues.map(\.id)) }
    private var remaining: Int { audit.list.enabledRules.count - ids.count }
    private var idle: Bool { product.canSelectPlan && !working }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SplitHeading(symbol: "exclamationmark.triangle", title: L("\(audit.issues.count) 条应用规则需要处理"))
            Text(L("「\(product.planName)」· 序号与首页一致。停用后，该应用的连接会继续匹配后面的规则。"))
                .font(.callout).foregroundStyle(SplitStyle.muted)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(audit.issues) { issue in card(issue) }
                }
            }.frame(maxHeight: 335)
            if let failure { SplitNotice(text: failure, warning: true) }
            if !product.canSelectPlan && !working { Text("请先关闭当前连接，再处理规则。").foregroundStyle(SplitStyle.muted) }
            HStack {
                Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("重新检查") { product.auditAttempt = UUID(); dismiss() }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if remaining > 0 && product.switchable {
                    Button("停用异常规则并开启分流") { confirmStart = true }
                        .disabled(!idle).buttonStyle(SplitPrimaryStyle())
                }
            }
        }.padding(22).frame(width: 565).background(SplitStyle.paper)
            .disabled(working).interactiveDismissDisabled(working)
            .alert(L("停用 \(ids.count) 条规则并开启「\(product.source.name)」？"), isPresented: $confirmStart) {
                Button("取消", role: .cancel) {}
                Button("停用并开启") { perform { try await product.disableIssues(ids, in: audit, start: true) } }
            } message: {
                Text(L("将保留其余 \(remaining) 条启用的规则。被停用的应用可能改走其他路径，未匹配时\(product.fallbackLabel)。共用此方案的来源也会受影响。"))
            }
    }

    private func card(_ issue: ApplicationIssue) -> some View {
        let row = audit.list.rules[issue.number - 1]
        let family = row.sourceApp.flatMap { audit.families[$0.identifier] }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(issue.label).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(row.path(product.way).name).foregroundStyle(SplitStyle.muted)
            }
            Text(issue.detail).fixedSize(horizontal: false, vertical: true)
            if let family, family.multiple {
                DisclosureGroup(L("查看 \(family.builds.count) 个版本")) {
                    ForEach(family.versions, id: \.self) { Text($0).font(.callout) }
                }
                if issue.reason == .confirm {
                    Text("确认后，以后同一标识、同一开发者的新版本也会在验签后纳入。").font(.callout)
                }
            }
            HStack {
                Button("定位规则") { locate(issue.id); dismiss() }
                Spacer()
                Button("停用此规则") { perform { try await product.disableIssues([issue.id], in: audit, start: false) } }
                    .disabled(!idle)
                if issue.reason == .handler || issue.reason == .confirm {
                    Button(issue.reason == .handler ? L("替换为 Claude Code") : L("一起处理所有版本")) {
                        perform { try await product.repair(issue, in: audit) }
                    }.disabled(!idle).buttonStyle(SplitPrimaryStyle())
                }
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(SplitStyle.background, in: .rect(cornerRadius: 12))
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard idle else { return }
        working = true
        Task {
            defer { working = false }
            do { try await action(); dismiss() }
            catch { failure = RuleListEditor.message(error) }
        }
    }
}
#endif
