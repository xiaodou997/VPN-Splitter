// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ProviderConfiguration

/// The words for what a list means, in one place: every screen says it the same way, and
/// each sentence names both what is selected and what happens to the rest.
extension SplitRuleMode {
    var scope: ManagedTrafficScope {
        switch self {
        case .wireGuardBypass: .unlisted
        case .wireGuardApplications: .applications
        case .external, .wireGuard: .listed
        }
    }
    var choice: String {
        switch self {
        case .external: "选中的不走 VPN"
        case .wireGuard: "只有选中的网站和 IP 走 VPN"
        case .wireGuardBypass: "所有流量都走 VPN，选中的除外"
        case .wireGuardApplications: "只有选中的应用走 VPN"
        }
    }
    var consequence: String {
        switch self {
        case .external: "选中的直接连接，其他流量跟随原 VPN。"
        case .wireGuard: "选中的网站和 IP 走 VPN，其他流量直接连接。"
        case .wireGuardBypass: "选中的网站和 IP 直接连接，其他流量走 VPN。"
        case .wireGuardApplications: "选中的应用走 VPN，其他应用直接连接。"
        }
    }
    /// The list in two lines: what happens to its entries, and to everything else.
    var heading: (entries: String, others: String) {
        switch self {
        case .external: ("不走 VPN", "其他流量继续走原来的 VPN。")
        case .wireGuard: ("走 VPN", "其他流量直接连接。")
        case .wireGuardBypass: ("不走 VPN", "其他流量都走 VPN。")
        case .wireGuardApplications: ("走 VPN", "其他应用直接连接。")
        }
    }
    var scopeDetail: String {
        switch self {
        case .external: ""
        case .wireGuard: "只有选中的网站和 IP 走 VPN，对所有应用生效，其他流量直接连接。网站的地址每分钟更新一次，同一 IP 上的其他网站也会走 VPN。VPN 提供 DNS 时，只用它来查清单里的网站。"
        case .wireGuardBypass: "除选中的网站和 IP 外，其他流量都走 VPN，对所有应用生效。本地网络保持直连。网站的地址每分钟更新一次，同一 IP 上的其他网站也会直接连接。VPN 提供 DNS 时，域名解析也走 VPN。"
        case .wireGuardApplications: "只有选中的应用走 VPN，包括它自带的组件和它启动的工具。这些应用访问任何地址都走 VPN，其他应用直接连接。断开后，选中的应用恢复直接连接。"
        }
    }
    /// The ways that a VPN of another application cannot offer.
    static let needsConnection: [Self] = [.wireGuardApplications, .wireGuard]
    /// The programs are the list itself.
    var listsApplications: Bool { self == .wireGuardApplications }
}

/// What the user reads before something that is on makes room for a change.
extension SplitProduct.Change {
    func title(managed: Bool) -> String { managed ? "需要先断开 VPN" : "需要先关闭分流" }
    func detail(managed: Bool) -> String {
        let off = managed ? "断开后" : "关闭后"
        return switch self {
        case .use(let draft): off + "换成「\(draft?.name ?? "已有的 VPN 应用")」。看一下清单，再打开开关。"
        case .way(let mode, _): off + "换成「\(mode.choice)」。看一下清单，再打开开关。"
        case .open(.account): off + "就可以修改账号和密码。"
        case .open(.connections): off + "就可以更改保存的连接。"
        case .open: off + "就可以添加配置文件。"
        }
    }
    func button(managed: Bool) -> String {
        let off = managed ? "断开" : "关闭"
        return if case .open = self { off + "并继续" } else { off + "并更换" }
    }
}
#endif
