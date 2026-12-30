// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Static reasons, line numbers and directive names only. Never a value, path or key.
public struct OVImportError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case text = "E_OV_TEXT", syntax = "E_OV_SYNTAX", limit = "E_OV_LIMIT", read = "E_OV_READ"
        case value = "E_OV_VALUE", unsupported = "E_OV_UNSUPPORTED", duplicate = "E_OV_DUPLICATE"
        case notClient = "E_OV_NOT_CLIENT", tap = "E_OV_TAP", staticKey = "E_OV_STATIC_KEY"
        case hardwareKey = "E_OV_HARDWARE_KEY", bundle = "E_OV_PKCS12", cryptV2 = "E_OV_TLS_CRYPT_V2"
        case oneTimeCode = "E_OV_CHALLENGE", proxy = "E_OV_PROXY", unencrypted = "E_OV_UNENCRYPTED"
        case server = "E_OV_SERVER", ipv6 = "E_OV_IPV6", authority = "E_OV_CA", identity = "E_OV_IDENTITY"
        case material = "E_OV_MATERIAL", metadata = "E_OV_METADATA"
    }
    public let code: Code
    public let line: Int?
    public let name: String?
    public init(_ code: Code, line: Int? = nil, name: String? = nil) {
        self.code = code; self.line = line; self.name = name
    }
    public var description: String { code.rawValue }
    public var message: String { message(in: .main) }
    public func message(in bundle: Bundle) -> String {
        let place = line.map { String(format: NSLocalizedString("（第 %@ 行）", bundle: bundle, comment: ""), String(describing: $0)) } ?? ""
        return switch code {
        case .text, .syntax: String(format: NSLocalizedString("文件内容不完整或格式有误%@。请向提供方重新索取 .ovpn 文件。", bundle: bundle, comment: ""), String(describing: place))
        case .limit: NSLocalizedString("文件太大，不像一份 OpenVPN 配置。", bundle: bundle, comment: "")
        case .read: NSLocalizedString("无法读取所选的文件。请选择 .ovpn 文件本身，不要选文件夹或替身。", bundle: bundle, comment: "")
        case .value: String(format: NSLocalizedString("「%@」的内容有误%@。请向提供方重新索取文件。", bundle: bundle, comment: ""), String(describing: name ?? ""), String(describing: place))
        case .duplicate: String(format: NSLocalizedString("「%@」出现了多次，而且内容不同%@。请向提供方确认。", bundle: bundle, comment: ""), String(describing: name ?? ""), String(describing: place))
        case .unsupported: String(format: NSLocalizedString("文件使用了暂不支持的设置「%@」%@，去掉它会改变连接的安全性或行为，所以没有导入。", bundle: bundle, comment: ""), String(describing: name ?? ""), String(describing: place))
        case .notClient: NSLocalizedString("这不是客户端用的配置。请向提供方索取客户端的 .ovpn 文件。", bundle: bundle, comment: "")
        case .tap: NSLocalizedString("这份配置使用 TAP（桥接）模式，macOS 不支持。请向提供方索取 TUN 模式的文件。", bundle: bundle, comment: "")
        case .staticKey: NSLocalizedString("这份配置使用静态密钥模式，已经过时且不安全，暂不支持。", bundle: bundle, comment: "")
        case .hardwareKey: NSLocalizedString("这份配置需要智能卡或系统证书，暂不支持。", bundle: bundle, comment: "")
        case .bundle: NSLocalizedString("这份配置使用 .p12 证书包，暂不支持。请向提供方索取包含 cert 和 key 的文件。", bundle: bundle, comment: "")
        case .cryptV2: NSLocalizedString("这份配置使用 tls-crypt-v2，暂不支持。请向提供方索取使用 tls-crypt 的文件。", bundle: bundle, comment: "")
        case .oneTimeCode: NSLocalizedString("这份配置要求每次输入动态验证码，暂不支持。", bundle: bundle, comment: "")
        case .proxy: NSLocalizedString("这份配置要通过代理服务器连接，暂不支持。", bundle: bundle, comment: "")
        case .unencrypted: NSLocalizedString("这份配置关闭了加密，为了安全没有导入。", bundle: bundle, comment: "")
        case .server: NSLocalizedString("文件里没有服务器地址。请向提供方确认。", bundle: bundle, comment: "")
        case .ipv6: NSLocalizedString("文件里只有 IPv6 服务器，暂不支持。请向提供方索取含 IPv4 地址或域名的文件。", bundle: bundle, comment: "")
        case .authority: NSLocalizedString("文件缺少服务器证书（ca），无法确认服务器身份。请向提供方索取完整的文件。", bundle: bundle, comment: "")
        case .identity: NSLocalizedString("文件里既没有客户端证书，也没有要求账号密码，或证书与私钥不成对。请向提供方确认。", bundle: bundle, comment: "")
        case .material: String(format: NSLocalizedString("「%@」不是有效的证书或密钥文件。请重新选择，或向提供方确认。", bundle: bundle, comment: ""), String(describing: name ?? ""))
        case .metadata: NSLocalizedString("保存的 OpenVPN 连接信息不完整。请移除后重新导入。", bundle: bundle, comment: "")
        }
    }
}

