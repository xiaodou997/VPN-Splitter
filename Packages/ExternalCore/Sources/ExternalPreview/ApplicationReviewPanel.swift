// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore

struct ApplicationReviewPanel: View {
    let workspace: ExternalProfileWorkspace
    let start: ((ApplicationReview) throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var review: ApplicationReview?
    @State private var search = ""
    @State private var error: String?
    @State private var attempt = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SplitHeading(symbol: "square.stack.3d.up", title: "选择应用组件")
            if let binding = Binding($review) {
                editor(binding)
            } else {
                Spacer()
                if error == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在核对已启用应用的签名和组件…")
                    }.frame(maxWidth: .infinity)
                }
                Spacer()
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                if let review {
                    Text("已选 \(review.total) 个组件").foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if review == nil && error != nil {
                    Button("重新扫描") { error = nil; attempt = UUID() }
                } else {
                    Button(start == nil ? "记住选择" : "确认开启直连") { confirm() }
                        .buttonStyle(SplitPrimaryStyle()).disabled(review?.ready != true)
                }
            }
        }
        .padding(21).frame(width: 600, height: 510).background(SplitStyle.paper)
        .task(id: attempt) {
            do {
                var snapshot = try await ApplicationSelection(workspace).inventory()
                try Task.checkCancellation()
                snapshot.restore(from: .standard)
                review = snapshot
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? ApplicationSplitFailure)?.message ?? "扫描未完成，请减少应用数量后重试。"
            }
        }
    }

    @ViewBuilder private func editor(_ draft: Binding<ApplicationReview>) -> some View {
        Picker("分流方向", selection: draft.direction) {
            Text("选中直连").tag(ApplicationReview.Direction.bypass)
            Text("选中走 VPN · 仅预览").tag(ApplicationReview.Direction.include)
        }.pickerStyle(.segmented).labelsHidden()
        if draft.wrappedValue.direction.available {
            Text("已选组件尝试直连，其余沿用系统网络。仅限新建 IPv4 连接，同一程序的不同进程共享选择。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            SplitNotice(text: "预览中，已选 \(draft.wrappedValue.total) 个组件走 VPN，其余直连。当前第三方 VPN 模式无法确保两个出口，此方向暂不能保存或开启。", warning: true)
        }
        TextField("按名称或签名标识筛选组件", text: $search).textFieldStyle(.roundedBorder)
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(draft.groups) { group in
                    ApplicationComponentGroup(group: group, term: search.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        Text(search.isEmpty
             ? "每个应用至少选一项。仅在本机记住选择，开启前重新核验。未确认归属的共享服务不在清单中。"
             : "筛选只改变显示。「仅选匹配项」会替换该应用的选择，其他应用已选的组件仍然保留。")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func confirm() {
        guard let review, review.ready else { return }
        do {
            // Bound the serialized request even at the widest possible interface index.
            _ = try review.plan(interfaceIndex: UInt32(Int32.max))
            try start?(review)
            try review.remember(in: .standard)
            dismiss()
        } catch {
            self.error = (error as? ApplicationSplitFailure)?.message ?? "未能保存本机组件选择。"
        }
    }
}

private struct ApplicationComponentGroup: View {
    @Binding var group: ApplicationReview.Group
    let term: String

    var body: some View {
        let visible = group.matching(term)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(group.title).fontWeight(.semibold).lineLimit(1)
                Text("\(group.chosen.count)/\(group.candidates.count)").foregroundStyle(.secondary)
                Spacer()
                if term.isEmpty {
                    Button("仅主程序") { group.chosen = Set(group.candidates.prefix(1)) }
                    Button("建议") { group.chosen = Set(group.candidates.filter(\.suggested)) }
                    Button("全部") { group.chosen = Set(group.candidates) }
                } else {
                    Button("仅选匹配项 (\(visible.count))") { group.chosen = Set(visible) }.disabled(visible.isEmpty)
                }
            }
            .controlSize(.small)
            Text(group.owner + (group.team.map { "  ·  " + $0 } ?? "  ·  仅核验主程序"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if group.excluded > 0 {
                Text("另有 \(group.excluded) 个组件未通过核验，未纳入。").font(.caption).foregroundStyle(SplitStyle.amber)
            }
            if group.chosen.isEmpty {
                Text("请重新选择组件").font(.caption).foregroundStyle(SplitStyle.amber)
            }
            if visible.isEmpty { Text("没有匹配的组件").foregroundStyle(.secondary) }
            ForEach(visible, id: \.self) { component in
                Toggle(isOn: Binding(get: { group.chosen.contains(component) }, set: { value in
                    if value { group.chosen.insert(component) } else { group.chosen.remove(component) }
                })) {
                    HStack {
                        Text(component.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(component.kind == "main" ? "主程序" : component.kind.uppercased())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.checkbox).help(component.identifier)
            }
        }.padding(12).background(SplitStyle.background, in: .rect(cornerRadius: 10))
    }
}
#endif
