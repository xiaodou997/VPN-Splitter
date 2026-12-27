// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import PolicyCore
import SystemConfiguration

/// Read-only, for the site question (ADR-EX-IP6-02). No socket here sends data.
/// A selected local address is evidence of system source selection only.
public enum ExternalIPv6PathProbe {
    public typealias Way = ExternalIPv4PathProbe.Way
    struct Owner: Hashable {
        let index: UInt32
        let way: Way
    }
    private typealias Owners = [IPv6Address: Set<Owner>]

    /// The two interfaces already identified by an active IPv4 session. Their names alone
    /// cannot establish whether either interface also has an IPv6 path.
    public struct Pair: Sendable, Equatable {
        public let network: String, tunnel: String
        let networkIndex: UInt32, tunnelIndex: UInt32
        public init?(_ network: ExternalInterface, _ tunnel: ExternalInterface) {
            guard network.isUp, !network.isTunnelCandidate, tunnel.isUp, tunnel.isTunnelCandidate,
                  let a = network.linkIndex, let b = tunnel.linkIndex, a != b, a > 0, b > 0,
                  !network.name.isEmpty, !tunnel.name.isEmpty, network.name != tunnel.name else { return nil }
            self.network = network.name; self.tunnel = tunnel.name
            networkIndex = a; tunnelIndex = b
        }
    }

    public enum Comparison: Sendable, Equatable { case hasSource, noPath, uncertain }

    /// A second socket, scoped to the physical interface. Never used to send traffic.
    /// Only compare destinations that the original VPN currently takes.
    public static func compare(_ addresses: [IPv6Address], _ system: [Way], _ pair: Pair) -> Comparison? {
        guard comparable(addresses, system, pair) else { return nil }
        guard let owners = interfaces(),
              pair.network.withCString({ if_nametoindex($0) }) == pair.networkIndex,
              pair.tunnel.withCString({ if_nametoindex($0) }) == pair.tunnelIndex else { return .uncertain }
        let scoped = addresses.map { selection($0, owners, boundTo: pair.networkIndex) }
        guard addresses.map({ selection($0, owners) }) == system, interfaces() == owners else { return .uncertain }
        return comparison(scoped, pair)
    }

    static func comparable(_ addresses: [IPv6Address], _ system: [Way], _ pair: Pair) -> Bool {
        !addresses.isEmpty && addresses.count == system.count && addresses.allSatisfy { $0.rawValue >> 125 == 1 }
            && system.allSatisfy { $0 == .tunnel(pair.tunnel) }
    }

    static func comparison(_ scoped: [Way], _ pair: Pair) -> Comparison {
        guard !scoped.isEmpty else { return .uncertain }
        if scoped.allSatisfy({ $0 == .direct(pair.network) }) { return .hasSource }
        if scoped.allSatisfy({ $0 == .none }) { return .noPath }
        return .uncertain
    }

    /// The scope of a link-local destination cannot be guessed. Mapped addresses would
    /// ask an IPv6 socket an IPv4 question. Do not turn either into evidence of IPv6.
    public static func canQuery(_ address: IPv6Address) -> Bool {
        let raw = address.rawValue
        return raw != 0 && raw >> 120 != 0xff && raw >> 118 != 0x3fa && raw >> 32 != 0xffff
    }

    static func address(_ value: in6_addr) -> IPv6Address {
        IPv6Address(rawValue: withUnsafeBytes(of: value) { UInt128(bigEndian: $0.loadUnaligned(as: UInt128.self)) })
    }

    static func way(_ owners: Set<Owner>, scope: UInt32) -> Way {
        let candidates = owners.filter { scope == 0 || $0.index == scope }
        guard candidates.count == 1, let owner = candidates.first, owner.index != 0 else { return .unknown }
        return owner.way
    }

    /// Keep the two observations on either side of the kernel lookup together. Reuse of
    /// an address on another interface, or disappearance of the address, invalidates it.
    public static func ways(_ addresses: [IPv6Address]) -> [Way] {
        guard !addresses.isEmpty else { return [] }
        let unknown = Array(repeating: Way.unknown, count: addresses.count)
        guard let before = interfaces() else { return unknown }
        let answers = addresses.map { selection($0, before) }
        guard interfaces() == before else { return unknown }
        return answers
    }

    private static func interfaces() -> Owners? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        let physical = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []).compactMap { item -> String? in
            let kind = SCNetworkInterfaceGetInterfaceType(item) as String?
            guard kind == (kSCNetworkInterfaceTypeEthernet as String) || kind == (kSCNetworkInterfaceTypeIEEE80211 as String) else { return nil }
            return SCNetworkInterfaceGetBSDName(item) as String?
        }
        var result: Owners = [:], count = 0
        for node in sequence(first: first, next: { $0.pointee.ifa_next }) {
            count += 1
            guard count <= 8192 else { return nil }
            let entry = node.pointee
            guard let sa = entry.ifa_addr, sa.pointee.sa_family == AF_INET6, entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            guard sa.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size, let name = entry.ifa_name else { return nil }
            let index = if_nametoindex(name)
            guard index != 0 else { return nil }
            let local = UnsafeRawPointer(sa).loadUnaligned(as: sockaddr_in6.self)
            let id = String(cString: name)
            let path: Way
            if id.hasPrefix("utun") || id.hasPrefix("tun") { path = .tunnel(id) }
            else if entry.ifa_flags & UInt32(IFF_LOOPBACK) != 0 || physical.contains(id) { path = .direct(id) }
            else { path = .unknown }
            result[address(local.sin6_addr), default: []].insert(.init(index: index, way: path))
        }
        return result
    }

    private static func selection(_ destination: IPv6Address, _ owners: Owners, boundTo index: UInt32? = nil) -> Way {
        guard canQuery(destination) else { return .unknown }
        let fd = socket(AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { return .unknown }
        defer { close(fd) }
        if var index {
            guard setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return .unknown }
        }
        var remote = sockaddr_in6()
        remote.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        remote.sin6_family = sa_family_t(AF_INET6)
        remote.sin6_port = UInt16(443).bigEndian
        withUnsafeMutableBytes(of: &remote.sin6_addr) { $0.storeBytes(of: destination.rawValue.bigEndian, as: UInt128.self) }
        let status = withUnsafePointer(to: &remote) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 ? 0 : errno
            }
        }
        if status == ENETUNREACH || status == EHOSTUNREACH || status == EADDRNOTAVAIL { return .none }
        guard status == 0 else { return .unknown }
        var local = sockaddr_in6()
        var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let result = withUnsafeMutablePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0, length == MemoryLayout<sockaddr_in6>.size, local.sin6_family == AF_INET6 else { return .unknown }
        if let index, local.sin6_scope_id != 0, index != local.sin6_scope_id { return .unknown }
        return way(owners[address(local.sin6_addr)] ?? [], scope: index ?? local.sin6_scope_id)
    }
}
#endif
