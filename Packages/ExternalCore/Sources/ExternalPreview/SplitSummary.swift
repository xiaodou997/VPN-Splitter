// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore

/// Something that was on ended without a press, in the words of a notification (ADR-EX-UI-06).
/// Others may read those on a locked screen, so they never have the reason, which can name a website.
struct SplitStop: Equatable {
    let source: SplitSource
    let title: String
    let text: String
    private static var more: String { L("点这里看原因。") }

    /// The VPN from a file. Not `clean`: macOS did not confirm that everything is undone.
    static func vpn(_ source: SplitSource, clean: Bool) -> Self {
        .init(source: source, title: L("VPN 已断开"), text: (clean ? L("现在直接连接，不走 VPN。") : L("有些设置可能没有撤销，上网可能不正常。")) + more)
    }
    /// What went around the VPN of another application.
    static var guardFailed: Self { .init(source: .app, title: L("断线保护"), text: L("无法确认保护，连接可能直连")) }
    static var guardBlocked: Self { .init(source: .app, title: L("VPN 路径不可用"), text: L("试用中，过滤器已确认阻断策略")) }
    static var split: Self { .init(source: .app, title: L("分流已停止"), text: L("清单里的项目现在跟随原来的 VPN。") + more) }
    static var recovery: Self { .init(source: .app, title: L("分流没有正常关闭"), text: L("可能还留有临时设置。点这里检查并清理。")) }
    /// `what` ended, everything else goes on.
    static func part(_ what: String, _ source: SplitSource, _ way: SplitWay) -> Self {
        let now = source == .app ? L("它们现在跟随原来的 VPN，其他项目不受影响。") : way == .except ? L("它们现在走 VPN。VPN 没有断开。") : L("它们现在直接连接，不走 VPN。VPN 没有断开。")
        return .init(source: source, title: what + L("的分流已停止"), text: now + more)
    }
}

/// Everything the window and the menu bar say about the state, in one place: what it is,
/// what follows from it, and what each side of the picture carries.
struct SplitSummary: Equatable {
    enum Tone { case off, busy, on, attention }
    var title: String
    var detail: String
    var tone = Tone.off
    /// What uses the VPN, and what does not. Nil when there is nothing to say about it.
    var vpn: String?
    var direct: String?
    /// Offers to check and remove what the last run left.
    var recovers = false

    static var everything: String { L("全部流量") }
    static var others: String { L("其他所有流量") }
    static func ordered(_ count: Int, direct: Int, ready: Bool, external: Bool, dual: Bool) -> Self {
        let coverage = external && !dual ? "IPv4" : "TCP / UDP"
        return .init(title: ready ? L("分流已开启") : L("规则尚未生效"),
                     detail: ready ? L("已下发 \(count) 条规则 · \(coverage)") : L("请检查分流权限和当前连接"),
                     tone: ready ? .on : .attention, vpn: ready ? L("\(count - direct) 条走 VPN 的规则") : L("待确认"),
                     direct: ready ? L("\(direct) 条直连规则") : L("待确认"))
    }
    private static func selected(_ count: Int) -> String { L("选中的 \(count) 项") }
    private static func sides(_ way: SplitWay, _ count: Int) -> (vpn: String, direct: String) {
        way == .except ? (count == 0 ? everything : others, count == 0 ? L("没有流量") : selected(count)) : (selected(count), others)
    }
    private static func on(_ way: SplitWay, _ count: Int, _ title: String, _ detail: String, _ tone: Tone) -> Self {
        let sides = sides(way, count)
        return .init(title: title, detail: detail, tone: tone, vpn: sides.vpn, direct: sides.direct)
    }

