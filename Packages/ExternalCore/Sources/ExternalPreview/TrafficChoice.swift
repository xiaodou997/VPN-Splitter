// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import ExternalCore
import ProviderConfiguration

/// Which VPN. One at a time (ADR-EX-UI-05).
enum SplitSource: String, CaseIterable {
    /// The VPN of another application, which this app neither connects nor disconnects.
    case app, openVPN, wireGuard
    var name: String { kind?.name ?? "VPN 应用" }
    var kind: ManagedProtocol? {
        switch self { case .app: nil; case .openVPN: .openVPN; case .wireGuard: .wireGuard }
    }
    var fileExtension: String { self == .wireGuard ? ".conf" : ".ovpn" }
    init(_ kind: ManagedProtocol) { self = kind == .wireGuard ? .wireGuard : .openVPN }
}

/// The three places of the switch.
enum SplitPosition: String, CaseIterable {
    case off, except, only
    init(_ way: SplitWay) { self = way == .except ? .except : .only }
    var way: SplitWay? { switch self { case .off: nil; case .except: .except; case .only: .only } }
    var name: String { switch self { case .off: "关闭"; case .except: "全局 VPN"; case .only: "局部 VPN" } }
}

/// What a list selects.
enum SplitKind: String, CaseIterable {
    case application, site, address
    var name: String { switch self { case .application: "应用"; case .site: "网站"; case .address: "IP" } }
    var symbol: String { switch self { case .application: "square.grid.2x2"; case .site: "globe"; case .address: "server.rack" } }
    init(_ kind: ExternalSavedRuleKind) { self = kind == .application ? .application : kind == .ipCIDR ? .address : .site }
}

/// What of a list a VPN can carry out now. The rest stays in the list and is shown as such.
struct SplitEffect: Equatable {
    var rules: [ExternalSavedRule]
    /// Applications that a VPN from a file cannot leave out yet. They go on using it.
    var left: [ExternalSavedRule] = []

    init(_ list: [ExternalSavedRule], _ way: SplitWay, _ source: SplitSource) {
        let on = list.filter(\.enabled)
        if source != .app, way == .except { rules = on.filter { $0.kind != .application }; left = on.filter { $0.kind == .application } }
        else { rules = on }
    }
    var applications: Bool { rules.contains { $0.kind == .application } }
    var targets: Bool { rules.contains { $0.kind != .application } }
    /// The same entries in another order, or as other entries, change nothing.
    var key: Set<[String]> { Set(rules.map { [$0.kind.rawValue, $0.applicationIdentifier ?? $0.target] }) }
}

/// The words for what a list means, in one place: every screen says it the same way.
extension SplitWay {
    var name: String { SplitPosition(self).name }
    /// What happens to the entries.
    var entry: String { self == .except ? "不走 VPN" : "走 VPN" }
    func consequence(_ count: Int) -> String {
        switch self {
        case .except: count == 0 ? "全部流量都走 VPN" : "选中的 \(count) 项直接连接，其他都走 VPN"
        case .only: "选中的 \(count) 项走 VPN，其他都直接连接"
        }
    }
}
extension ManagedTrafficScope {
    init(_ way: SplitWay, applications: Bool) { self = way == .except ? .unlisted : applications ? .applications : .listed }
}
extension ManagedConnectionMetadata {
    /// Some files give access to a few addresses only.
    var takesEverything: Bool { (try? review(targets: "", scope: .unlisted)) != nil }
}
#endif
