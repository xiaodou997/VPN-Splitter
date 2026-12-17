// SPDX-License-Identifier: MIT
import Foundation

/// Statistical labels only. Never use these prefixes for routing or authorization.
public enum FlowSourceCategory: String, CaseIterable, Sendable {
    case browser, electron, runtime = "dev-runtime", system, other

    private static let prefixes: [(String, Self)] = [
        ("com.apple.Safari", .browser), ("com.apple.WebKit", .browser),
        ("com.google.Chrome", .browser), ("org.mozilla.firefox", .browser),
        ("com.microsoft.edgemac", .browser), ("com.brave.Browser", .browser),
        ("com.microsoft.VSCode", .electron), ("com.tinyspeck.slackmacgap", .electron),
        ("com.hnc.Discord", .electron), ("com.electron", .electron),
        ("org.python", .runtime), ("org.nodejs", .runtime), ("com.apple.curl", .runtime),
        ("com.apple", .system)
    ]

    public static func classify(_ source: String?) -> Self {
        guard let source, (1...128).contains(source.utf8.count) else { return .other }
        for (prefix, category) in prefixes where source.hasPrefix(prefix) {
            if source.utf8.count == prefix.utf8.count || source.utf8.dropFirst(prefix.utf8.count).first == 46 {
                return category
            }
        }
        return .other
    }
}

public struct FlowSourceCounts: Codable, Equatable, Sendable {
    public private(set) var total = 0
    public private(set) var tcp = 0
    public private(set) var udp = 0
    public private(set) var withRemoteHostname = 0
    public private(set) var applicationMatches = 0

    mutating func add(transport: FlowTransport, hostname: Bool, application: Bool) {
        total += 1
        if transport == .tcp { tcp += 1 }
        if transport == .udp { udp += 1 }
        if hostname { withRemoteHostname += 1 }
        if application { applicationMatches += 1 }
    }

    var valid: Bool {
        (1...10_000_000).contains(total) &&
            [tcp, udp, withRemoteHostname, applicationMatches].allSatisfy { (0...total).contains($0) } &&
            tcp + udp <= total
    }
}

public enum FlowTransport: Sendable { case tcp, udp, other }
