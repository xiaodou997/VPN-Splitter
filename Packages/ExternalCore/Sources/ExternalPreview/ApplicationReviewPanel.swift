// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import ExternalFlowWire

/// Which components of the selected applications do not use the VPN.
struct ApplicationReviewPanel: View {
    let list: SavedSplitList
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var review: ApplicationReview?
    @State private var search = ""
    @State private var error: String?
    @State private var attempt = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SplitHeading(symbol: "square.stack.3d.up", title: L("选择组件"))
            if let binding = Binding($review) {
                editor(binding)
            } else {
                Spacer()
                if error == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在核对这些应用的签名和组件…")
                    }.frame(maxWidth: .infinity)
                }
                Spacer()
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                if let review {
                    Text(L("不走 VPN \(review.directCount) · 跟随原 VPN \(review.groups.count - review.directCount) · 共 \(review.total) 个组件"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if review == nil && error != nil {
                    Button("重新扫描") { error = nil; attempt = UUID() }
                } else {
                    Button("保存") { confirm() }.buttonStyle(SplitPrimaryStyle()).disabled(review?.ready != true)
                }
            }
        }
        .padding(21).frame(width: 600, height: 510).background(SplitStyle.paper)
        .task(id: attempt) {
            do {
                var snapshot = try await ApplicationSelection(list).inventory()
                try Task.checkCancellation()
                try snapshot.restore(from: .standard)
                review = snapshot
            } catch {
                guard !Task.isCancelled else { return }
                self.error = ApplicationSplit.message(error)
            }
        }
    }

    @ViewBuilder private func editor(_ draft: Binding<ApplicationReview>) -> some View {
        HStack(alignment: .top) {
            Text(draft.wrappedValue.selection.order.isEmpty ? L("勾选的组件按应用规则处理。其他组件仍可命中目标规则。") :
                L("勾选的组件参与顺序匹配。走法由规则决定，请不要在这里指定跟随原 VPN。"))
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if draft.wrappedValue.groups.count > 1 {
                Button("交换两组", systemImage: "arrow.left.arrow.right") { draft.wrappedValue.exchangeGroups() }
                    .disabled(!draft.wrappedValue.canExchange || !search.isEmpty)
            }
        }
        TextField("按名称或签名标识筛选组件", text: $search).textFieldStyle(.roundedBorder)
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(draft.groups) { ApplicationComponentGroup(group: $0, term: search.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
        if !draft.wrappedValue.selection.order.isEmpty && draft.wrappedValue.directCount != draft.wrappedValue.groups.count {
            Text("请取消「跟随原 VPN」的指定，在首页设置走法。").foregroundStyle(SplitStyle.amber)
        } else if draft.wrappedValue.directCount == 0 && !draft.wrappedValue.ready {
            Text("至少要有一个应用不走 VPN。").foregroundStyle(SplitStyle.amber)
        } else {
            Text(search.isEmpty
             ? L("每个应用至少选一项。选择只保存在这台 Mac，每次开启都会重新核对签名。")
             : L("筛选只改变显示。「仅选匹配项」会替换该应用的选择，其他应用已选的组件仍然保留。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func confirm() {
        guard let review, review.ready else { return }
        do {
            // Bound the serialized request even at the widest possible interface index.
            _ = try review.plan(interfaceIndex: UInt32(Int32.max))
            try review.remember(in: .standard)
            saved()
            dismiss()
        } catch {
            self.error = (error as? ApplicationSplitFailure)?.message ?? L("未能保存本机组件选择。")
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
                Picker("处理方式", selection: $group.delivery) {
                    Text("不走 VPN").tag(ApplicationFlowPlan.Delivery.direct)
                    Text("跟随原 VPN").tag(ApplicationFlowPlan.Delivery.system)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityLabel(group.title + L("的处理方式"))
            }
            Text(group.owner + (group.team.map { "  ·  " + $0 } ?? L("  ·  仅核验主程序")))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if group.versions.count > 1 {
                DisclosureGroup(L("已核验 \(group.versions.count) 个版本")) {
                    ForEach(group.versions, id: \.self) { Text($0).font(.callout) }
                }
            }
            HStack {
                if term.isEmpty {
                    Button("仅主程序") { group.chosen = Set(group.candidates.filter { $0.kind == "main" }) }
                    Button("建议") { group.chosen = Set(group.candidates.filter(\.suggested)) }
                    Button("全部") { group.chosen = Set(group.candidates) }
                } else {
                    Button(L("仅选匹配项 (\(visible.count))")) { group.chosen = Set(visible) }.disabled(visible.isEmpty)
                }
            }
            .controlSize(.small)
            if group.excluded > 0 {
                Text(L("另有 \(group.excluded) 个组件未通过核验，未纳入。")).font(.caption).foregroundStyle(SplitStyle.amber)
            }
            if group.chosen.isEmpty {
                Text("请重新选择组件").font(.caption).foregroundStyle(SplitStyle.amber)
            }
            if visible.isEmpty { Text("没有匹配的组件").foregroundStyle(.secondary) }
            ForEach(visible, id: \.self) { component in
                Toggle(isOn: Binding(get: { group.chosen.contains(component) }, set: { value in
                    let sameRole = group.candidates.filter {
                        component.kind == "main" ? $0.kind == "main" : ApplicationReview.Key($0) == ApplicationReview.Key(component)
                    }
                    if value { group.chosen.formUnion(sameRole) } else { group.chosen.subtract(sameRole) }
                })) {
                    HStack {
                        Text(component.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(component.kind == "main" ? L("主程序") : component.kind.uppercased())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.checkbox).help(component.identifier)
            }
        }.padding(12).background(SplitStyle.background, in: .rect(cornerRadius: 10))
    }
}
#endif