    static func removal(finished: Bool) -> Self {
        finished ? .init(title: L("已卸载"), detail: L("退出后，把「应用程序」里的 VPN Splitter 拖到废纸篓。"))
            : .init(title: L("正在卸载"), detail: L("请等它做完。"), tone: .busy)
    }
    static var recovery: Self { .init(title: L("上次没有正常关闭"), detail: L("可能还留有临时设置。清理后才能重新打开，不会断开原来的 VPN。"), tone: .attention, recovers: true) }
    /// After a login, before anything can start.
    static func resuming(managed: Bool) -> Self {
        .init(title: L("正在恢复"), detail: managed ? L("网络可用后自动连接，不用再点") : L("正在继续上次开着的分流，不用再点"), tone: .busy)
    }
    static func changing(_ way: SplitWay) -> Self { .init(title: L("正在切换到「\(way.name)」"), detail: L("先关闭原来的，再打开"), tone: .busy) }
    static func file(_ source: SplitSource, other: SplitSource?) -> Self {
        .init(title: L("添加 \(source.name) 配置文件"), detail: other.map { L("正在使用 \($0.name)，不受影响") } ?? L("添加后，可以选择「\(SplitWay.except.name)」或「\(SplitWay.only.name)」"))
    }
    /// Another one is on.
    static func other(_ other: SplitSource, _ shown: SplitSource) -> Self {
        .init(title: L("已关闭"), detail: other == .app ? L("正在使用 VPN 应用。要在这里打开，先在原来的 VPN 应用里断开") : L("正在使用 \(other.name)，在这里打开会先关闭它"),
              vpn: L("没有使用"), direct: L("没有使用"))
    }

    static func external(_ state: SplitSwitch.State, _ effect: SplitEffect, dual: Bool = false) -> Self {
        let way = SplitWay.except, count = effect.rules.count
        switch state {
        case .off, .recovery:
            return .init(title: L("分流已关闭"), detail: L("没有分流，网络保持原来的走法"), vpn: L("由原应用决定"), direct: L("没有流量"))
        case .asking: return on(way, count, L("等你允许系统权限"), L("只需要一次。允许后会自动继续，不用再点"), .busy)
        case .opening:
            return on(way, count, L("正在打开"), effect.applications || effect.regions ? L("通常几秒钟。macOS 询问代理配置时，请点「允许」，只需要一次") : L("正在核对网络，通常几秒钟"), .busy)
        case .on:
            if dual {
                return .init(title: way.name, detail: L("已下发 \(count) 项规则，IPv6 已开启"), tone: .on,
                             vpn: L("其他流量跟随系统"), direct: selected(count))
            }
            return .init(title: way.name, detail: L("选中的 \(count) 项直连，仅分流 IPv4"), tone: .on,
                         vpn: L("其他 IPv4 流量"), direct: selected(count))
        case .paused(let reason):
            let (title, detail) = switch reason {
            case .sleep: (L("已暂停"), L("这台 Mac 唤醒后自动恢复"))
            case .vpn: (L("等原来的 VPN 连上"), L("请在它的应用里连接。连上后自动继续，不用再点"))
            case .network: (L("网络有变化"), L("正在等网络稳定，稳定后自动恢复"))
            case .applying: (L("正在换成新的清单"), L("马上恢复。有改动的部分，正在进行的直接连接会断开一次"))
            }
            return .init(title: title, detail: detail, tone: .busy, vpn: reason == .vpn ? L("没有连接") : L("暂停"), direct: reason == .vpn ? everything : L("暂停"))
        case .closing: return .init(title: L("正在关闭"), detail: L("正在撤销临时设置"), tone: .busy)
        }
    }

    static func managed(_ phase: ManagedConnection.Phase, _ way: SplitWay, _ count: Int, answered: Bool, unanswered: Bool) -> Self {
        switch phase {
        case .idle: return .init(title: L("已关闭"), detail: L("没有连接，网络和平时一样"), vpn: L("没有连接"), direct: everything)
        case .preparing: return on(way, count, L("正在准备"), L("正在核对配置和网络"), .busy)
        case .authorizing: return on(way, count, L("等你允许系统权限"), L("只需要一次。允许后会自动继续，不用再点"), .busy)
        case .connecting: return on(way, count, L("正在连接"), L("通常几秒钟"), .busy)
        case .connected:
            if unanswered { return on(way, count, L("服务器没有回应"), L("走 VPN 的流量暂时不通。请确认配置仍然有效，当前网络没有拦截 VPN"), .attention) }
            return on(way, count, answered ? way.name : L("等服务器回应"), way.consequence(count), answered ? .on : .busy)
        case .waiting: return on(way, count, L("正在重新连接"), L("网络或服务器恢复后自动继续，不用再点"), .busy)
        case .stopping: return .init(title: L("正在断开"), detail: L("正在恢复直接连接"), tone: .busy)
        }
    }
}
#endif
