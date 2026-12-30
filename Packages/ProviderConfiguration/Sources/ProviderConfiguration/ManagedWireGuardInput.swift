// SPDX-License-Identifier: MIT
import Foundation
import AppCore
import PolicyCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Static, bounded diagnostics only. Never retain input, paths, keys or an underlying Error.
public enum ManagedWireGuardInputError: String, Error, Equatable, Sendable {
    case configuration = "E_MANAGED_WG_CONFIGURATION"
    case script = "E_MANAGED_WG_SCRIPT"
    case unsupportedDirective = "E_MANAGED_WG_DIRECTIVE"
    case key = "E_MANAGED_WG_KEY"
    case ipv6 = "E_MANAGED_WG_IPV6"
    case interfaceAddress = "E_MANAGED_WG_INTERFACE"
    case endpoint = "E_MANAGED_WG_ENDPOINT"
    case allowedIPs = "E_MANAGED_WG_ALLOWED_IPS"
    case policy = "E_MANAGED_WG_POLICY"
    case policyLimit = "E_MANAGED_WG_POLICY_LIMIT"
    case siteLimit = "E_MANAGED_WG_SITE_LIMIT"
    case wildcardLimit = "E_MANAGED_WG_WILDCARD_LIMIT"
    case infrastructureConflict = "E_MANAGED_WG_INFRASTRUCTURE"
    case outsideAllowedIPs = "E_MANAGED_WG_RANGE"
    case partialAllowedIPs = "E_MANAGED_WG_PARTIAL"
    case resourceLimit = "E_MANAGED_WG_LIMIT"
    case file = "E_MANAGED_WG_FILE"

    public var message: String { message(in: .main) }
    public func message(in bundle: Bundle) -> String {
        switch self {
        case .configuration: return NSLocalizedString("WireGuard 配置格式或字段不合法；原文件未修改。", bundle: bundle, comment: "")
        case .script: return NSLocalizedString("配置包含脚本钩子，已拒绝；不会执行或自动删除脚本。", bundle: bundle, comment: "")
        case .unsupportedDirective: return NSLocalizedString("配置包含尚未支持的指令，已拒绝；不会静默忽略。", bundle: bundle, comment: "")
        case .key: return NSLocalizedString("WireGuard 密钥格式不合法；只检查格式，不证明握手或认证成功。", bundle: bundle, comment: "")
        case .ipv6: return NSLocalizedString("配置里没有 IPv4 地址或范围；只有 IPv6 的配置尚不支持，原文件未修改。", bundle: bundle, comment: "")
        case .interfaceAddress: return NSLocalizedString("接口需要有效且不重复的 IPv4 单播地址，不能与端点相同。", bundle: bundle, comment: "")
        case .endpoint: return NSLocalizedString("每个 Peer 都需要域名或 IPv4 单播端点；IPv6 端点尚不支持。", bundle: bundle, comment: "")
        case .allowedIPs: return NSLocalizedString("Peer 的 AllowedIPs 不能为空；协议范围不会被用户规则扩大。", bundle: bundle, comment: "")
        case .policy: return NSLocalizedString("清单里有无法识别的内容；未应用任何规则。", bundle: bundle, comment: "")
        case .policyLimit: return NSLocalizedString("请输入 1–256 条 IPv4 CIDR 或网站，规则文本及归档各不超过 64 KiB。", bundle: bundle, comment: "")
        case .siteLimit: return NSLocalizedString("一份清单最多打开 32 个网站。", bundle: bundle, comment: "")
        case .wildcardLimit: return NSLocalizedString("以 *. 开头的项目最多同时打开 16 个。", bundle: bundle, comment: "")
        case .infrastructureConflict: return NSLocalizedString("VPN 规则与端点、接口自身或保留地址冲突；不会改写明确规则来绕过冲突。", bundle: bundle, comment: "")
        case .outsideAllowedIPs: return NSLocalizedString("指定 VPN 网段超出 Peer 的 AllowedIPs；请核对规则和原配置，不会自动扩大协议权限。", bundle: bundle, comment: "")
        case .partialAllowedIPs: return NSLocalizedString("Peer 的 AllowedIPs 没有覆盖全部地址，不能默认走 VPN；不会自动扩大协议权限。", bundle: bundle, comment: "")
        case .resourceLimit: return NSLocalizedString("材料或编译结果超过上限，已整体拒绝；没有部分应用。", bundle: bundle, comment: "")
        case .file: return NSLocalizedString("请选择不超过 64 KiB 的普通 .conf 文件；不接受符号链接、目录或特殊文件。", bundle: bundle, comment: "")
        }
    }
}

