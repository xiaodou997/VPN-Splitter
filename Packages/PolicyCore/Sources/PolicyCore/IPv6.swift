// SPDX-License-Identifier: MIT

public enum IPv6ParseError: Error, Equatable, Sendable { case invalidAddress, invalidCIDR }

/// RFC 8200. A smaller link has no IPv6 at all.
public let minimumIPv6MTU = 1_280

/// Any spelling of RFC 4291 is read and one is written (RFC 5952). No zone names.
public struct IPv6Address: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: UInt128

    public init(rawValue: UInt128) { self.rawValue = rawValue }

    public init(_ text: String) throws {
        func groups(_ part: Substring, last: Bool) throws -> [UInt16] {
            guard !part.isEmpty else { return [] }
            var fields = part.split(separator: ":", omittingEmptySubsequences: false), tail: [UInt16] = []
            if last, let field = fields.last, field.contains(".") {
                guard let address = try? IPv4Address(String(field)) else { throw IPv6ParseError.invalidAddress }
                tail = [UInt16(address.rawValue >> 16), UInt16(truncatingIfNeeded: address.rawValue)]
                fields.removeLast()
            }
            return try fields.map { field in
                guard (1...4).contains(field.utf8.count), field.first != "+", field.first != "-",
                      let value = UInt16(field, radix: 16) else { throw IPv6ParseError.invalidAddress }
                return value
            } + tail
        }
        let halves = text.split(separator: "::", omittingEmptySubsequences: false)
        let first = try groups(halves[0], last: halves.count == 1)
        let second = try halves.count == 2 ? groups(halves[1], last: true) : []
        let known = first.count + second.count
        guard halves.count == 2 ? known < 8 : halves.count == 1 && known == 8 else { throw IPv6ParseError.invalidAddress }
        rawValue = (first + Array(repeating: 0, count: 8 - known) + second).reduce(0) { $0 << 16 | UInt128($1) }
    }

    public var description: String {
        let groups = (0..<8).map { UInt16(truncatingIfNeeded: rawValue >> (112 - 16 * $0)) }
        // The first of the longest runs of zeros, if it is longer than one group.
        var best = 0..<0, start = 0
        for index in 0...8 where index == 8 || groups[index] != 0 {
            if index - start > max(best.count, 1) { best = start..<index }
            start = index + 1
        }
        func text(_ part: ArraySlice<UInt16>) -> String { part.map { String($0, radix: 16) }.joined(separator: ":") }
        return best.isEmpty ? text(groups[...]) : text(groups[..<best.lowerBound]) + "::" + text(groups[best.upperBound...])
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Host bits are normalized, as in `IPv4CIDR`.
public struct IPv6CIDR: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let networkAddress: IPv6Address
    public let prefixLength: Int
    /// Every address.
    public static let all = IPv6CIDR()

    private init() { networkAddress = IPv6Address(rawValue: 0); prefixLength = 0 }
    public init(address: IPv6Address, prefixLength: Int) throws {
        guard (0...128).contains(prefixLength) else { throw IPv6ParseError.invalidCIDR }
        networkAddress = IPv6Address(rawValue: address.rawValue & Self.mask(prefixLength))
        self.prefixLength = prefixLength
    }
    /// An address without a length is that single address.
    public init(_ text: String) throws {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2, let length = parts.count == 1 ? 128 : Int(parts[1]), parts.count == 1 || String(length) == parts[1] else {
            throw IPv6ParseError.invalidCIDR
        }
        try self.init(address: IPv6Address(String(parts[0])), prefixLength: length)
    }

    public var description: String { "\(networkAddress)/\(prefixLength)" }
    public func contains(_ address: IPv6Address) -> Bool { address.rawValue & Self.mask(prefixLength) == networkAddress.rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.networkAddress, lhs.prefixLength) < (rhs.networkAddress, rhs.prefixLength)
    }
    private static func mask(_ length: Int) -> UInt128 { length == 0 ? 0 : UInt128.max << (128 - length) }
}
