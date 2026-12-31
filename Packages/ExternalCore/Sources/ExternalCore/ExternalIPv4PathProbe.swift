// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
#endif
import PolicyCore

/// Source selection does not send a datagram. Only connect443 initiates traffic,
/// always a single TCP handshake to a fixed IPv4 literal, without payload.
public enum ExternalIPv4PathProbe {
    public enum Sample: String, CaseIterable, Sendable {
        case lower = "1.1.1.1"
        case upper = "223.5.5.5"
        public var address: IPv4Address {
            switch self {
            case .lower: Self.first
            case .upper: Self.second
            }
        }
        private static let first = try! IPv4Address(Sample.lower.rawValue)
        private static let second = try! IPv4Address(Sample.upper.rawValue)
    }

    /// Samples that the user's own direct rules do not already send out directly.
    /// Only these say anything about the path that everything else takes.
    public static func samples<Sites: Collection>(outside sites: Sites) -> [Sample] where Sites.Element == IPv4CIDR {
        Sample.allCases.filter { sample in !sites.contains { $0.contains(sample.address) } }
    }

    #if os(macOS)
    public enum Selection: Equatable, Sendable {
        case selected(UInt32), unreachable, unknown
        public var address: UInt32? {
            guard case .selected(let value) = self else { return nil }
            return value
        }
    }

    private static func openSocket(_ kind: Int32, _ index: UInt32?) -> Int32? {
        let fd = socket(AF_INET, kind, 0)
        guard fd >= 0 else { return nil }
        if var index {
            guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0 else {
                close(fd)
                return nil
            }
        }
        return fd
    }

    static func peer(_ host: IPv4Address) -> sockaddr_in {
        var peer = sockaddr_in()
        peer.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        peer.sin_family = sa_family_t(AF_INET)
        peer.sin_port = UInt16(443).bigEndian
        peer.sin_addr.s_addr = host.rawValue.bigEndian
        return peer
    }

    private static func dial(_ fd: Int32, _ host: IPv4Address) -> Int32 {
        var peer = peer(host)
        return withUnsafePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 ? 0 : errno
            }
        }
    }

    private static func localAddress(_ fd: Int32) -> UInt32? {
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0, local.sin_family == AF_INET else { return nil }
        return UInt32(bigEndian: local.sin_addr.s_addr)
    }

    public static func source(_ sample: Sample, _ index: UInt32?) -> Selection {
        selectSource(sample.address, index)
    }

    /// Whether a connection bound to the interface finds no route of its own. With
    /// both samples covered by the user's rules nothing can be asked; assume so.
    public static func needsScopedHosts<Sites: Collection>(_ index: UInt32, sites: Sites) -> Bool where Sites.Element == IPv4CIDR {
        guard let sample = samples(outside: sites).last else { return true }
        return source(sample, index) == .unreachable
    }

    public static func selection(_ address: IPv4Address, boundTo index: UInt32?) -> Selection {
        selectSource(address, index)
    }

    /// Where the system would send a connection of an ordinary program, by interface name.
    public enum Way: Hashable, Sendable {
        case tunnel(String), direct(String), none, unknown
    }

    /// One answer for each address, in their order. Nothing is sent (ADR-DIAG-SITE-01).
    public static func ways(_ addresses: [IPv4Address]) -> [Way] {
        guard !addresses.isEmpty else { return [] }
        let owners = interfaces()
        return addresses.map { address in
            switch selection(address, boundTo: nil) {
            case .unreachable: .none
            case .unknown: .unknown
            case .selected(let source): way(owners[source] ?? [])
            }
        }
    }

    /// An address that no interface has, or more than one, does not tell which is used.
    static func way(_ owners: Set<Way>) -> Way { owners.count == 1 ? owners.first! : .unknown }

    /// The interfaces of each local address. A tunnel is told apart as in
    /// `ExternalSystemSnapshotReader`.
    private static func interfaces() -> [UInt32: Set<Way>] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [:] }
        defer { freeifaddrs(first) }
        var result: [UInt32: Set<Way>] = [:]
        for node in sequence(first: first, next: { $0.pointee.ifa_next }).prefix(8192) {
            let entry = node.pointee
            guard let socket = entry.ifa_addr, socket.pointee.sa_family == UInt8(AF_INET), entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let raw = UnsafeRawPointer(socket).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let name = String(cString: entry.ifa_name)
            let tunnel = entry.ifa_flags & UInt32(IFF_POINTOPOINT) != 0 || name.hasPrefix("utun") || name.hasPrefix("tun")
            result[UInt32(bigEndian: raw), default: []].insert(tunnel ? .tunnel(name) : .direct(name))
        }
        return result
    }

    private static func selectSource(_ host: IPv4Address, _ index: UInt32?) -> Selection {
        guard index != 0, let fd = openSocket(SOCK_DGRAM, index) else { return .unknown }
        defer { close(fd) }
        let status = dial(fd, host)
        if status == ENETUNREACH { return .unreachable }
        guard status == 0, let address = localAddress(fd) else { return .unknown }
        return .selected(address)
    }

    public enum TCPError: Error, Sendable {
        case socket(Int32)
    }

    public static func connect443(_ sample: Sample = .lower, boundTo index: UInt32?,
                                  cancelled: @Sendable () -> Bool = { false }) async throws -> UInt32? {
        try Task.checkCancellation()
        guard index != 0, !cancelled(), let fd = openSocket(SOCK_STREAM, index) else { return nil }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        let result = dial(fd, sample.address)
        guard result == 0 || result == EINPROGRESS else { throw TCPError.socket(result) }
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline && !cancelled() {
            try Task.checkCancellation()
            var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let count = poll(&event, 1, 0)
            if count == 0 || (count < 0 && errno == EINTR) {
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard count == 1, getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return nil }
            guard error == 0 else { throw TCPError.socket(error) }
            guard event.revents & Int16(POLLOUT) != 0 else { return nil }
            return localAddress(fd)
        }
        throw TCPError.socket(cancelled() ? ECANCELED : ETIMEDOUT)
    }
    #endif
}