/// The part of a configuration that runs: its IPv4, and the IPv6 of the same peers. The app
/// says what is left out. The saved file is never rewritten.
public struct ManagedConfigurationPart: Equatable, Sendable {
    /// A peer with at least one IPv4 range. `index` is its position in the file.
    public struct Peer: Equatable, Sendable {
        public let index: Int
        public let metadata: WGPeerMetadata
        public let ranges: [WGAddressRange]
        public let ranges6: [IPv6CIDR]
    }
    public let addresses: [WGAddressRange]
    /// Empty, and so are the peers' IPv6 ranges, unless the file has both.
    public let addresses6: [IPv6Address]
    public let peers: [Peer]
    public var ranges6: [IPv6CIDR] { peers.flatMap(\.ranges6) }
    /// The file's own resolvers, used only when everything goes through the VPN.
    public let dnsServers: [String]
    public let ignoresDNS: Bool
    /// Peers that only have IPv6 ranges.
    public let ignoresPeers: Bool
    /// The system has no IPv6 on a link this small, so it stays outside the tunnel.
    public let ignoresIPv6: Bool

    public init(_ metadata: WGMetadata) throws {
        addresses = metadata.addresses.filter { !$0.isIPv6 }
        guard metadata.peers.allSatisfy({ !$0.allowedIPs.isEmpty }) else { throw ManagedWireGuardInputError.allowedIPs }
        let own = try metadata.addresses.filter(\.isIPv6).map { try IPv6Address($0.address) }
            .filter(ManagedIPv6Gate.isRoutable).reduce(into: [IPv6Address]()) { if !$0.contains($1) { $0.append($1) } }
        let found = try metadata.peers.enumerated().compactMap { index, peer -> Peer? in
            let ranges = peer.allowedIPs.filter { !$0.isIPv6 }
            let ranges6 = try own.isEmpty ? [] : peer.allowedIPs.filter(\.isIPv6).map { try IPv6CIDR($0.text) }
            return ranges.isEmpty ? nil : Peer(index: index, metadata: peer, ranges: ranges, ranges6: ranges6)
        }
        peers = found
        addresses6 = found.contains { !$0.ranges6.isEmpty } ? own : []
        dnsServers = metadata.dnsServers.filter(ManagedWireGuardInput.isUnicast).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        ignoresDNS = !metadata.dnsServers.isEmpty || !metadata.searchDomains.isEmpty
        ignoresPeers = peers.count < metadata.peers.count
        ignoresIPv6 = metadata.mtu.map { $0 < minimumIPv6MTU } ?? false
        guard !peers.isEmpty, metadata.addresses.isEmpty || !addresses.isEmpty else { throw ManagedWireGuardInputError.ipv6 }
    }
}

