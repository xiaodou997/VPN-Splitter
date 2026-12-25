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
    case infrastructureConflict = "E_MANAGED_WG_INFRASTRUCTURE"
    case outsideAllowedIPs = "E_MANAGED_WG_RANGE"
    case partialAllowedIPs = "E_MANAGED_WG_PARTIAL"
    case resourceLimit = "E_MANAGED_WG_LIMIT"
    case file = "E_MANAGED_WG_FILE"

    public var message: String {
        switch self {
        case .configuration: return "WireGuard 配置格式或字段不合法；原文件未修改。"
        case .script: return "配置包含脚本钩子，已拒绝；不会执行或自动删除脚本。"
        case .unsupportedDirective: return "配置包含尚未支持的指令，已拒绝；不会静默忽略。"
        case .key: return "WireGuard 密钥格式不合法；只检查格式，不证明握手或认证成功。"
        case .ipv6: return "配置里没有 IPv4 地址或范围；IPv6 尚不支持，原文件未修改。"
        case .interfaceAddress: return "接口需要有效且不重复的 IPv4 单播地址，不能与端点相同。"
        case .endpoint: return "每个 Peer 都需要域名或 IPv4 单播端点；IPv6 端点尚不支持。"
        case .allowedIPs: return "Peer 的 AllowedIPs 不能为空；协议范围不会被用户规则扩大。"
        case .policy: return "规则归档不是受支持的 IPv4 Include 格式；未应用任何规则。"
        case .policyLimit: return "请输入 1–256 条 IPv4 CIDR，规则文本及归档各不超过 64 KiB。"
        case .infrastructureConflict: return "VPN 规则与端点、接口自身或保留地址冲突；不会改写明确规则来绕过冲突。"
        case .outsideAllowedIPs: return "指定 VPN 网段超出 Peer 的 AllowedIPs；请核对规则和原配置，不会自动扩大协议权限。"
        case .partialAllowedIPs: return "Peer 的 AllowedIPs 没有覆盖全部地址，不能默认走 VPN；不会自动扩大协议权限。"
        case .resourceLimit: return "材料或编译结果超过上限，已整体拒绝；没有部分应用。"
        case .file: return "请选择不超过 64 KiB 的普通 .conf 文件；不接受符号链接、目录或特殊文件。"
        }
    }
}

/// The IPv4 part of a configuration, which is what runs. DNS settings stay with the
/// system and IPv6 is left out; the app says so. The saved file is never rewritten.
public struct ManagedIPv4Part: Equatable, Sendable {
    /// A peer with at least one IPv4 range. `index` is its position in the file.
    public struct Peer: Equatable, Sendable {
        public let index: Int
        public let metadata: WGPeerMetadata
        public let ranges: [WGAddressRange]
    }
    public let addresses: [WGAddressRange]
    public let peers: [Peer]
    /// The file's own resolvers, used only when everything goes through the VPN.
    public let dnsServers: [String]
    public let ignoresDNS: Bool
    public let ignoresIPv6: Bool

    public init(_ metadata: WGMetadata) throws {
        addresses = metadata.addresses.filter { !$0.isIPv6 }
        guard metadata.peers.allSatisfy({ !$0.allowedIPs.isEmpty }) else { throw ManagedWireGuardInputError.allowedIPs }
        peers = metadata.peers.enumerated().compactMap { index, peer in
            let ranges = peer.allowedIPs.filter { !$0.isIPv6 }
            return ranges.isEmpty ? nil : Peer(index: index, metadata: peer, ranges: ranges)
        }
        dnsServers = metadata.dnsServers.filter(ManagedWireGuardInput.isUnicast).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        ignoresDNS = !metadata.dnsServers.isEmpty || !metadata.searchDomains.isEmpty
        ignoresIPv6 = metadata.addresses.contains(where: \.isIPv6) || metadata.peers.contains { $0.allowedIPs.contains(where: \.isIPv6) }
        guard !peers.isEmpty, metadata.addresses.isEmpty || !addresses.isEmpty else { throw ManagedWireGuardInputError.ipv6 }
    }
}

/// What uses the tunnel. The rest stays direct.
public enum ManagedTrafficScope: Sendable, CaseIterable {
    /// `listed`: only these addresses. `unlisted`: every address but these, of which there may be none.
    /// `applications`: everything the selected applications send. The system tells them
    /// apart, so the archive only says that it has to.
    case listed, unlisted, applications

    var schema: String {
        switch self {
        case .listed: "managed-ipv4-include-draft-v1"
        case .unlisted: "managed-ipv4-bypass-draft-v1"
        case .applications: "managed-applications-draft-v1"
        }
    }
    fileprivate var list: String { self == .listed ? "vpnCIDRs" : "directCIDRs" }
    fileprivate var action: String { self == .listed ? "DIRECT" : "VPN" }
    fileprivate var count: ClosedRange<Int> {
        switch self {
        case .listed: 1...ManagedWireGuardInput.maximumRules
        case .unlisted: 0...ManagedWireGuardInput.maximumRules
        case .applications: 0...0
        }
    }
}

