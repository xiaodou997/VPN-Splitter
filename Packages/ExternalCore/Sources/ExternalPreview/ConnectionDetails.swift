// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import ExternalCore
import ProviderConfiguration
import Foundation

/// What the window shows of a connection made from a file (ADR-MG-INFO-01).
struct ConnectionDetails: Equatable {
    var server: String?
    /// The first answer of the server. A reconnection does not start it again.
    let since: Date
    var traffic = ManagedTraffic()

    /// The extension knows a server by its place in the file; its name stays in the app.
    /// WireGuard says no place, because it uses every server of the file at once.
    static func server(_ draft: ProfileDraft, place: Int?) -> String? {
        var seen: Set<String> = []
        if let servers = draft.openVPN?.servers {
            if let place { return servers.indices.contains(place) ? servers[place].host : nil }
            return Set(servers.map(\.host)).count == 1 ? servers.first?.host : nil
        }
        let used = draft.wireGuard?.peers.filter { $0.allowedIPs.contains { !$0.isIPv6 } } ?? []
        let hosts = used.compactMap { $0.endpoint?.host }.filter { seen.insert($0).inserted }
        guard let first = hosts.first else { return nil }
        return hosts.count == 1 ? first : L("\(first) 等 \(hosts.count) 台")
    }
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60, hours = minutes / 60, days = hours / 24
        func text(_ large: Int, _ unit: String, _ small: Int, _ rest: String) -> String {
            "\(large) \(unit)" + (small == 0 ? "" : " \(small) \(rest)")
        }
        return days > 0 ? text(days, L("天"), hours % 24, L("小时")) : hours > 0 ? text(hours, L("小时"), minutes % 60, L("分钟")) :
            minutes > 0 ? L("\(minutes) 分钟") : L("不到 1 分钟")
    }
    func duration(at now: Date) -> String { Self.duration(now.timeIntervalSince(since)) }
    var amount: String {
        func size(_ bytes: UInt64) -> String {
            Int64(clamping: bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(SplitLanguage.current.locale))
        }
        return L("下载 ") + size(traffic.received) + L(" · 上传 ") + size(traffic.sent)
    }
}
#endif
