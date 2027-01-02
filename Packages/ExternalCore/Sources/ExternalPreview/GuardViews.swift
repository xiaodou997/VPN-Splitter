// SPDX-License-Identifier: MIT
#if os(macOS)
import SwiftUI

struct GuardTag: View {
    let state: GuardRowState
    let action: () -> Void
    var body: some View {
        let unavailable = state == .none || state == .unsupported
        Button(action: action) {
            Image(systemName: state.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(state.color).frame(width: 42, height: 28)
                .background(state.color.opacity(unavailable ? 0 : 0.11), in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(state.color.opacity(unavailable ? 0 : 0.17)))
                .frame(width: 48, height: 44).contentShape(.rect)
        }.buttonStyle(.plain).disabled(unavailable)
            .help(state.label).accessibilityLabel(state.label)
            .accessibilityHint(unavailable || state == .open ? "" : L("点击解锁"))
    }
}

struct GuardBanner: View {
    @ObservedObject var model: SplitGuard
    let settings: () -> Void
    var body: some View {
        let tone = model.issue != nil ? Color.red : (SplitGuard.native && model.master && model.count > 0 ? model.currentStage.color : SplitStyle.muted)
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
            Text(model.summary).lineLimit(2)
            Spacer()
            Button("管理保护", action: settings).buttonStyle(.link)
        }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(tone)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(tone.opacity(0.08), in: .rect(cornerRadius: 9))
    }
}

struct GuardSettings: View {
    @ObservedObject var model: SplitGuard
    @State private var confirming = false
    @State private var requested = false
    var body: some View {
        SplitSettingsGroup(name: L("断线保护")) {
            SplitSettingsRow(title: L("断线保护试用"), detail: model.summary) {
                Toggle(isOn: Binding(get: { model.master }, set: { requested = $0; confirming = true })) { EmptyView() }
                    .toggleStyle(SplitSwitchStyle()).accessibilityLabel("断线保护").disabled(model.busy)
            }
            Divider()
            SplitSettingsRow(title: L("新增代理规则默认上锁"), detail: L("仅适用于 VPN 应用中的应用和 IPv4 规则。")) {
                Toggle(isOn: $model.automatic) { EmptyView() }.toggleStyle(SplitSwitchStyle())
                    .accessibilityLabel("新增代理规则默认上锁")
            }
            if SplitGuard.native {
                Text("试用清单单独保存，不会覆盖原版清单。退出后过滤仍会保留。")
                    .font(.caption).foregroundStyle(SplitStyle.muted)
            }
            if model.issue != nil {
                HStack {
                    Button("重试") { if model.master { model.refresh() } else { requested = true; confirming = true } }
                    Button("移除过滤配置") { requested = false; confirming = true }
                }.disabled(model.busy)
            }
        }.alert(!requested ? L("关闭断线保护？") : L("开启断线保护试用？"), isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("继续") { model.setMaster(requested) }
        } message: {
            Text(!SplitGuard.native ? L("断线保护预览 · 仅保存选择，不阻断网络") : !requested ?
                 L("小锁设置会保留，原来受保护的连接可能直连。") :
                 L("仅限隔离测试。可能阻断无关连接，也可能漏掉已有连接。过滤配置退出后仍保留。请准备好本机恢复方式。"))
        }
    }
}
#endif
