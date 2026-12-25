// SPDX-License-Identifier: MIT

/// What the names of a list currently stand for. Answers of large sites rotate, and a
/// browser may have asked a moment before or after this app did, so an address that has
/// left the answer stays for a while. Dropping it at once would break open connections.
/// Times are seconds of any clock that never goes back.
public struct NameAnswers: Equatable, Sendable {
    public static let interval = 60.0
    public static let retention = 600.0
    public static let perName = 8
    private var seen: [String: [IPv4Address: Double]] = [:]

    public init() {}

    /// An answer without an address carries no new information and changes nothing.
    public mutating func record(_ name: String, _ answer: Set<IPv4Address>, at now: Double) {
        guard !answer.isEmpty else {
            if seen[name] == nil { seen[name] = [:] }
            return
        }
        var known = seen[name, default: [:]].filter { now - $0.value < Self.retention }
        for address in answer { known[address] = now }
        seen[name] = Dictionary(uniqueKeysWithValues: Self.ranked(known).prefix(Self.perName).map { ($0, known[$0]!) })
    }

    /// Newest first; the order inside one answer does not matter, only that it is stable.
    /// Nil until the name was asked for the first time, empty as long as nobody knows it.
    public func addresses(_ name: String) -> [IPv4Address]? { seen[name].map(Self.ranked) }

    private static func ranked(_ known: [IPv4Address: Double]) -> [IPv4Address] {
        known.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }
}