public struct OVServer: Codable, Equatable, Hashable, Sendable {
    public let host: String
    public let port: Int
    public let tcp: Bool
    public var isHostname: Bool { WGValidation.ip(host) == nil }
    public init(host: String, port: Int, tcp: Bool) throws {
        guard WGValidation.ip(host) == 4 || WGValidation.hostname(host), (1...65535).contains(port) else {
            throw OVImportError(.server)
        }
        self.host = host; self.port = port; self.tcp = tcp
    }
}

/// What the app may show and keep in the open: no key, certificate, name or password.
public struct OVMetadata: Codable, Equatable, Sendable {
    public static let maximumServers = 64
    public let formatVersion: Int
    public let servers: [OVServer]
    public let needsAccount: Bool
    /// The private key has a password of its own.
    public let lockedKey: Bool
    public let hasCertificate: Bool

    public func validate() throws {
        guard formatVersion == 1, (1...Self.maximumServers).contains(servers.count),
              needsAccount || hasCertificate, hasCertificate || !lockedKey else { throw OVImportError(.metadata) }
        for server in servers {
            guard (try? OVServer(host: server.host, port: server.port, tcp: server.tcp)) == server else { throw OVImportError(.metadata) }
        }
    }
}

/// What the file asks for and this app does differently. The user is told.
public enum OVNote: String, Sendable, CaseIterable { case scripts, routes, ipv6Servers }

