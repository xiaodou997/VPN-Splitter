// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// One question for the IPv4 addresses of a website, and the reply to it (RFC 1035). The
/// extension asks the VPN's resolver itself, because its own system lookups are not certain
/// to use the tunnel. Nothing else of the protocol is needed.
public enum ManagedDNSMessage {
    public enum Reply: Equatable, Sendable {
        /// Not a reply to this question. The real one may still arrive.
        case unrelated
        /// The resolver has no opinion; another one may.
        case refused
        /// Empty when the name has no IPv4 address.
        case addresses(Set<IPv4Address>)
    }

    public static func question(_ name: String, id: UInt16) -> Data {
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0] // Recursion desired, one question.
        for label in name.split(separator: ".") { bytes.append(UInt8(label.utf8.count)); bytes += label.utf8 }
        return Data(bytes + [0, 0, 1, 0, 1]) // Type A, class IN.
    }

    public static func reply(_ data: Data, to name: String, id: UInt16) -> Reply {
        var reader = Reader(bytes: [UInt8](data.prefix(4096)))
        guard reader.word() == id, let flags = reader.word(), flags & 0xF800 == 0x8000, reader.word() == 1,
              let answers = reader.word(), reader.word() != nil, reader.word() != nil,
              reader.name() == name, reader.word() == 1, reader.word() == 1 else { return .unrelated }
        switch flags & 15 {
        case 0: break
        case 3: return .addresses([])
        default: return .refused
        }
        // The name may stand for another one, and only the addresses at the end of that chain are its own.
        var aliases: [String: String] = [:], hosts: [String: Set<IPv4Address>] = [:]
        for _ in 0..<answers {
            // A reply that was cut short keeps what arrived whole.
            guard let owner = reader.name(), let type = reader.word(), let family = reader.word(), reader.word() != nil, reader.word() != nil,
                  let length = reader.word(), let content = reader.part(Int(length)) else { break }
            guard family == 1 else { continue }
            if type == 1, content.count == 4 {
                hosts[owner, default: []].insert(IPv4Address(rawValue: reader.bytes[content].reduce(0) { $0 << 8 | UInt32($1) }))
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
        return .addresses([])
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
