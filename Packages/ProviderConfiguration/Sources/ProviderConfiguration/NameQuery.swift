// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// One DNS question that a program of this Mac asked, and the replies to it (RFC 1035). Only
/// what is needed to answer for the names of a list (ADR-RULE-WILD-01).
public struct NameQuery: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case ipv4, ipv6
        /// SVCB and HTTPS. They can name addresses that nobody arranged.
        case service
        case other
    }
    /// Lower case, without the final dot.
    public let name: String
    public let kind: Kind
    public let id: UInt16
    /// The whole message, for a server that answers it instead.
    public let message: Data
    private let end: Int

    /// Nil when it is not one ordinary question.
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard (17...1_232).contains(bytes.count), bytes[2] & 0xF8 == 0, bytes[4] == 0, bytes[5] == 1, bytes[6...9].allSatisfy({ $0 == 0 }) else { return nil }
        var labels: [String] = [], at = 12
        while at < bytes.count, bytes[at] != 0 {
            let length = Int(bytes[at])
            guard length < 64, at + 1 + length < bytes.count, at - 12 + length < 254 else { return nil }
            let label = bytes[at + 1..<at + 1 + length]
            // The name is compared with the list, so one that cannot be in it is not taken apart either.
            guard label.allSatisfy({ (33...126).contains($0) && $0 != 46 }) else { return nil }
            labels.append(String(decoding: label, as: UTF8.self).lowercased())
            at += length + 1
        }
        guard !labels.isEmpty, at + 5 <= bytes.count, bytes[at + 3] == 0, bytes[at + 4] == 1 else { return nil } // Class IN.
        name = labels.joined(separator: ".")
        kind = switch Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) {
        case 1: .ipv4
        case 28: .ipv6
        case 64, 65: .service
        default: .other
        }
        id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        message = data; end = at + 5
    }

    /// How long a program may keep an address before it asks again.
    static let lifetime: UInt8 = 60

    /// Only the addresses of the family in question. None: the name exists, but has none.
    public func answer(_ addresses: ManagedSiteAddresses) -> Data {
        let contents: [[UInt8]] = switch kind {
        case .ipv4: addresses.ipv4.sorted().map { address in withUnsafeBytes(of: address.rawValue.bigEndian, Array.init) }
        case .ipv6: addresses.ipv6.sorted().map { address in withUnsafeBytes(of: address.rawValue.bigEndian, Array.init) }
        case .service, .other: []
        }
        let kind: UInt8 = kind == .ipv6 ? 28 : 1
        return reply(0, count: contents.count) + Data(contents.flatMap { // The name is the one at the start of the question.
            [0xC0, 12, 0, kind, 0, 1, 0, 0, 0, Self.lifetime, 0, UInt8($0.count)] + $0
        })
    }
    /// Nobody could be asked. The program may try again.
    public var failure: Data { reply(2, count: 0) }
    /// Not a name that is answered here.
    public var refusal: Data { reply(5, count: 0) }
    /// Too long for one packet.
    public var truncated: Data { reply(0, count: 0, cut: true) }

    /// The question comes back as it was asked, with its capital letters.
    private func reply(_ code: UInt8, count: Int, cut: Bool = false) -> Data {
        let bytes = [UInt8](message)
        return Data([bytes[0], bytes[1], 0x80 | bytes[2] & 1 | (cut ? 2 : 0), 0x80 | code, 0, 1, 0, UInt8(count), 0, 0, 0, 0] + bytes[12..<end])
    }
    /// Whether another server's message belongs to this question.
    public func matches(_ reply: Data) -> Bool {
        let bytes = [UInt8](reply), own = [UInt8](message)
        return bytes.count >= end && bytes[0...1] == own[0...1] && bytes[2] & 0x80 != 0 && bytes[4...5] == own[4...5] &&
            String(decoding: bytes[12..<end], as: UTF8.self).lowercased() == String(decoding: own[12..<end], as: UTF8.self).lowercased()
    }
}

/// A question on its way into the tunnel, in the one packet that carries it.
public struct TunnelNameQuery: Equatable, Sendable {
    public let query: NameQuery
    private let source: IPv4Address, server: IPv4Address
    private let port: UInt16

    /// Nil for everything that is not a whole question to one of these servers.
    public init?(_ packet: Data, servers: [IPv4Address]) {
        let found = packet.withUnsafeBytes { bytes -> (IPv4Address, IPv4Address, UInt16, Range<Int>)? in
            guard bytes.count >= 28, bytes[0] >> 4 == 4, bytes[9] == 17 else { return nil }
            let head = Int(bytes[0] & 15) * 4
            func word(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
            func address(_ at: Int) -> IPv4Address { .init(rawValue: UInt32(word(at)) << 16 | UInt32(word(at + 2))) }
            guard head >= 20, bytes.count >= head + 8, word(2) == bytes.count, word(6) & 0x3FFF == 0, word(head + 2) == 53,
                  word(head + 4) == bytes.count - head, servers.contains(address(16)) else { return nil }
            return (address(12), address(16), UInt16(word(head)), head + 8..<bytes.count)
        }
        guard let (source, server, port, content) = found,
              let query = NameQuery(Data(packet.dropFirst(content.lowerBound))) else { return nil }
        self.query = query; self.source = source; self.server = server; self.port = port
    }

    /// The reply as it would arrive from that server.
    public func packet(_ reply: Data, mtu: Int) -> Data {
        let content = [UInt8](reply.count + 28 <= mtu ? reply : query.truncated)
        func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 255), UInt8(value & 255)] }
        func bytes(_ address: IPv4Address) -> [UInt8] { withUnsafeBytes(of: address.rawValue.bigEndian, Array.init) }
        func sum(_ bytes: [UInt8]) -> [UInt8] {
            var sum = stride(from: 0, to: bytes.count, by: 2).reduce(UInt32(0)) {
                $0 + UInt32(bytes[$1]) << 8 + ($1 + 1 < bytes.count ? UInt32(bytes[$1 + 1]) : 0)
            }
            while sum > 0xffff { sum = sum & 0xffff + sum >> 16 }
            return word(Int(~sum & 0xffff))
        }
        let ends = bytes(server) + bytes(source), length = word(content.count + 8)
        var head = [0x45, 0] + word(content.count + 28) + [0, 0, 0x40, 0, 64, 17, 0, 0] + ends
        head.replaceSubrange(10...11, with: sum(head))
        var datagram = word(53) + word(Int(port)) + length + [0, 0] + content
        let check = sum(ends + [0, 17] + length + datagram)
        datagram.replaceSubrange(6...7, with: check == [0, 0] ? [255, 255] : check)
        return Data(head + datagram)
    }
}