/// The allowed directives of a file, written again from what was understood. The protocol
/// engine never sees the original text. Reading `text()` again gives an equal profile.
public struct OVProfile: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let metadata: OVMetadata
    /// The file itself names an AES-CBC cipher, so older servers of this provider may use one.
    public let allowsCBC: Bool
    fileprivate let directives: [[String]]
    fileprivate let materials: [OVMaterial: String]

    /// `addresses` replaces server names. A name without an address is left out.
    public func text(addresses: [String: String]? = nil) -> String {
        var lines = ["client", "dev tun"]
        lines += directives.map { $0.enumerated().map { $0 == 0 ? $1 : "\"\($1)\"" }.joined(separator: " ") }
        // The core gives each server ten seconds. With several, all should get a turn in one start.
        if addresses != nil, metadata.servers.count > 1, !directives.contains(where: { $0[0] == "server-poll-timeout" }) {
            lines.append("server-poll-timeout 5")
        }
        for server in metadata.servers {
            var host = server.host
            if let addresses, server.isHostname {
                guard let address = addresses[host] else { continue }
                host = address
            }
            lines.append("remote \(host) \(server.port) \(server.tcp ? "tcp" : "udp")")
        }
        if metadata.needsAccount { lines.append("auth-user-pass") }
        for kind in OVMaterial.allCases {
            if let value = materials[kind] { lines.append("<\(kind.rawValue)>\n\(value)\n</\(kind.rawValue)>") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
    public var description: String { "OVProfile(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

fileprivate enum OVMaterial: String, CaseIterable, Sendable {
    case ca, extraCerts = "extra-certs", crl = "crl-verify", cert, key, tlsAuth = "tls-auth", tlsCrypt = "tls-crypt"

    var labels: [String] {
        switch self {
        case .ca, .cert, .extraCerts: ["CERTIFICATE", "X509 CERTIFICATE", "TRUSTED CERTIFICATE"]
        case .crl: ["X509 CRL"]
        case .key: ["PRIVATE KEY", "ENCRYPTED PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY"]
        case .tlsAuth, .tlsCrypt: ["OpenVPN Static key V1"]
        }
    }
    var many: Bool { [.ca, .extraCerts, .crl, .cert].contains(self) }
}

/// One selected file, possibly still without the files it names.
public struct OVDocument: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Names only, in the order of the file. The user chooses each of them; no path is followed.
    public let missing: [String]
    /// Nil while something is missing.
    public let profile: OVProfile?
    public let notes: Set<OVNote>
    /// From an account written into the file. It is never part of the profile.
    public let username: String?
    public let password: String?
    public var description: String { "OVDocument(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

public enum OpenVPNImport {
    public static let byteLimit = 64 * 1024

    // Without effect here, or decided by this app: logging, process rights, timing, socket
    // tuning, Windows settings, and which addresses the Mac uses on its own network.
    private static let ignored: Set<String> = [
        "client", "pull", "tls-client", "nobind", "bind", "local", "lport", "persist-key", "persist-tun", "persist-local-ip",
        "persist-remote-ip", "resolv-retry", "preresolve", "verb", "mute", "mute-replay-warnings", "suppress-timestamps",
        "machine-readable-output", "errors-to-stderr", "user", "group", "nice", "daemon", "log", "log-append", "status",
        "status-version", "syslog", "writepid", "cd", "chroot", "mlock", "tmp-dir", "service", "script-security", "setenv-safe",
        "connect-retry", "connect-retry-max", "connect-timeout", "explicit-exit-notify", "keepalive", "ping", "ping-restart",
        "ping-exit", "ping-timer-rem", "inactive", "tls-exit", "replay-window", "replay-persist", "socket-flags", "tcp-nodelay",
        "sndbuf", "rcvbuf", "txqueuelen", "fast-io", "mtu-disc", "mtu-test", "passtos", "mark", "shaper", "multihome", "link-mtu", "udp-mtu",
        "tun-mtu-extra", "tun-ipv6", "topology", "dev-node", "route-method", "route-delay", "ip-win32", "register-dns",
        "block-outside-dns", "win-sys", "windows-driver", "show-net-up", "disable-dco", "disable-occ", "opt-verify", "engine",
        "auth-retry", "auth-nocache", "askpass", "ecdh-curve", "dh", "prng", "key-method", "compat-mode", "allow-compression", "allow-pull-fqdn",
        "allow-recursive-routing", "push-peer-info", "remote-random-hostname", "max-routes", "ifconfig-nowarn",
        "route-noexec", "ifconfig-noexec", "reneg-bytes", "reneg-pkts", "tran-window", "remap-usr1", "ignore-unknown-option",
        "mssfix-ctrl", "management", "management-client", "management-query-passwords", "management-hold", "management-signal",
        "management-forget-disconnect", "management-up-down", "management-log-cache"
    ]
    private static let routes: Set<String> = [
        "route", "route-ipv6", "route-gateway", "route-metric", "route-nopull", "route-ipv6-gateway", "redirect-gateway",
        "redirect-private", "ifconfig", "ifconfig-ipv6", "block-ipv6", "client-nat", "pull-filter", "dns"
    ]
    private static let scripts: Set<String> = [
        "up", "down", "down-pre", "up-delay", "up-restart", "ipchange", "route-up", "route-pre-down", "learn-address",
        "plugin", "tls-export-cert", "x509-track", "echo"
    ]
    private static let refused: [String: OVImportError.Code] = [
        "secret": .staticKey, "tls-crypt-v2": .cryptV2, "pkcs12": .bundle, "static-challenge": .oneTimeCode,
        "cryptoapicert": .hardwareKey, "management-external-key": .hardwareKey, "management-external-cert": .hardwareKey,
        "http-proxy": .proxy, "http-proxy-option": .proxy, "http-proxy-user-pass": .proxy, "http-proxy-retry": .proxy,
        "socks-proxy": .proxy, "socks-proxy-retry": .proxy, "tls-server": .notClient, "server": .notClient,
        "server-bridge": .notClient, "server-ipv6": .notClient, "push": .notClient, "client-config-dir": .notClient
    ]
    private static let flags: Set<String> = ["float", "remote-random"]
    private static let numbers: [String: ClosedRange<Int>] = [
        "reneg-sec": 0...2_592_000, "hand-window": 1...600, "tls-timeout": 1...600, "server-poll-timeout": 1...120,
        "tun-mtu": 576...65_535, "key-direction": 0...1
    ]
    private static let ciphers: Set<String> = ["cipher", "data-ciphers", "data-ciphers-fallback", "ncp-ciphers"]
    /// Names, suites and lists for the engine: letters, digits and separators.
    private static let words: [String: ClosedRange<Int>] = [
        "auth": 1...1, "tls-version-min": 1...2, "tls-cipher": 1...1, "tls-ciphersuites": 1...1, "tls-groups": 1...1,
        "tls-cert-profile": 1...1, "remote-cert-ku": 0...8, "remote-cert-eku": 1...1, "comp-lzo": 0...1, "compress": 0...1,
        "mssfix": 0...2
    ]
    private static let connectionBlock: Set<String> = [
        "remote", "proto", "port", "rport", "nobind", "bind", "lport", "connect-timeout", "connect-retry", "connect-retry-max",
        "explicit-exit-notify", "float"
    ]

    private struct Directive { let name: String; var arguments: [String]; let line: Int }
    private struct Block { let name: String; let content: String; let line: Int }

    /// `files` holds what the user chose for the names in `missing`.
    public static func read(_ data: Data, files: [String: Data] = [:]) throws -> OVDocument {
        let (directives, blocks) = try split(text(data))
        var kept: [[String]] = []
        var single: [String: [String]] = [:]
        var materials: [OVMaterial: String] = [:]
        var missing: [String] = []
        var notes: Set<OVNote> = []
        var account = false, username: String?, password: String?
        var tolerated: Set<String> = []
        for item in directives where item.name == "ignore-unknown-option" { tolerated.formUnion(item.arguments) }

        func keep(_ item: Directive, _ arguments: [String]) throws {
            let value = [item.name] + arguments
            if let old = single[item.name] {
                guard old == value else { throw OVImportError(.duplicate, line: item.line, name: item.name) }
                return
            }
            single[item.name] = value
            kept.append(value)
        }
        func add(_ kind: OVMaterial, _ content: String, line: Int?, name: String) throws {
            let value = try material(kind, content, line: line, name: name)
            if let old = materials[kind], old != value { throw OVImportError(.duplicate, line: line, name: kind.rawValue) }
            materials[kind] = value
        }
        let chosen = Dictionary(files.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })

        for item in directives {
            let name = item.name
            func bad() -> OVImportError { OVImportError(.value, line: item.line, name: name) }
            if let kind = OVMaterial(rawValue: name) {
                guard let path = item.arguments.first, item.arguments.count <= 2 else { throw bad() }
                if item.arguments.count == 2 {
                    // `tls-auth file direction`; every other second word means a directory.
                    guard kind == .tlsAuth, ["0", "1"].contains(item.arguments[1]) else {
                        throw OVImportError(.unsupported, line: item.line, name: name)
                    }
                    try keep(.init(name: "key-direction", arguments: [], line: item.line), [item.arguments[1]])
                }
                if path == "[inline]" { continue }
                let file = String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? "")
                guard !file.isEmpty, file != ".", file != ".." else { throw bad() }
                if let bytes = chosen[file.lowercased()] {
                    guard bytes.count <= byteLimit, let value = String(data: bytes, encoding: .utf8) else {
                        throw OVImportError(.material, name: file)
                    }
                    try add(kind, value, line: nil, name: file)
                } else if !missing.contains(file) { missing.append(file) }
                continue
            }
            if name == "auth-user-pass" { account = true; continue } // A file of its own is never read; the app asks.
            if name == "dev" || name == "dev-type" {
                guard let value = item.arguments.first, item.arguments.count == 1 else { throw bad() }
                if value.hasPrefix("tap") { throw OVImportError(.tap, line: item.line) }
                guard value.hasPrefix("tun") || name == "dev" && value.hasPrefix("utun") else { throw bad() }
                continue
            }
            if ["remote", "proto", "port", "rport"].contains(name) { continue }
            if name == "mode" {
                guard item.arguments == ["p2p"] else { throw OVImportError(.notClient, line: item.line) }
                continue
            }
            if ciphers.contains(name) {
                guard item.arguments.count == 1, isWord(item.arguments[0]) else { throw bad() }
                let list = item.arguments[0].uppercased().split(separator: ":")
                guard !list.isEmpty else { throw bad() }
                guard !list.contains("NONE") else { throw OVImportError(.unencrypted, line: item.line) }
                try keep(item, item.arguments); continue
            }
            if name == "remote-cert-tls" || name == "ns-cert-type" {
                guard item.arguments == ["server"] else { throw OVImportError(.notClient, line: item.line) }
                try keep(item, item.arguments); continue
            }
            if name == "verify-x509-name" {
                guard (1...2).contains(item.arguments.count), !item.arguments[0].isEmpty,
                      item.arguments.count == 1 || ["name", "name-prefix", "subject"].contains(item.arguments[1]) else { throw bad() }
                try keep(item, item.arguments); continue
            }
            if name == "dhcp-option" {
                // The engine puts this resolver next to the server's own. Everything else is Windows or IPv6.
                if item.arguments.count == 2, item.arguments[0].uppercased() == "DNS", WGValidation.ip(item.arguments[1]) == 4 {
                    kept.append([name, "DNS", item.arguments[1]])
                } else { notes.insert(.routes) }
                continue
            }
            if let range = numbers[name] {
                guard item.arguments.count == 1, let value = Int(item.arguments[0]), String(value) == item.arguments[0],
                      range.contains(value) else { throw bad() }
                try keep(item, item.arguments); continue
            }
            if let count = words[name] {
                guard count.contains(item.arguments.count), item.arguments.allSatisfy(isWord) else { throw bad() }
                try keep(item, item.arguments); continue
            }
            if flags.contains(name) { try keep(item, []); continue }
            if scripts.contains(name) { notes.insert(.scripts); continue }
            if routes.contains(name) { notes.insert(.routes); continue }
            if ignored.contains(name) || tolerated.contains(name) { continue }
            if let code = refused[name] { throw OVImportError(code, line: item.line, name: name) }
            if name.hasPrefix("pkcs11") { throw OVImportError(.hardwareKey, line: item.line) }
            throw OVImportError(.unsupported, line: item.line, name: name)
        }

        var servers: [OVServer] = [], skipped = false
        func collect(_ values: [Directive], inherited: [Directive]) throws {
            func last(_ names: [String]) -> Directive? {
                values.last { names.contains($0.name) } ?? inherited.last { names.contains($0.name) }
            }
            for item in values where item.name == "remote" {
                func bad() -> OVImportError { OVImportError(.value, line: item.line, name: "remote") }
                guard (1...3).contains(item.arguments.count) else { throw bad() }
                let port = item.arguments.count > 1 ? item.arguments[1] : last(["port", "rport"])?.arguments.first ?? "1194"
                let kind = (item.arguments.count > 2 ? item.arguments[2] : last(["proto"])?.arguments.first ?? "udp").lowercased()
                guard ["udp", "udp4", "udp6", "tcp", "tcp4", "tcp6", "tcp-client", "tcp4-client", "tcp6-client"].contains(kind) else { throw bad() }
                let host = item.arguments[0]
                if kind.contains("6") || WGValidation.ip(host) == 6 { skipped = true; continue }
                guard let number = Int(port), String(number) == port,
                      let server = try? OVServer(host: host, port: number, tcp: kind.hasPrefix("tcp")) else { throw bad() }
                if !servers.contains(server) { servers.append(server) }
            }
        }
        try collect(directives, inherited: [])
        for block in blocks {
            switch block.name {
            case "connection":
                let (inner, nested) = try split(block.content, offset: block.line)
                guard nested.isEmpty else { throw OVImportError(.syntax, line: block.line) }
                for item in inner where !connectionBlock.contains(item.name) {
                    throw OVImportError(refused[item.name] ?? .unsupported, line: item.line, name: item.name)
                }
                try collect(inner, inherited: directives)
            case "auth-user-pass":
                account = true
                let lines = block.content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                if let value = lines.first, isCredential(value) { username = value }
                if lines.count > 1, isCredential(lines[1]) { password = lines[1] }
            case "dh": continue
            default:
                guard let kind = OVMaterial(rawValue: block.name) else {
                    throw OVImportError(refused[block.name] ?? .unsupported, line: block.line, name: block.name)
                }
                try add(kind, block.content, line: block.line, name: block.name)
            }
        }
        if skipped { notes.insert(.ipv6Servers) }
        let names = Set(directives.map(\.name))
        guard names.contains("client") || names.contains("tls-client") && names.contains("pull") else { throw OVImportError(.notClient) }
        guard !servers.isEmpty else { throw OVImportError(skipped ? .ipv6 : .server) }
        guard servers.count <= OVMetadata.maximumServers else { throw OVImportError(.limit) }
        if !missing.isEmpty {
            return .init(missing: missing, profile: nil, notes: notes, username: username, password: password)
        }
        guard materials[.ca] != nil else { throw OVImportError(.authority) }
        guard (materials[.cert] == nil) == (materials[.key] == nil), account || materials[.cert] != nil else {
            throw OVImportError(.identity)
        }
        guard materials[.tlsAuth] == nil || materials[.tlsCrypt] == nil else {
            throw OVImportError(.duplicate, name: "tls-crypt")
        }
        let key = materials[.key] ?? ""
        let metadata = OVMetadata(formatVersion: 1, servers: servers, needsAccount: account,
                                  lockedKey: key.contains("ENCRYPTED"), hasCertificate: materials[.cert] != nil)
        try metadata.validate()
        let cbc = kept.contains { ciphers.contains($0[0]) && $0[1].uppercased().contains("AES-") && $0[1].uppercased().contains("-CBC") }
        let profile = OVProfile(metadata: metadata, allowsCBC: cbc, directives: kept, materials: materials)
        guard profile.text().utf8.count <= byteLimit else { throw OVImportError(.limit) }
        return .init(missing: [], profile: profile, notes: notes, username: username, password: password)
    }

    /// One line without control characters, as the protocol sends it.
    public static func isCredential(_ value: String) -> Bool {
        (1...512).contains(value.utf8.count) && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// WireGuard files start with a section; an OpenVPN file never has one.
    public static func looksLikeWireGuard(_ data: Data) -> Bool {
        guard let text = try? text(data) else { return false }
        return text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "[interface]" }
    }

    private static func isWord(_ value: String) -> Bool {
        (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:+@!,=".utf8.contains($0)
        }
    }

    private static func text(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= byteLimit else { throw OVImportError(data.isEmpty ? .syntax : .limit) }
        guard var value = String(data: data, encoding: .utf8) else { throw OVImportError(.text) }
        if value.first == "\u{feff}" { value.removeFirst() }
        value = value.replacingOccurrences(of: "\r\n", with: "\n")
        guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\t" && $0 != "\n" }) else {
            throw OVImportError(.text)
        }
        return value
    }

    private static func split(_ text: String, offset: Int = 0) throws -> ([Directive], [Block]) {
        var directives: [Directive] = [], blocks: [Block] = []
        var open: (name: String, line: Int, content: [String])?
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = offset + index + 1
            let value = raw.trimmingCharacters(in: .whitespaces)
            if var block = open {
                if value == "</\(block.name)>" {
                    blocks.append(.init(name: block.name, content: block.content.joined(separator: "\n"), line: block.line))
                    open = nil
                } else { block.content.append(value); open = block }
                continue
            }
            if value.hasPrefix("<"), value.hasSuffix(">"), !value.hasPrefix("</") {
                let name = String(value.dropFirst().dropLast())
                guard isName(name) else { throw OVImportError(.syntax, line: line) }
                open = (name, line, []); continue
            }
            guard value.utf8.count <= 1024 else { throw OVImportError(.syntax, line: line) }
            var parts = try tokens(value, line: line)
            guard !parts.isEmpty else { continue }
            // `setenv opt name …` is a directive that older programs may skip. Other variables
            // are for scripts, which never run here.
            if parts[0] == "setenv" {
                guard parts.count > 2, parts[1] == "opt" else { continue }
                parts.removeFirst(2)
                let name = parts[0]
                guard isName(name) else { throw OVImportError(.syntax, line: line) }
                guard ciphers.contains(name) || words[name] != nil || numbers[name] != nil || name == "verify-x509-name" ||
                      name == "remote-cert-tls" || refused[name] != nil else { continue }
            }
            var name = parts[0]
            if name.hasPrefix("--") { name.removeFirst(2) }
            guard isName(name) else { throw OVImportError(.syntax, line: line) }
            directives.append(.init(name: name, arguments: Array(parts.dropFirst()), line: line))
            guard directives.count <= 1024 else { throw OVImportError(.limit) }
        }
        if let open { throw OVImportError(.syntax, line: open.line) }
        return (directives, blocks)
    }
    private static func isName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Words, quotes, backslashes and comments as OpenVPN reads them. What could not be
    /// written again without doubt, a quote or backslash inside a word, is only accepted in
    /// the paths of files, which are never written again.
    private static func tokens(_ line: String, line number: Int) throws -> [String] {
        var result: [String] = [], word = "", inside = false, quote: Character?, escaped = false
        for character in line {
            if escaped { word.append(character); escaped = false; continue }
            if let mark = quote {
                if character == mark { quote = nil }
                else if character == "\\", mark == "\"" { escaped = true }
                else { word.append(character) }
                continue
            }
            switch character {
            case " ", "\t":
                if inside { result.append(word); word = ""; inside = false }
            case "#", ";":
                if !inside { return result }
                word.append(character)
            case "\"", "'": quote = character; inside = true
            case "\\": escaped = true; inside = true
            default: word.append(character); inside = true
            }
        }
        guard quote == nil, !escaped else { throw OVImportError(.syntax, line: number) }
        if inside { result.append(word) }
        let isPath = result.first.map { OVMaterial(rawValue: $0) != nil || scripts.contains($0) || ignored.contains($0) || $0 == "auth-user-pass" } ?? true
        guard isPath || !result.contains(where: { $0.contains("\"") || $0.contains("\\") }) else {
            throw OVImportError(.syntax, line: number)
        }
        return result
    }

    /// Only the PEM parts; providers often add readable text around them.
    private static func material(_ kind: OVMaterial, _ content: String, line: Int?, name: String) throws -> String {
        func bad() -> OVImportError { OVImportError(.material, line: line, name: name) }
        var parts: [String] = [], current: [String] = [], label: String?
        for raw in content.split(whereSeparator: \.isNewline) {
            let value = raw.trimmingCharacters(in: .whitespaces)
            if let open = label {
                guard value.utf8.count <= 128, value.utf8.allSatisfy({ (32...126).contains($0) && $0 != 60 && $0 != 62 }) else { throw bad() }
                current.append(value)
                if value == "-----END \(open)-----" {
                    parts.append(current.joined(separator: "\n"))
                    current = []; label = nil
                } else if value.hasPrefix("-----") { throw bad() }
            } else if value.hasPrefix("-----BEGIN "), value.hasSuffix("-----") {
                let found = String(value.dropFirst(11).dropLast(5))
                guard kind.labels.contains(found) else { throw bad() }
                label = found; current = [value]
            }
        }
        guard label == nil, !parts.isEmpty, kind.many || parts.count == 1 else { throw bad() }
        return parts.joined(separator: "\n")
    }
}

/// Reads one file the user chose, never one that a configuration names by itself.
public enum OVFileReader {
    public static func read(_ url: URL) throws -> Data {
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw OVImportError(.read) }
        let fd = url.path.withCString { open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard fd >= 0 else { throw OVImportError(.read) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw OVImportError(.read) }
        guard info.st_size > 0, info.st_size <= OpenVPNImport.byteLimit else { throw OVImportError(info.st_size > 0 ? .limit : .syntax) }
        guard let data = try? handle.read(upToCount: OpenVPNImport.byteLimit + 1), data.count <= OpenVPNImport.byteLimit else {
            throw OVImportError(.read)
        }
        return data
    }
}
