// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

public enum ExternalError: String, Error, Sendable {
    case readFailed, changedDuringRead, malformedRoutes, limitExceeded, expired
    case physicalUnknown, physicalAmbiguous, tunnelUnknown, tunnelAmbiguous, unsupportedTopology
    case invalidRules, protectedRange, existingRouteConflict, scopedRouteConflict
    case domainResolutionFailed
    public var message: String {
        switch self {
        case .readFailed: return NSLocalizedString("无法完整读取本机网络；未生成预览。", comment: "")
        case .changedDuringRead: return NSLocalizedString("读取期间网络状态发生变化，请重新检测；旧预览已失效。", comment: "")
        case .malformedRoutes: return NSLocalizedString("路由表格式无法完整识别；不会跳过未知记录继续。", comment: "")
        case .limitExceeded: return NSLocalizedString("输入或网络记录超过本轮处理上限，已整体停止。", comment: "")
        case .expired: return NSLocalizedString("网络快照已过期，请重新检测并预览。", comment: "")
        case .physicalUnknown: return NSLocalizedString("未确认物理服务、当前 IPv4 网关及其链路路由；仅能诊断。", comment: "")
        case .physicalAmbiguous: return NSLocalizedString("存在多条物理网络候选，不能自动选一条作为直连出口。", comment: "")
        case .tunnelUnknown: return NSLocalizedString("未找到单一全局 IPv4 隧道路由模式；原客户端可能未连接或不是本轮支持的路由类型。", comment: "")
        case .tunnelAmbiguous: return NSLocalizedString("发现多个 IPv4 隧道候选，不能确定原 VPN 路径。", comment: "")
        case .unsupportedTopology: return NSLocalizedString("无法确认单一 VPN 默认路径。请确认原 VPN 已连接并重新检测。分段路由有缺口或冲突时不会生成直连例外。", comment: "")
        case .invalidRules: return NSLocalizedString("请输入 1–64 条 IPv4 地址或 CIDR；不支持域名、IPv6 或默认直连模式。", comment: "")
        case .protectedRange: return NSLocalizedString("规则涉及本机、物理局域网、DNS、虚拟或保留地址。请检查直连目标，系统不会自动裁剪。", comment: "")
        case .existingRouteConflict: return NSLocalizedString("目标与已有路由冲突或缺少可确认的隧道路径。请检查目标，系统不会覆盖已有路由。", comment: "")
        case .scopedRouteConflict: return NSLocalizedString("规则涉及作用域路由，实际选路有歧义；未生成例外。", comment: "")
        case .domainResolutionFailed: return NSLocalizedString("域名经系统解析没有得到可用的直连 IPv4 地址（失败、零记录或落入 fake-ip/保留段）；该规则整体拒绝，未部分应用。", comment: "")
        }
    }
}

public struct ExternalInterface: Hashable, Sendable {
    public let name: String
    public let isUp: Bool
    public let isTunnelCandidate: Bool
    public let addresses: [IPv4Address]
    /// Current link identity and IPv4 masks, including links without an Internet gateway.
    public let linkIndex: UInt32?
    public let networks: [IPv4CIDR]
    public init(name: String, isUp: Bool, isTunnelCandidate: Bool, addresses: [IPv4Address],
                linkIndex: UInt32? = nil, networks: [IPv4CIDR] = []) {
        self.name = name; self.isUp = isUp; self.isTunnelCandidate = isTunnelCandidate; self.addresses = addresses
        self.linkIndex = linkIndex; self.networks = networks
    }
}

/// Current service state + interface observation, never the current default route alone.
public struct ExternalPhysicalPath: Hashable, Sendable {
    public let service: String
    public let interface: String
    public let gateway: IPv4Address
    public let networks: [IPv4CIDR]
    public init(service: String, interface: String, gateway: IPv4Address, networks: [IPv4CIDR]) {
        self.service = service; self.interface = interface; self.gateway = gateway; self.networks = networks
    }
}

public struct ExternalRoute: Hashable, Sendable {
    public let destination: IPv4CIDR
    public let gateway: String
    public let interface: String
    public let flags: String
    /// Records netstat's literal Expire "!", NOT universal route invalidity.
    /// Darwin also sets this metric on connected cloning parents. Keep the legacy
    /// property name and conservative general eligibility; topology separately
    /// validates link evidence against the current physical service and subnet.
    /// Numeric countdowns remain excluded from snapshot identity.
    public let isExpired: Bool
    public var scoped: Bool { flags.contains("I") }
    public var usable: Bool { !isExpired && flags.contains("U") && !flags.contains("R") && !flags.contains("B") }
    /// Only local-link evidence, never default/tunnel selection, ownership or write
    /// authority. The planner must also match the observed interface, exact LAN
    /// prefix, current local address and an on-link, non-local unicast router.
    internal var isConnectedLANEvidence: Bool {
        // A live neighbour is not proof of a connected LAN parent either.
        if usable { return !flags.contains { "GHLW".contains($0) } }
        // XNU arp_rtrequest initializes RTF_CLONING/AF_LINK parent metrics to the
        // current time. A printed "!" therefore does not invalidate that parent.
        // Do not extend this exception to host neighbors, IP gateways, unknown
        // flags, default routes, or rejected/blackholed/cloned-child records.
        guard isExpired, flags.contains("U"), flags.contains("C"),
              flags.allSatisfy({ "UCSIdig".contains($0) }),
              (1...30).contains(destination.prefixLength),
              gateway.hasPrefix("link#"), let index = UInt32(gateway.dropFirst(5)),
              index > 0, gateway == "link#" + String(index) else { return false }
        return true
    }
    public init(destination: IPv4CIDR, gateway: String, interface: String, flags: String, isExpired: Bool = false) {
        self.destination = destination; self.gateway = gateway; self.interface = interface; self.flags = flags
        self.isExpired = isExpired
    }
}