/// Checked syntax/scope/configuration constraints, NOT runtime authorization or an NE plan.
/// No Codable conformance or public initializer. The source bytes and policy remain one
/// immutable snapshot. A runtime must still revalidate identity, real underlay and epoch.
public struct CheckedManagedWireGuardInput: Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let metadata: WGMetadata
    public let part: ManagedConfigurationPart
    public let rules: ManagedTrafficRules
    /// What the written addresses alone send through the VPN.
    public let vpnRouteCount: Int
    private let configuration: Data
    private let policyArchive: Data

    fileprivate init(configuration: Data, policyArchive: Data, metadata: WGMetadata, part: ManagedConfigurationPart,
                     rules: ManagedTrafficRules, vpnRouteCount: Int) {
        self.configuration = configuration; self.policyArchive = policyArchive
        self.metadata = metadata; self.part = part; self.rules = rules; self.vpnRouteCount = vpnRouteCount
    }
    /// Original validated bytes for later native conversion, never a credential-vault
    /// export. The caller already supplied them. Copies are not guaranteed zeroized.
    public func withValidatedSource<T>(_ body: (Data, Data) throws -> T) rethrows -> T {
        try body(configuration, policyArchive)
    }
    public var description: String { "CheckedManagedWireGuardInput(<redacted>; configuration-only)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

public enum ManagedWireGuardInput {
    public static let maximumBytes = 65_536
    public static let maximumRules = 256
    public static let boundary = "配置与规则检查通过不等于运行授权；尚未观察物理网络、应用系统设置、握手或验证出口。无系统级 Kill Switch。"

    /// Same admission path before formal save, before XPC stage, and after Provider consume.
    /// Reuses the full existing parser (including keys/scripts/unknown fields), not regex
    /// extraction, saved metadata or an App-provided 'validated' flag.
    public static func prepare(configuration: Data, policyArchive: Data) throws -> CheckedManagedWireGuardInput {
        guard !configuration.isEmpty, configuration.count <= maximumBytes,
              !policyArchive.isEmpty, policyArchive.count <= maximumBytes else {
            throw ManagedWireGuardInputError.resourceLimit
        }
        let source = configuration.withUnsafeBytes { Data($0) }
        let archive = policyArchive.withUnsafeBytes { Data($0) }
        let metadata = try inspectConfiguration(source)
        let part = try ManagedConfigurationPart(metadata)
        let rules = try decode(archive)
        let count = try routeCount(part, rules)
        return .init(configuration: source, policyArchive: archive, metadata: metadata, part: part,
                     rules: rules, vpnRouteCount: count)
    }

    /// Checks a saved, non-secret structural draft only. Never issues a runnable
    /// input or reconstructs configuration bytes. Explicit CIDR bases prevent
    /// quietly widening an address when a user intended a single host.
    public static func reviewDraft(_ metadata: WGMetadata, targets: String, scope: ManagedTrafficScope = .listed) throws -> Int {
        try validateDraftScope(metadata)
        return try routeCount(ManagedConfigurationPart(metadata), draftRules(targets, scope: scope))
    }
    /// Keeps the tunnel's own addresses, servers, gateway and the local network direct
    /// when a wider rule contains them, as every VPN client does. A rule inside one of
    /// them cannot work and stays a conflict, which the compiler reports.
    public static func keepingDirect(_ policy: IPv4Policy, _ requirements: [InfrastructureRequirement]) -> IPv4Policy {
        func contains(_ outer: IPv4CIDR, _ inner: IPv4CIDR) -> Bool {
            outer.prefixLength <= inner.prefixLength && outer.contains(inner.networkAddress)
        }
        let rules = policy.rules.compactMap { rule -> IPv4CIDR? in
            guard rule.action == .vpn, case .ipv4(let cidr) = rule.match else { return nil }
            return cidr
        }
        let kept = requirements.filter { item in
            item.role.requiredAction == .direct && !rules.contains { contains(item.cidr, $0) } &&
                rules.contains { $0.prefixLength > 0 && contains($0, item.cidr) }
        }
        return IPv4Policy(defaultAction: policy.defaultAction, rules: kept.map {
            PolicyRule(id: "kept-" + $0.id, match: .ipv4($0.cidr), action: .direct)
        } + policy.rules)
    }

    private static func routeCount(_ part: ManagedConfigurationPart, _ list: ManagedTrafficRules) throws -> Int {
        // This context is deliberately private and NEVER returned as a runtime epoch.
        let context = PlanContext(sessionID: "material-validation-only", backendID: "wireguard",
                                  generation: 0, networkEpoch: 0)
        do {
            // Known from the file alone. A server name is resolved, and the local network
            // is read, when the tunnel starts; the same rules are then checked again.
            var fixed = try reserved()
            fixed += try part.addresses.enumerated().map { index, address in
                InfrastructureRequirement(id: "wg-address-\(index + 1)", role: .localAddress,
                                          cidr: try IPv4CIDR(address.address + "/32"))
            }
            let servers = Set(part.peers.compactMap(\.metadata.endpoint).filter { !$0.isHostname }.map(\.host)).sorted()
            fixed += try servers.enumerated().map { index, host in
                InfrastructureRequirement(id: "wg-endpoint-\(index + 1)", role: .vpnEndpoint, cidr: try IPv4CIDR(host + "/32"))
            }
            let peers = part.peers.map { peer in
                WireGuardPeerRange(id: peer.metadata.id, allowedIPs: peer.ranges.compactMap(\.ipv4CIDR))
            }
            let checked = try IPv4ConstrainedPolicyCompiler.compile(keepingDirect(list.policy, fixed), capabilities: .wireGuard,
                context: context, constraints: .init(context: context, infrastructure: fixed, wireGuardPeers: peers),
                limits: .init(maxRules: maximumRules + fixed.count))
            let count = checked.routes.filter { $0.action == .vpn }.count
            guard count > 0 || !list.entries.isEmpty || list.standsAlone else { throw ManagedWireGuardInputError.policy }
            return count
        } catch let error as PolicyCompilationError { throw reason(error, list.policy) }
        catch let error as ManagedWireGuardInputError { throw error }
        catch { throw ManagedWireGuardInputError.configuration }
    }
    static func reserved() throws -> [InfrastructureRequirement] {
        try reservedRanges.enumerated().map { index, text in
            InfrastructureRequirement(id: "managed-reserved-\(index)", role: .systemReserved, cidr: try IPv4CIDR(text))
        }
    }
    static func reason(_ error: PolicyCompilationError, _ policy: IPv4Policy) -> ManagedWireGuardInputError {
        if error.diagnostics.contains(where: { $0.code == .infrastructureConflict }) { return .infrastructureConflict }
        if error.diagnostics.contains(where: { $0.code == .peerUnreachableRange }) {
            return policy.defaultAction == .vpn ? .partialAllowedIPs : .outsideAllowedIPs
        }
        return error.diagnostics.contains(where: { $0.code == .limitExceeded }) ? .resourceLimit : .policy
    }

    /// Useful at explicit file selection; policy constraints are still checked by prepare.
    public static func inspectConfiguration(_ source: Data) throws -> WGMetadata {
        guard !source.isEmpty, source.count <= maximumBytes else { throw ManagedWireGuardInputError.resourceLimit }
        let metadata: WGMetadata
        do { metadata = try WireGuardImport.prepareCredentials(source).metadata }
        catch let error as WGImportError {
            switch error.code {
            case .script: throw ManagedWireGuardInputError.script
            case .unsupported: throw ManagedWireGuardInputError.unsupportedDirective
            case .key: throw ManagedWireGuardInputError.key
            case .limit: throw ManagedWireGuardInputError.resourceLimit
            default: throw ManagedWireGuardInputError.configuration
            }
        } catch { throw ManagedWireGuardInputError.configuration }
        try checkScope(metadata)
        return metadata
    }

    /// Admission for the metadata-only import preview. No credential or system access.
    public static func validateDraftScope(_ metadata: WGMetadata) throws {
        do { try metadata.validate() } catch { throw ManagedWireGuardInputError.configuration }
        try checkScope(metadata)
    }

    private static func checkScope(_ metadata: WGMetadata) throws {
        let part = try ManagedConfigurationPart(metadata)
        guard !part.addresses.isEmpty,
              Set(part.addresses.map(\.address)).count == part.addresses.count,
              part.addresses.allSatisfy({ isUnicast($0.address) && ($0.ipv4CIDR?.prefixLength ?? 0) > 0 }) else {
            throw ManagedWireGuardInputError.interfaceAddress
        }
        for peer in part.peers {
            guard let endpoint = peer.metadata.endpoint, endpoint.isHostname || isUnicast(endpoint.host) else {
                throw ManagedWireGuardInputError.endpoint
            }
            guard !part.addresses.contains(where: { $0.address == endpoint.host }) else {
                throw ManagedWireGuardInputError.interfaceAddress
            }
        }
    }

    static let reservedRanges = ["0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3"]
    public static func isUnicast(_ text: String) -> Bool {
        guard let address = try? IPv4Address(text) else { return false }
        return !reservedRanges.contains { (try? IPv4CIDR($0))?.contains(address) == true }
    }

    /// User-selected file only. Validate the opened descriptor rather than checking a
    /// URL then reopening it. Bound growth after fstat; no original-path persistence.
    public static func readConfigurationFile(_ url: URL) throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == "conf", !url.path.utf8.contains(0) else {
            throw ManagedWireGuardInputError.file
        }
        let fd = url.path.withCString { open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else { throw ManagedWireGuardInputError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0, info.st_size <= maximumBytes else { throw ManagedWireGuardInputError.file }
        let data: Data
        do { data = try file.read(upToCount: maximumBytes + 1) ?? Data() }
        catch { throw ManagedWireGuardInputError.file }
        _ = try inspectConfiguration(data)
        return data
    }
}
