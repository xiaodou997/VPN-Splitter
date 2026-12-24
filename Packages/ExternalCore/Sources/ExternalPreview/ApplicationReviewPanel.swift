// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI
import ExternalCore
import ExternalFlowWire

struct ApplicationReviewPanel: View {
    let workspace: ExternalProfileWorkspace
    let start: ((ApplicationReview) throws -> Void)?
    var inspectionOnly = false
    @StateObject private var inspection = ApplicationInspectionModel()
    @Environment(\.dismiss) private var dismiss
    @State private var review: ApplicationReview?
    @State private var search = ""
    @State private var error: String?
    @State private var attempt = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SplitHeading(symbol: "square.stack.3d.up", title: inspectionOnly ? "反向分流检查" : "分配应用与组件")
            if let binding = Binding($review) {
                editor(binding)
            } else {
                Spacer()
                if error == nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(inspectionOnly ? "正在核对已保存应用的签名和组件…" : "正在核对已启用应用的签名和组件…")
                    }.frame(maxWidth: .infinity)
                }
                Spacer()
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                if let review {
                    if review.direction == .bypass {
                        Text("直连 \(review.directCount) · 原网络 \(review.groups.count - review.directCount) · \(review.total) 个组件")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("已选 \(review.total) 个组件").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(inspectionOnly ? "关闭" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if review == nil && error != nil {
                    Button("重新扫描") { error = nil; attempt = UUID() }
                } else if let review, review.direction == .include {
                    if inspection.state == .checking {
                        ProgressView().controlSize(.small)
                        Button("取消检查") { inspection.invalidate() }
                    } else {
                        Button(inspection.report == nil ? "检查系统规则" : "重新检查") {
                            inspection.check(review)
                        }.buttonStyle(SplitPrimaryStyle()).disabled(!review.complete)
                    }
                } else if !inspectionOnly {
                    Button(start == nil ? "记住分组" : "确认开启分流") { confirm() }
                        .buttonStyle(SplitPrimaryStyle()).disabled(review?.ready != true)
                }
            }
        }
        .padding(21).frame(width: 600, height: 510).background(SplitStyle.paper)
        .onChange(of: review?.groups) { clearInspection() }
        .onChange(of: review?.direction) { clearInspection(); search = "" }
        .onChange(of: workspace) {
            review = nil
            clearInspection()
            attempt = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .splitNetworkChanged)) { _ in inspection.invalidate() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in inspection.invalidate() }
        .onDisappear { inspection.invalidate() }
        .task(id: attempt) {
            do {
                var snapshot = try await ApplicationSelection(workspace, inspectionOnly: inspectionOnly).inventory()
                try Task.checkCancellation()
                try snapshot.restore(from: .standard)
                review = snapshot
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? ApplicationSplitFailure)?.message ?? "扫描未完成，请减少应用数量后重试。"
            }
        }
    }

    @ViewBuilder private func editor(_ draft: Binding<ApplicationReview>) -> some View {
        if !inspectionOnly {
            HStack {
                Picker("分流方向", selection: draft.direction) {
                    Text("清单内分流").tag(ApplicationReview.Direction.bypass)
                    Text("全局反向 · 仅检查").tag(ApplicationReview.Direction.include)
                }.pickerStyle(.segmented).labelsHidden()
                Spacer()
                if draft.wrappedValue.direction == .bypass && draft.wrappedValue.groups.count > 1 {
                    Button("交换两组", systemImage: "arrow.left.arrow.right") {
                        draft.wrappedValue.exchangeGroups()
                    }.disabled(!draft.wrappedValue.canExchange || !search.isEmpty)
                }
            }
        }
        if draft.wrappedValue.direction.available {
            Text("直连组尝试绕过 VPN。原网络组只统计命中，仍由系统选路。未勾选的组件和清单外应用不变。")
                .foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            if start != nil {
                Toggle("按需网卡路由试验 · 需先在终端启动签名执行器", isOn: draft.useScope)
                if draft.wrappedValue.useScope {
                    Text("约 108 秒后停止，限 48 个公网地址。目标会交给本机执行器，其他绑定同一网卡的程序也可能使用临时路由。")
                        .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
                Text("开启前直连 223.5.5.5:443，对方可见来源 IP。检查失败不开启。连续 5 条失败且近期无回包时自动停止，新连接沿用原网络。")
                    .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            inspectionStatus
        }
        TextField("按名称或签名标识筛选组件", text: $search).textFieldStyle(.roundedBorder)
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(draft.groups) { group in
                    ApplicationComponentGroup(group: group, term: search.trimmingCharacters(in: .whitespacesAndNewlines),
                                              assigning: draft.wrappedValue.direction == .bypass,
                                              scope: inspection.report?.scopes[group.wrappedValue.id])
                }
            }
        }
        if draft.wrappedValue.direction == .include {
            Text("仅在内存中比较自有 VPN 规则。不会开启分流、修改系统设置或保存此次勾选。")
                .font(.caption).foregroundStyle(.secondary)
        } else if draft.wrappedValue.directCount == 0 {
            Text("全部沿用原网络，无需开启分流。至少指定一个直连应用。").foregroundStyle(SplitStyle.amber)
        } else {
            Text(search.isEmpty
             ? "每个应用至少选一项。分组只保存在本机，开启前重新核验。仅限新建 IPv4 连接。"
             : "筛选只改变显示。「仅选匹配项」会替换该应用的选择，其他应用已选的组件仍然保留。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func clearInspection() {
        inspection.invalidate()
        if review != nil { error = nil }
    }

    @ViewBuilder private var inspectionStatus: some View {
        switch inspection.state {
        case .idle:
            SplitNotice(text: "目标是选中组件走 VPN，其余直连。可检查系统规则能否表达选择，以及当前网络的限制。")
        case .checking:
            SplitNotice(text: "正在复核签名、系统应用规则与当前 IPv4 路径…")
        case .checked(let result):
            SplitNotice(text: result.baseline.explanation + " 已在内存核对 \(result.scopes.count) 个应用。当前无法开启反向分流。", warning: true)
        case .failed(let reason):
            SplitNotice(text: reason, warning: true)
        case .expired:
            SplitNotice(text: "检查结果已过期，请重新检查当前网络。")
        }
    }

    private func confirm() {
        guard let review, review.ready else { return }
        do {
            // Bound the serialized request even at the widest possible interface index.
            _ = try review.plan(interfaceIndex: UInt32(Int32.max))
            try review.remember(in: .standard)
            try start?(review)
            dismiss()
        } catch {
            self.error = (error as? ApplicationSplitFailure)?.message ?? "未能保存本机组件选择。"
        }
    }
}

private struct ApplicationComponentGroup: View {
    @Binding var group: ApplicationReview.Group
    let term: String
    let assigning: Bool
    let scope: ApplicationRouteInspection.Scope?

    var body: some View {
        let visible = group.matching(term)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(group.title).fontWeight(.semibold).lineLimit(1)
                Text("\(group.chosen.count)/\(group.candidates.count)").foregroundStyle(.secondary)
                Spacer()
                if assigning {
                    Picker("处理方式", selection: $group.delivery) {
                        Text("尝试直连").tag(ApplicationFlowPlan.Delivery.direct)
                        Text("原网络").tag(ApplicationFlowPlan.Delivery.system)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityLabel(group.title + "的处理方式")
                }
            }
            Text(group.owner + (group.team.map { "  ·  " + $0 } ?? "  ·  仅核验主程序"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            HStack {
                if term.isEmpty {
                    Button("仅主程序") { group.chosen = Set(group.candidates.prefix(1)) }
                    Button("建议") { group.chosen = Set(group.candidates.filter(\.suggested)) }
                    Button("全部") { group.chosen = Set(group.candidates) }
                } else {
                    Button("仅选匹配项 (\(visible.count))") { group.chosen = Set(visible) }.disabled(visible.isEmpty)
                }
            }
            .controlSize(.small)
            if let scope {
                switch scope {
                case .includesSpawnedTools:
                    Text("包含主程序时，系统规则还可能覆盖它启动的其他工具，无法限定到勾选项。")
                        .font(.callout).foregroundStyle(SplitStyle.amber).fixedSize(horizontal: false, vertical: true)
                case .toolsOnly(let count):
                    Text("已读回 \(count) 个工具条件，实际启动关系与出口仍待验证。")
                        .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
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
