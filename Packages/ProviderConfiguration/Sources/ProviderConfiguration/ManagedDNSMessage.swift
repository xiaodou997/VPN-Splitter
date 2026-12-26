// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// One question for the addresses of a website, and the reply to it (RFC 1035, RFC 3596). The
/// extension asks the VPN's resolver itself, because its own system lookups are not certain
/// to use the tunnel. Nothing else of the protocol is needed.
public enum ManagedDNSMessage {
    /// One question asks for one of them.
    public enum Family: UInt16, Sendable { case ipv4 = 1, ipv6 = 28 }
    public enum Reply: Equatable, Sendable {
        /// Not a reply to this question. The real one may still arrive.
        case unrelated
        /// The resolver has no opinion; another one may.
        case refused
        /// Of the family in question. Empty when the name has none.
        case addresses(ManagedSiteAddresses)
    }

    public static func question(_ name: String, _ family: Family, id: UInt16) -> Data {
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0] // Recursion desired, one question.
        for label in name.split(separator: ".") { bytes.append(UInt8(label.utf8.count)); bytes += label.utf8 }
        return Data(bytes + [0, 0, UInt8(family.rawValue), 0, 1]) // Class IN.
    }

    public static func reply(_ data: Data, to name: String, _ family: Family, id: UInt16) -> Reply {
        var reader = Reader(bytes: [UInt8](data.prefix(4096)))
        guard reader.word() == id, let flags = reader.word(), flags & 0xF800 == 0x8000, reader.word() == 1,
              let answers = reader.word(), reader.word() != nil, reader.word() != nil,
              reader.name() == name, reader.word() == family.rawValue, reader.word() == 1 else { return .unrelated }
        switch flags & 15 {
        case 0: break
        case 3: return .addresses(.init())
        default: return .refused
        }
        // The name may stand for another one, and only the addresses at the end of that chain are its own.
        var aliases: [String: String] = [:], hosts: [String: ManagedSiteAddresses] = [:]
        for _ in 0..<answers {
            // A reply that was cut short keeps what arrived whole.
            guard let owner = reader.name(), let type = reader.word(), let kind = reader.word(), reader.word() != nil, reader.word() != nil,
                  let length = reader.word(), let content = reader.part(Int(length)) else { break }
            guard kind == 1 else { continue }
            if type == family.rawValue, family == .ipv4, content.count == 4 {
                hosts[owner, default: .init()].ipv4.insert(IPv4Address(rawValue: reader.bytes[content].reduce(0) { $0 << 8 | UInt32($1) }))
            } else if type == family.rawValue, family == .ipv6, content.count == 16 {
                hosts[owner, default: .init()].ipv6.insert(IPv6Address(rawValue: reader.bytes[content].reduce(0) { $0 << 8 | UInt128($1) }))
            } else if type == 5 {
                var target = reader
                target.at = content.lowerBound
                if let alias = target.name(), target.at == content.upperBound { aliases[owner] = alias }
            }
        }
        var owner = name
        for _ in 0..<16 {
            if let found = hosts[owner] { return .addresses(found) }
            guard let next = aliases[owner] else { break }
            owner = next
        }
        return .addresses(.init())
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        mutating func part(_ length: Int) -> Range<Int>? {
            guard bytes.count - at >= length else { return nil }
            defer { at += length }
            return at..<at + length
        }
        mutating func word() -> UInt16? {
            part(2).map { UInt16(bytes[$0.lowerBound]) << 8 | UInt16(bytes[$0.lowerBound + 1]) }
        }
        /// Pointers only lead backwards and the length is limited, so this always ends.
        mutating func name() -> String? {
            var labels: [String] = [], total = 0, position = at, jumped = false
            while position < bytes.count {
                let length = Int(bytes[position])
                switch length >> 6 {
                case 0:
                    position += 1
                    if length == 0 {
                        if !jumped { at = position }
                        return labels.joined(separator: ".")
                    }
                    total += length + 1
                    guard total <= 255, position + length <= bytes.count else { return nil }
                    labels.append(String(decoding: bytes[position..<position + length], as: UTF8.self).lowercased())
                    position += length
                case 3:
                    guard position + 1 < bytes.count else { return nil }
                    let target = (length & 63) << 8 | Int(bytes[position + 1])
                    if !jumped { at = position + 2; jumped = true }
                    guard target < position else { return nil }
                    position = target
                default: return nil
                }
            }
            return nil
        }
    }
}