/// Checked syntax/scope/configuration constraints, NOT runtime authorization or an NE plan.
/// No Codable conformance or public initializer. The source bytes and policy remain one
/// immutable snapshot. A runtime must still revalidate identity, real underlay and epoch.
public struct CheckedManagedWireGuardInput: Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let metadata: WGMetadata
    public let part: ManagedIPv4Part
    public let policy: IPv4Policy
    public let scope: ManagedTrafficScope
    public let vpnRouteCount: Int
    private let configuration: Data
    private let policyArchive: Data

    fileprivate init(configuration: Data, policyArchive: Data, metadata: WGMetadata, part: ManagedIPv4Part,
                     policy: IPv4Policy, scope: ManagedTrafficScope, vpnRouteCount: Int) {
        self.configuration = configuration; self.policyArchive = policyArchive
        self.metadata = metadata; self.part = part; self.policy = policy; self.scope = scope; self.vpnRouteCount = vpnRouteCount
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
    public static let boundary = "配置与规则检查通过不等于运行授权；尚未观察物理网络、应用系统设置、握手或验证出口。IPv6 未管理，无系统级 Kill Switch。"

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
        let part = try ManagedIPv4Part(metadata)
        let (policy, scope) = try decode(archive)
        let count = try routeCount(part, policy: policy)
        return .init(configuration: source, policyArchive: archive, metadata: metadata, part: part,
                     policy: policy, scope: scope, vpnRouteCount: count)
    }

    /// Checks a saved, non-secret structural draft only. Never issues a runnable
    /// input or reconstructs configuration bytes. Explicit CIDR bases prevent
    /// quietly widening an address when a user intended a single host.
    public static func reviewDraft(_ metadata: WGMetadata, targets: String, scope: ManagedTrafficScope = .listed) throws -> Int {
        try validateDraftScope(metadata)
        return try routeCount(ManagedIPv4Part(metadata), policy: draftPolicy(targets, scope: scope))
    }
    static func draftPolicy(_ targets: String, scope: ManagedTrafficScope) throws -> IPv4Policy {
        guard targets.utf8.count <= maximumBytes else { throw ManagedWireGuardInputError.policyLimit }
        let lines = targets.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard scope.count.contains(lines.count) else { throw ManagedWireGuardInputError.policyLimit }
        let cidrs = try lines.map { line -> String in
            let text = line.contains("/") ? line : line + "/32"
            guard let cidr = try? IPv4CIDR(text), cidr.description == text else {
                throw ManagedWireGuardInputError.policy
            }
            return text
        }
        return try decodePolicy(encodePolicy(cidrs.joined(separator: "\n"), scope: scope))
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

    private static func routeCount(_ part: ManagedIPv4Part, policy: IPv4Policy) throws -> Int {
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
            let checked = try IPv4ConstrainedPolicyCompiler.compile(keepingDirect(policy, fixed), capabilities: .wireGuard,
                context: context, constraints: .init(context: context, infrastructure: fixed, wireGuardPeers: peers),
                limits: .init(maxRules: maximumRules + fixed.count))
            let count = checked.routes.filter { $0.action == .vpn }.count
            guard count > 0 else { throw ManagedWireGuardInputError.policy }
            return count
        } catch let error as PolicyCompilationError { throw reason(error, policy) }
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
        let part = try ManagedIPv4Part(metadata)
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

    /// Encode the same v1 binary plist used by 08C. Canonicalization is limited to rules,
    /// never to the interface's host address, protocol AllowedIPs, endpoint or key bytes.
    public static func encodeIncludePolicy(_ text: String) throws -> Data { try encodePolicy(text, scope: .listed) }

    public static func encodePolicy(_ text: String, scope: ManagedTrafficScope) throws -> Data {
        guard text.utf8.count <= maximumBytes else { throw ManagedWireGuardInputError.policyLimit }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard scope.count.contains(lines.count) else { throw ManagedWireGuardInputError.policyLimit }
        let cidrs: [String]
        do { cidrs = try lines.map { try IPv4CIDR($0).description } }
        catch { throw ManagedWireGuardInputError.policy }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "schema": scope.schema, "default": scope.action, scope.list: cidrs
            ], format: .binary, options: 0)
            guard data.count <= maximumBytes else { throw ManagedWireGuardInputError.policyLimit }
            return data
        } catch let error as ManagedWireGuardInputError { throw error }
        catch { throw ManagedWireGuardInputError.policy }
    }

    static func decodePolicy(_ data: Data) throws -> IPv4Policy { try decode(data).policy }

    static func decode(_ data: Data) throws -> (policy: IPv4Policy, scope: ManagedTrafficScope) {
        do {
            var format = PropertyListSerialization.PropertyListFormat.binary
            guard let fields = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as? [String: Any],
                  format == .binary, let schema = fields["schema"] as? String,
                  let scope = ManagedTrafficScope.allCases.first(where: { $0.schema == schema }) else {
                throw ManagedWireGuardInputError.policy
            }
            guard Set(fields.keys) == ["schema", "default", scope.list], fields["default"] as? String == scope.action,
                  let values = fields[scope.list] as? [String], scope.count.contains(values.count) else {
                throw ManagedWireGuardInputError.policy
            }
            let rules = try values.enumerated().map { index, text -> PolicyRule in
                let cidr = try IPv4CIDR(text)
                guard text == cidr.description else { throw ManagedWireGuardInputError.policy }
                return PolicyRule(id: "managed-\(scope == .listed ? "vpn" : "direct")-\(index + 1)", match: .ipv4(cidr), action: scope == .listed ? .vpn : .direct)
            }
            return (IPv4Policy(defaultAction: scope == .listed ? .direct : .vpn, rules: rules), scope)
        } catch { throw ManagedWireGuardInputError.policy }
    }

    private static let reservedRanges = ["0.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3"]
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
