// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore

/// How much of a list is switched on.
struct SplitCounts: Equatable {
    var applications = 0
    var targets = 0
    /// Including what is switched off.
    var total = 0

    init(applications: Int = 0, targets: Int = 0, total: Int = 0) {
        self.applications = applications; self.targets = targets; self.total = total
    }
    init(_ profile: ExternalSavedProfile?) {
        let enabled = profile?.enabledRules ?? []
        applications = enabled.count { $0.kind == .application }
        targets = enabled.count - applications
        total = profile?.rules.count ?? 0
    }
    var enabled: Int { applications + targets }
    var text: String {
        [applications > 0 ? "\(applications) 个应用" : nil, targets > 0 ? "\(targets) 个 IP 或网站" : nil]
            .compactMap(\.self).joined(separator: "、")
    }
}

/// Everything the window and the menu bar say about the state, in one place: what it is,
/// what follows from it, and what a press on the switch does.
struct SplitSummary: Equatable {
    enum Tone { case off, busy, on, attention }
    enum Press { case none, turnOn, turnOff }
    var title: String
    var detail: String
    var tone = Tone.off
    var press = Press.none
    /// Offers to check and remove what the last run left.
    var recovers = false
    /// The position of the switch follows the wish, also while it is still opening.
    var isOn: Bool { press == .turnOff }

    static func removal(finished: Bool) -> Self {
        finished ? .init(title: "已卸载", detail: "退出后，把「应用程序」里的 VPN Splitter 拖到废纸篓。")
            : .init(title: "正在卸载", detail: "请等它做完。", tone: .busy)
    }

    /// After a login, before anything can start.
    static func resuming(managed: Bool) -> Self {
        .init(title: "正在恢复", detail: managed ? "网络可用后自动连接，不用再点。" : "正在继续上次开着的分流，不用再点。", tone: .busy, press: .turnOff)
    }

    static func external(_ state: SplitSwitch.State, _ counts: SplitCounts, ready: Bool = true) -> Self {
        switch state {
        case .off:
            if counts.total == 0 { return .init(title: "先添加不走 VPN 的应用或网站", detail: "加好后打开开关，其他流量继续走原来的 VPN。") }
            if counts.enabled == 0 { return .init(title: "未开启", detail: "清单里的项目都关着，请至少打开一个。") }
            return .init(title: "未开启", detail: "开启后，\(counts.text)不走 VPN。", press: ready ? .turnOn : .none)
        case .asking:
            return .init(title: "等你允许系统权限", detail: "只需要一次。允许后会自动继续，不用再点。", tone: .busy, press: .turnOff)
        case .opening:
            let detail = counts.applications > 0 ? "通常几秒钟。macOS 询问代理配置时，请点「允许」，只需要一次。" : "正在核对网络，通常几秒钟。"
            return .init(title: "正在开启", detail: detail, tone: .busy, press: .turnOff)
        case .on:
            return .init(title: "已开启", detail: "\(counts.text)不走 VPN。", tone: .on, press: .turnOff)
        case .paused(let reason):
            let (title, detail) = switch reason {
            case .sleep: ("已暂停", "这台 Mac 唤醒后自动恢复。")
            case .vpn: ("等待原来的 VPN", "请在它的应用里连接。连上后自动继续，不用再点。")
            case .network: ("网络有变化", "正在等网络稳定，稳定后自动恢复。")
            case .applying: ("正在换成新的清单", "马上恢复。有改动的部分，正在进行的直接连接会断开一次。")
            }
            return .init(title: title, detail: detail, tone: .busy, press: .turnOff)
        case .closing:
            return .init(title: "正在关闭", detail: "正在撤销临时设置。", tone: .busy)
        case .recovery:
            return .init(title: "上次没有正常关闭", detail: "可能还留有临时设置。清理后才能重新开启，不会断开原来的 VPN。",
                         tone: .attention, recovers: true)
        }
    }

    static func managed(_ phase: ManagedConnection.Phase, _ mode: SplitRuleMode, _ counts: SplitCounts,
                          answered: Bool, unanswered: Bool, ready: Bool) -> Self {
        switch phase {
        case .idle:
            if !ready, mode != .wireGuardBypass {
                let what = mode.listsApplications ? "应用" : "网站或 IP"
                return .init(title: "先\(counts.total == 0 ? "添加" : "打开")要走 VPN 的\(what)", detail: mode.consequence)
            }
            return .init(title: "未连接", detail: "连接后，" + mode.consequence, press: ready ? .turnOn : .none)
        case .preparing: return .init(title: "正在准备", detail: "正在核对配置和网络。", tone: .busy, press: .turnOff)
        case .authorizing:
            return .init(title: "等你允许系统权限", detail: "只需要一次。允许后会自动继续，不用再点。", tone: .busy, press: .turnOff)
        case .connecting: return .init(title: "正在连接", detail: "通常几秒钟。", tone: .busy, press: .turnOff)
        case .connected:
            if unanswered {
                return .init(title: "服务器没有回应", detail: "走 VPN 的流量暂时不通。请确认配置仍然有效，并且当前网络没有拦截 VPN。",
                             tone: .attention, press: .turnOff)
            }
            return .init(title: answered ? "已连接" : "等服务器回应", detail: mode.consequence, tone: answered ? .on : .busy, press: .turnOff)
        case .waiting: return .init(title: "正在重新连接", detail: "网络或服务器恢复后自动继续，不用再点。", tone: .busy, press: .turnOff)
        case .stopping: return .init(title: "正在断开", detail: "正在恢复直接连接。", tone: .busy)
        }
    }
}
#endif
