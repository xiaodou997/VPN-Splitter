// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import ExternalCore
import ProviderConfiguration

/// Which VPN. One at a time (ADR-EX-UI-05).
enum SplitSource: String, CaseIterable {
    /// The VPN of another application, which this app neither connects nor disconnects.
    case app, openVPN, wireGuard
    var name: String { kind?.name ?? L("VPN 应用") }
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
    var name: String { switch self { case .off: L("关闭"); case .except: L("默认 VPN"); case .only: L("默认直连") } }

    /// The title describes unlisted traffic. The subtitle describes what the list changes.
    func detail(for source: SplitSource) -> String {
        switch self {
        case .off: source == .app ? L("不分流") : L("不连接")
        case .except: L("选中的直连")
        case .only: L("选中的走 VPN")
        }
    }
}

/// What a list selects.
enum SplitKind: String, CaseIterable {
    case application, site, address, region, geoSite
    var name: String { switch self { case .application: L("应用"); case .site: L("网站"); case .address: "IP"; case .region: L("地区"); case .geoSite: L("网站分类") } }
    var symbol: String {
        switch self { case .application: "square.grid.2x2"; case .site: "globe"; case .address: "server.rack"; case .region: "map"; case .geoSite: "square.stack.3d.up" }
    }
    init(_ kind: ExternalSavedRuleKind) {
        self = switch kind { case .application: .application; case .ipCIDR, .ipCIDR6: .address; case .region: .region; case .geoSite: .geoSite; default: .site }
    }
    /// What the proxy carries out of these, as a sentence names it.
    static func proxied(_ rules: [ExternalSavedRule]) -> String {
        [SplitKind.application, .region, .geoSite].filter { kind in rules.contains { SplitKind($0.kind) == kind } }.map(\.name).joined(separator: L("和"))
    }
}

/// What of a list a VPN can carry out now. The rest stays in the list and is shown as such.
struct SplitEffect: Equatable {
    let ordered: Bool
    let rules: [ExternalSavedRule]
    /// The applications and regions go around the tunnel of a file or into it (ADR-MG-APP-01).
    /// Otherwise the system or the split next to another VPN decides about them.
    let relays: Bool

    init(_ list: [ExternalSavedRule], _ way: SplitWay, _ source: SplitSource) {
        rules = list.filter(\.enabled)
        ordered = SplitList(rules: rules).needsOrdering(way)
        relays = source != .app && (ordered || way == .except || rules.contains { $0.kind != .application })
    }
    var applications: Bool { rules.contains { $0.sourceApp != nil } }
    var regions: Bool { rules.contains { $0.kind == .region } }
    /// Websites and addresses, which become routes.
    var targets: Bool { !ordered && rules.contains { !$0.kind.isProxied } }
    /// What a connection is made for. The same entries in another order, or as other entries,
    /// change nothing, and neither do applications and regions that follow the list by themselves.
    var key: Set<[String]> { Set(rules.filter { !relays || !$0.kind.isProxied }.map(Self.key)) }
    func scope(_ way: SplitWay) -> ManagedTrafficScope { way == .except ? .unlisted : targets ? .listed : ordered || regions ? .relayed : .applications }
    static func key(_ rule: ExternalSavedRule) -> [String] { [rule.kind.rawValue, rule.applicationIdentifier ?? rule.target] }
}

/// The words for what a list means, in one place: every screen says it the same way.
extension SplitWay {
    var name: String { SplitPosition(self).name }
    /// What happens to the entries.
    var entry: String { self == .except ? L("不走 VPN") : L("走 VPN") }
    func consequence(_ count: Int) -> String {
        switch self {
        case .except: count == 0 ? L("全部流量都走 VPN") : L("选中的 \(count) 项直接连接，其他都走 VPN")
        case .only: L("选中的 \(count) 项走 VPN，其他都直接连接")
        }
    }
}
extension ManagedConnectionMetadata {
    /// Some files give access to a few addresses only.
    var takesEverything: Bool { (try? review(targets: "", scope: .unlisted)) != nil }
}
#endif