/// Snapshot is display/planning evidence only, not a route-write capability or ownership receipt.
/// No Codable or automatic persistence; diagnostics must opt into displaying local fields.
public struct ExternalObservation: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: UUID
    public let capturedAtUptime: TimeInterval
    public let interfaces: [ExternalInterface]
    public let physicalPaths: [ExternalPhysicalPath]
    public let routes: Set<ExternalRoute>
    public let observedDNSServers: [IPv4Address]
    public init(id: UUID = UUID(), capturedAtUptime: TimeInterval, interfaces: [ExternalInterface],
                physicalPaths: [ExternalPhysicalPath], routes: Set<ExternalRoute>, observedDNSServers: [IPv4Address]) throws {
        guard capturedAtUptime.isFinite, capturedAtUptime >= 0,
              interfaces.count <= 128, physicalPaths.count <= 64, routes.count <= 8192,
              observedDNSServers.count <= 256,
              Set(interfaces.map(\.name)).count == interfaces.count,
              interfaces.allSatisfy({ Self.validName($0.name) && $0.addresses.count <= 64 && $0.networks.count <= 64 }),
              physicalPaths.allSatisfy({ Self.validName($0.interface) && !$0.service.isEmpty &&
                  $0.service.utf8.count <= 128 && (1...64).contains($0.networks.count) }) else {
            throw ExternalError.limitExceeded
        }
        self.id = id; self.capturedAtUptime = capturedAtUptime; self.interfaces = interfaces
        self.physicalPaths = physicalPaths; self.routes = routes; self.observedDNSServers = observedDNSServers
    }
    /// The same capture without rows the caller has matched one by one and owns.
    public func removing(_ rows: Set<ExternalRoute>) -> Self {
        // A subset of a validated table stays within every bound checked above.
        try! .init(id: id, capturedAtUptime: capturedAtUptime, interfaces: interfaces, physicalPaths: physicalPaths,
                   routes: routes.subtracting(rows), observedDNSServers: observedDNSServers)
    }
    public func checkFresh(now: TimeInterval) throws {
        guard now.isFinite, now >= capturedAtUptime, now - capturedAtUptime < 30 else { throw ExternalError.expired }
    }
    static func validName(_ text: String) -> Bool {
        (1...32).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
        }
    }
    public var description: String { "ExternalObservation(<redacted>; read-only)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// Parser for the numeric IPv4 table emitted by the fixed native netstat invocation.
/// Unknown rows/columns are failures, not omissions. Scope and cloned-route flags survive.
public enum ExternalRouteTable {
    public static let maximumBytes = 2_097_152
    private static let knownFlags = Set("UGHRDMmdCXLS12Wc3BbIiYrg")
    /// Preserve the original coarse error API for existing pure-core callers.
    public static func parse(_ data: Data) throws -> Set<ExternalRoute> {
        do { return try parseDiagnosing(data) }
        catch let diagnostic as ExternalRouteParseDiagnostic { throw diagnostic.code }
    }

    /// Same parser, with bounded positional diagnostics for native callers. No row,
    /// address, interface name, raw token, hash of a token or source Data is retained.
    public static func parseDiagnosing(_ data: Data) throws -> Set<ExternalRoute> {
        var line = 0
        var columns = 0
        var field = ExternalRouteParseDiagnostic.Field.inputSize
        do {
            guard !data.isEmpty, data.count <= maximumBytes else { throw ExternalError.limitExceeded }
            field = .encoding
            guard let text = String(data: data, encoding: .utf8) else { throw ExternalError.malformedRoutes }
            field = .controlCharacter
            guard !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" && $0 != "\r" }) else {
                throw ExternalError.malformedRoutes
            }
            var header: [String]?
            var internet = false
            var routes: Set<ExternalRoute> = []
            var rows = 0
            // Include blank lines so positions refer to the original output (also CRLF).
            for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                line += 1; columns = 0; field = .lineSize
                guard raw.utf8.count <= 1024 else { throw ExternalError.limitExceeded }
                let fields = raw.split(whereSeparator: \.isWhitespace).map(String.init)
                columns = fields.count
                if fields.isEmpty || fields == ["Routing", "tables"] { continue }
                if fields == ["Internet:"] {
                    field = .section
                    guard !internet else { throw ExternalError.malformedRoutes }; internet = true; continue
                }
                if fields.first == "Destination" {
                    field = .header
                    guard internet, header == nil,
                          fields == ["Destination", "Gateway", "Flags", "Netif", "Expire"] ||
                          fields == ["Destination", "Gateway", "Flags", "Refs", "Use", "Netif", "Expire"] else {
                        throw ExternalError.malformedRoutes
                    }
                    header = fields; continue
                }
                field = .columns
                guard let header, let interfaceIndex = header.firstIndex(of: "Netif"),
                      fields.count == header.count || fields.count == header.count - 1 else { throw ExternalError.malformedRoutes }
                rows += 1; field = .rowCount
                guard rows <= 8192 else { throw ExternalError.limitExceeded }
                field = .interface
                guard ExternalObservation.validName(fields[interfaceIndex]) else { throw ExternalError.malformedRoutes }
                field = .flags
                guard !fields[2].isEmpty, fields[2].allSatisfy(knownFlags.contains) else { throw ExternalError.malformedRoutes }
                field = .gateway
                guard validGateway(fields[1], flags: fields[2]) else { throw ExternalError.malformedRoutes }
                if interfaceIndex > 3 {
                    field = .counters
                    guard fields[3..<interfaceIndex].allSatisfy(isASCIIDecimal) else { throw ExternalError.malformedRoutes }
                }
                let expired = fields.count == header.count && fields.last == "!"
                if fields.count == header.count {
                    field = .expiry
                    // Apple np_rtentry emits "!" when the expiry time is no longer positive.
                    guard expired || isASCIIDecimal(fields[header.count - 1]) else { throw ExternalError.malformedRoutes }
                }
                field = .destination
                let destination = try numericDestination(fields[0], host: fields[2].contains("H"))
                routes.insert(.init(destination: destination, gateway: fields[1], interface: fields[interfaceIndex],
                                    flags: fields[2], isExpired: expired))
            }
            field = .emptyTable; columns = 0
            guard header != nil, !routes.isEmpty else { throw ExternalError.malformedRoutes }
            return routes
        } catch let error as ExternalError {
            throw ExternalRouteParseDiagnostic(code: error, line: line, field: field, columns: columns)
        }
    }
    private static func isASCIIDecimal(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }
    private static func validGateway(_ text: String, flags: String) -> Bool {
        if (try? IPv4Address(text)) != nil { return true }
        if text.hasPrefix("link#"), let index = UInt32(text.dropFirst(5)) {
            return index > 0 && text == "link#" + String(index)
        }
        // A bridge can display a six-byte link address with dots. Restrict
        // this spelling to observed scoped LLINFO clones. Preserve the raw key.
        if text.contains(".") {
            guard ExternalRouteEpoch.cloned.contains(flags),
                  (11...17).contains(text.utf8.count) else { return false }
            let parts = text.utf8.split(separator: 46, omittingEmptySubsequences: false)
            return parts.count == 6 && parts.allSatisfy {
                (1...2).contains($0.count) && $0.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
        }
        // Numeric link-layer addresses, including unpadded octets, are not IP gateways.
        let octets = text.split(separator: ":", omittingEmptySubsequences: false)
        return octets.count == 6 && octets.allSatisfy { (1...2).contains($0.count) && UInt8($0, radix: 16) != nil }
    }
    private static func numericDestination(_ text: String, host: Bool) throws -> IPv4CIDR {
        do {
            if text == "default" { guard !host else { throw ExternalError.malformedRoutes }; return try IPv4CIDR("0.0.0.0/0") }
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count) else { throw ExternalError.malformedRoutes }
            let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false)
            guard (1...4).contains(octets.count), !host || octets.count == 4 else { throw ExternalError.malformedRoutes }
            let address = try IPv4Address((octets.map(String.init) + Array(repeating: "0", count: 4 - octets.count)).joined(separator: "."))
            // Apple netname omits the suffix only for the address's classful mask.
            // Never infer /16 from an abbreviated class-C address such as 198.51.
            let first = address.rawValue >> 24
            let implicitPrefix = first < 128 ? 8 : (first < 192 ? 16 : 24)
            if parts.count == 1 && !host {
                guard octets.count == implicitPrefix / 8 else { throw ExternalError.malformedRoutes }
            }
            let prefixText = parts.count == 2 ? String(parts[1]) : String(host ? 32 : implicitPrefix)
            let cidr = try IPv4CIDR(address.description + "/" + prefixText)
            guard cidr.networkAddress == address, !host || cidr.prefixLength == 32 else { throw ExternalError.malformedRoutes }
            return cidr
        } catch { throw ExternalError.malformedRoutes }
    }
}
