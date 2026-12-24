// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
import Security
import SystemConfiguration

public struct ScopedCommand: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case begin, require, stop }
    public let session: UUID
    public let sequence: UInt64
    public let index: UInt32
    public let action: Action
    public let addresses: [UInt32]
    public init(_ session: UUID, _ sequence: UInt64, _ index: UInt32, _ action: Action, _ addresses: [UInt32]) {
        self.session = session
        self.sequence = sequence
        self.index = index
        self.action = action
        self.addresses = addresses
    }
}

public struct ScopedReceipt: Codable, Sendable {
    public let session: UUID
    public let sequence: UInt64
    public let accepted: Bool
    public init(_ command: ScopedCommand, accepted: Bool) {
        session = command.session
        sequence = command.sequence
        self.accepted = accepted
    }
}

/// One authenticated local stream, owned by one serial worker. Never accept
/// a caller-supplied PID, team, file location, gateway or program name.
public final class ScopedChannel {
    public enum Failure: Error { case socket, identity, timeout, protocolMismatch }
    private static let location = "/private/var/run/io.github.xiaodou997.VPNSplitter.InterfaceTrial/broker"
    private static let hostID = "io.github.xiaodou997.VPNSplitter.FlowProbe"
    private static let serviceID = "io.github.xiaodou997.VPNSplitter.ScopeAgent"
    private let fd: Int32
    private let uid: uid_t
    private let serving: Bool

