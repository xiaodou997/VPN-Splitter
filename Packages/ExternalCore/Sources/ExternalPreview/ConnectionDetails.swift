// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ProviderConfiguration
import SwiftUI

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
        return hosts.count == 1 ? first : "\(first) 等 \(hosts.count) 台"
    }
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60, hours = minutes / 60, days = hours / 24
        func text(_ large: Int, _ unit: String, _ small: Int, _ rest: String) -> String {
            "\(large) \(unit)" + (small == 0 ? "" : " \(small) \(rest)")
        }
        return days > 0 ? text(days, "天", hours % 24, "小时") : hours > 0 ? text(hours, "小时", minutes % 60, "分钟") :
            minutes > 0 ? "\(minutes) 分钟" : "不到 1 分钟"
    }
    func summary(at now: Date) -> String {
        func size(_ bytes: UInt64) -> String {
            Int64(clamping: bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: "zh_CN")))
        }
        return [Self.duration(now.timeIntervalSince(since)), "下载 " + size(traffic.received), "上传 " + size(traffic.sent)].joined(separator: " · ")
    }
}

/// Two lines under the switch. The numbers are asked for only while somebody can see them.
struct ConnectionDetailsLines: View {
    @ObservedObject var tunnel: ManagedConnection
    let details: ConnectionDetails

    var body: some View {
        Group {
            if let server = details.server {
                Divider().padding(.leading, 20)
                line("服务器") { Text(server).truncationMode(.middle).textSelection(.enabled) }
            }
            Divider().padding(.leading, 20)
            line("本次连接") {
                TimelineView(.periodic(from: details.since, by: 60)) { Text(details.summary(at: $0.date)).monospacedDigit() }
            }.help("只计算经过这个 VPN 的数据。")
        }
        .onAppear { tunnel.watched = Self.visible }
        .onDisappear { tunnel.watched = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in tunnel.watched = Self.visible }
    }
    private func line(_ title: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            value().foregroundStyle(SplitStyle.muted).lineLimit(1)
        }.padding(.horizontal, 20).frame(minHeight: 46).accessibilityElement(children: .combine)
    }
    /// False when closed, in the Dock, hidden, covered or on another desktop.
    private static var visible: Bool { NSApplication.shared.windows.contains { $0.canBecomeMain && $0.occlusionState.contains(.visible) } }
}
#endif
