// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
import PolicyCore

/// The kernel dump that netstat prints, decoded in process with the same
/// meaning. Any unknown field rejects the whole table. Read-only; nothing is
/// cached. `ExternalRouteSource` decides when its result may be used.
public struct ExternalNativeRouteTable: Sendable {
    public enum Failure: String, Error, Sendable {
        case limits, read, frame, address, gateway, mask, flags, interface, empty
    }
    public private(set) var rows: Set<ExternalRoute>
    /// Protocol clones that netstat omits without -a, and shortened masks.
    public private(set) var hidden = 0
    public private(set) var compactMasks = 0
    public init(rows: Set<ExternalRoute> = []) { self.rows = rows }

    public static func read() throws -> Self {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP2, 0]
        var bytes = Data()
        // The table can grow between the size query and the copy.
        for attempt in 1...3 {
            var count = 0
            guard sysctl(&mib, 6, nil, &count, nil, 0) == 0 else { throw Failure.read }
            guard (1...ExternalRouteTable.maximumBytes).contains(count) else { throw Failure.limits }
            bytes = Data(count: count)
            let status = bytes.withUnsafeMutableBytes { sysctl(&mib, 6, $0.baseAddress, &count, nil, 0) }
            if status == 0, count <= bytes.count { bytes.count = count; break }
            guard status != 0, errno == ENOMEM, attempt < 3 else { throw Failure.read }
        }
        return try decode(bytes, now: time(nil)) { index in
            var buffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            guard if_indextoname(UInt32(index), &buffer) != nil else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }

    static func decode(_ data: Data, now: time_t, interfaceName: (UInt16) -> String?) throws -> Self {
        guard data.count <= ExternalRouteTable.maximumBytes, now > 0 else { throw Failure.limits }
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var result = Self()
            var names: [UInt16: String] = [:]
            var cursor = 0
            let size = MemoryLayout<rt_msghdr2>.size
            while cursor < bytes.count {
                guard result.rows.count + result.hidden < 8192 else { throw Failure.limits }
                guard bytes.count - cursor >= size else { throw Failure.frame }
                let h = bytes.loadUnaligned(fromByteOffset: cursor, as: rt_msghdr2.self)
                let end = cursor + Int(h.rtm_msglen)
                guard h.rtm_version == RTM_VERSION, h.rtm_type == RTM_GET2,
                      h.rtm_msglen >= size, end <= bytes.count, h.rtm_index != 0,
                      h.rtm_addrs & ~(RTA_DST | RTA_GATEWAY | RTA_NETMASK | RTA_GENMASK | RTA_IFA) == 0 else {
                    throw Failure.frame
                }
                // The fixed netstat command does not request -a, so it never shows
                // these. Their other fields cannot matter and are not judged. Keep
                // this presentation filter distinct from the epoch comparator.
                if h.rtm_flags & RTF_WASCLONED != 0 && h.rtm_parentflags & RTF_PRCLONING != 0 {
                    result.hidden += 1
                    cursor = end
                    continue
                }
                cursor += size
                var destination: UInt32?
                var gateway: String?
                var mask: UInt32?
                for slot in 0..<RTAX_MAX where h.rtm_addrs & (1 << slot) != 0 {
                    guard cursor < end else { throw Failure.frame }
                    let length = Int(bytes[cursor])
                    let stride = max(4, (length + 3) & ~3)
                    guard stride <= end - cursor else { throw Failure.frame }
                    let field = UnsafeRawBufferPointer(rebasing: bytes[cursor..<(cursor + length)])
                    switch slot {
                    case RTAX_DST: destination = try ipv4(field)
                    case RTAX_GATEWAY: gateway = try nextHop(field)
                    case RTAX_NETMASK:
                        mask = try netmask(field)
                        if length < MemoryLayout<sockaddr_in>.size { result.compactMasks += 1 }
                    case RTAX_IFA: _ = try ipv4(field)
                    case RTAX_GENMASK: break // Not shown by netstat.
                    default: throw Failure.frame
                    }
                    cursor += stride
                }
                guard cursor == end, let destination, let gateway else { throw Failure.frame }
                let bits: Int
                if h.rtm_flags & RTF_HOST != 0 {
                    guard mask == nil || mask == UInt32.max else { throw Failure.mask }
                    bits = 32
                } else {
                    guard let mask, destination & mask == destination else { throw Failure.mask }
                    bits = mask.nonzeroBitCount
                }
                let flags = try displayFlags(h.rtm_flags)
                if gateway.utf8.count(where: { $0 == 46 }) == 5,
                   flags != "UHLWI" && flags != "UHLWIi" && flags != "UHLWbI" {
                    throw Failure.gateway
                }
                guard let name = names[h.rtm_index] ?? interfaceName(h.rtm_index),
                      (1...Int(IF_NAMESIZE)-1).contains(name.utf8.count),
                      name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                            (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
                    throw Failure.interface
                }
                names[h.rtm_index] = name
                let expiry = h.rtm_rmx.rmx_expire
                let cidr = try IPv4CIDR(address: IPv4Address(rawValue: destination), prefixLength: bits)
                let row = ExternalRoute(destination: cidr, gateway: gateway, interface: name, flags: flags,
                                        isExpired: expiry != 0 && time_t(expiry) <= now)
                // Rows that differ only in what netstat omits show as one.
                result.rows.insert(row)
            }
            guard !result.rows.isEmpty else { throw Failure.empty }
            return result
        }
    }

    private static func ipv4(_ field: UnsafeRawBufferPointer) throws -> UInt32 {
        guard field.count == MemoryLayout<sockaddr_in>.size, field[1] == AF_INET else { throw Failure.address }
        return UInt32(bigEndian: field.loadUnaligned(as: sockaddr_in.self).sin_addr.s_addr)
    }

    private static func netmask(_ field: UnsafeRawBufferPointer) throws -> UInt32 {
        // Darwin radix masks can omit trailing zero bytes. The bytes preceding
        // sin_addr are opaque, including the byte in the family position.
        if field.isEmpty { return 0 }
        guard let start = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr),
              field.count > start, field.count <= MemoryLayout<sockaddr_in>.size else { throw Failure.mask }
        var mask: UInt32 = 0
        for i in 0..<4 {
            mask <<= 8
            if start + i < field.count { mask |= UInt32(field[start + i]) }
        }
        let zeros = ~mask
        guard zeros & (zeros &+ 1) == 0 else { throw Failure.mask }
        return mask
    }

    private static func nextHop(_ field: UnsafeRawBufferPointer) throws -> String {
        guard field.count >= 2 else { throw Failure.gateway }
        if field[1] == AF_INET { return IPv4Address(rawValue: try ipv4(field)).description }
        guard field[1] == AF_LINK, let start = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data),
              start >= 8, field.count >= start else { throw Failure.gateway }
        let index = field.loadUnaligned(fromByteOffset: 2, as: UInt16.self)
        let nameSize = Int(field[5]), addressSize = Int(field[6])
        guard field[7] == 0, index > 0, start + nameSize + addressSize <= field.count else { throw Failure.gateway }
        if addressSize == 0 && nameSize == 0 { return "link#\(index)" }
        guard addressSize == 6, nameSize == 0 else { throw Failure.gateway }
        let separator: String
        switch Int32(field[4]) {
        case IFT_ETHER: separator = ":"
        case IFT_BRIDGE: separator = "."
        default: throw Failure.gateway
        }
        return field[start..<(start + addressSize)].map { String($0, radix: 16) }.joined(separator: separator)
    }

    // Render the established ExternalRouteTable alphabet in numeric-table order.
    // Never truncate flags or silently accept unknown bits, even when a failed
    // sample would be cheaper. These known bits have no letter in netstat.
    private static let unprinted = RTF_LOCAL | RTF_DELCLONE | RTF_NOIFREF | RTF_PINNED | RTF_CONDEMNED | RTF_DEAD
    private static let symbols: [(Int32, Character)] = [
        (RTF_UP,"U"), (RTF_GATEWAY,"G"), (RTF_HOST,"H"), (RTF_REJECT,"R"),
        (RTF_DYNAMIC,"D"), (RTF_MODIFIED,"M"), (RTF_MULTICAST,"m"), (RTF_DONE,"d"),
        (RTF_CLONING,"C"), (RTF_XRESOLVE,"X"), (RTF_LLINFO,"L"), (RTF_STATIC,"S"),
        (RTF_PROTO1,"1"), (RTF_PROTO2,"2"), (RTF_WASCLONED,"W"), (RTF_PRCLONING,"c"),
        (RTF_PROTO3,"3"), (RTF_BLACKHOLE,"B"), (RTF_BROADCAST,"b"), (RTF_IFSCOPE,"I"),
        (RTF_IFREF,"i"), (RTF_PROXY,"Y"), (RTF_ROUTER,"r"), (RTF_GLOBAL,"g")
    ]
    private static func displayFlags(_ flags: Int32) throws -> String {
        var remaining = flags & ~unprinted
        var text = ""
        for (bit, symbol) in symbols where remaining & bit != 0 {
            text.append(symbol)
            remaining &= ~bit
        }
        guard remaining == 0, (1...10).contains(text.utf8.count) else { throw Failure.flags }
        return text
    }
}
#endif