    private static func console() throws -> uid_t {
        var user: uid_t = 0
        var group: gid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &user, &group) != nil, user != 0 else { throw Failure.identity }
        return user
    }

    private static func verify(_ code: SecCode, service: Bool, team: String) throws {
        let id = service ? serviceID : hostID
        var rule = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        if !service { rule += " and info[VPNApplicationSplit] = \"TrialV6\"" }
        for key in ["get-task-allow", "cs.disable-library-validation", "cs.allow-dyld-environment-variables",
                    "cs.allow-unsigned-executable-memory"] {
            rule += " and ! (entitlement[\"com.apple.security.\(key)\"] exists)"
        }
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: 0)
        guard SecCodeCheckValidity(code, flags, try ExternalControlIdentity.compiledRequirement(rule)) == errSecSuccess,
              SecCodeCopyStaticCode(code, flags, &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], let status = fields[kSecCodeInfoFlags as String] as? NSNumber,
              status.uint32Value & 0x10000 != 0 else { throw Failure.identity }
    }

    private static func ownTeam(service: Bool) throws -> String {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: 0)
        guard SecCodeCopySelf(flags, &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, flags, &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], let team = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw Failure.identity
        }
        try verify(code, service: service, team: team)
        return team
    }

    private init(_ socket: Int32, service: Bool, owner: uid_t, team: String) throws {
        var peer: uid_t = 0
        var group: gid_t = 0
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        var code: SecCode?
        var on: Int32 = 1
        guard getpeereid(socket, &peer, &group) == 0, peer == (service ? owner : 0),
              getsockopt(socket, 0, LOCAL_PEERTOKEN, &token, &size) == 0, size == MemoryLayout.size(ofValue: token),
              setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0, fcntl(socket, F_SETFD, FD_CLOEXEC) == 0 else { throw Failure.identity }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess, let code else {
            throw Failure.identity
        }
        try Self.verify(code, service: !service, team: team)
        fd = socket
        serving = service
        uid = owner
    }
    deinit { close(fd) }

    private static func endpoint(_ socket: Int32, bindOnly: Bool) throws {
        var address = sockaddr_un()
        let bytes = Array(location.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.socket }
        address.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let status = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bindOnly ? Darwin.bind(socket, $0, length) : Darwin.connect(socket, $0, length)
            }
        }
        guard status == 0 else { throw Failure.socket }
    }

    public static func connect() throws -> ScopedChannel {
        let user = try console()
        guard getuid() == user, geteuid() == user else { throw Failure.identity }
        let team = try ownTeam(service: false)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket }
        do {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.socket }
            try endpoint(fd, bindOnly: false)
            return try .init(fd, service: false, owner: user, team: team)
        } catch { close(fd); throw error }
    }

    /// Caller holds the root-only trial journal lock for the entire lifetime.
    public static func acceptOne(cancelled: () -> Bool) throws -> ScopedChannel {
        guard getuid() == 0, geteuid() == 0 else { throw Failure.identity }
        let user = try console(), team = try ownTeam(service: true)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket }
        defer { close(fd) }
        var old = stat()
        if lstat(location, &old) == 0 {
            guard old.st_uid == 0, old.st_mode & S_IFMT == S_IFSOCK, unlink(location) == 0 else { throw Failure.socket }
        }
        try endpoint(fd, bindOnly: true)
        defer { unlink(location) }
        guard chmod(location, 0o666) == 0, listen(fd, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw Failure.socket
        }
        let deadline = ContinuousClock.now + .seconds(60)
        while !cancelled(), ContinuousClock.now < deadline {
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&item, 1, 200) <= 0 { continue }
            let peer = Darwin.accept(fd, nil, nil)
            guard peer >= 0 else { throw Failure.socket }
            do { return try .init(peer, service: true, owner: user, team: team) }
            catch { close(peer); throw error }
        }
        throw Failure.timeout
    }

    private func transfer(_ data: inout Data, sending: Bool, deadline: ContinuousClock.Instant,
                          tick: () throws -> Void) throws {
        try data.withUnsafeMutableBytes { buffer in
            guard let pointer = buffer.baseAddress else { throw Failure.socket }
            var offset = 0
            while offset < buffer.count {
                try tick()
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                var item = pollfd(fd: fd, events: Int16(sending ? POLLOUT : POLLIN), revents: 0)
                let status = poll(&item, 1, 200)
                if status == 0 || (status < 0 && errno == EINTR) { continue }
                guard status > 0 else { throw Failure.socket }
                let n = sending ? Darwin.write(fd, pointer + offset, buffer.count - offset) :
                    Darwin.read(fd, pointer + offset, buffer.count - offset)
                guard n > 0 else { throw Failure.socket }
                offset += n
            }
        }
    }

    private func send<T: Encodable>(_ message: T) throws {
        let body = try JSONEncoder().encode(message)
        guard (1...1024).contains(body.count) else { throw Failure.protocolMismatch }
        var frame = Data([UInt8(body.count >> 8), UInt8(body.count & 255)]) + body
        try transfer(&frame, sending: true, deadline: .now + .seconds(2), tick: {})
    }
    private func receive<T: Decodable>(tick: () throws -> Void) throws -> T {
        let deadline = ContinuousClock.now + .seconds(9)
        var header = Data(count: 2)
        try transfer(&header, sending: false, deadline: deadline, tick: tick)
        let count = Int(header[0]) * 256 + Int(header[1])
        guard (1...1024).contains(count), try Self.console() == uid else { throw Failure.protocolMismatch }
        var body = Data(count: count)
        try transfer(&body, sending: false, deadline: deadline, tick: tick)
        return try JSONDecoder().decode(T.self, from: body)
    }
    public func request(_ command: ScopedCommand) throws {
        guard !serving else { throw Failure.protocolMismatch }
        try send(command)
        let receipt: ScopedReceipt = try receive(tick: {})
        guard receipt.session == command.session, receipt.sequence == command.sequence, receipt.accepted else {
            throw Failure.protocolMismatch
        }
    }
    public func next(tick: () throws -> Void) throws -> ScopedCommand {
        guard serving else { throw Failure.protocolMismatch }
        return try receive(tick: tick)
    }
    public func acknowledge(_ command: ScopedCommand) throws { try send(ScopedReceipt(command, accepted: true)) }
}
#endif
