// SPDX-License-Identifier: MIT
import Foundation

/// Which country or region an address belongs to (ADR-RULE-GEO-01). The table comes with the app,
/// inside its extension, and both read the same file. `tools/external/regions.py` writes it and
/// describes the layout. Nothing is asked over the network.
public struct RegionTable: Sendable {
    public static let file = "regions.bin"
    /// The year and month of the data, such as 2026-12.
    public let month: String
    public let codes: [String]
    private let data: Data
    private let rows4: Int, rows6: Int
    /// Where each part begins.
    private let starts6: Int, starts4: Int, places6: Int, places4: Int
    private static let magic = Array("VSREGN01".utf8), header = 24
    /// Addresses that belong to nobody.
    public static let unknown = "ZZ"

    public init(_ data: Data) throws {
        // Offsets count from the beginning of the file.
        let data = data.startIndex == 0 ? data : Data(data)
        func number(_ place: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: place, as: UInt32.self))) } }
        guard data.count > Self.header, data.prefix(8).elementsEqual(Self.magic) else { throw ApplicationFlowError.invalid }
        let month = number(8), count = number(12)
        rows4 = number(16); rows6 = number(20)
        guard (1...12).contains(month % 100), (2000...9999).contains(month / 100), (1...256).contains(count), rows4 > 0, rows6 > 0,
              rows4 < 1 << 24, rows6 < 1 << 24 else { throw ApplicationFlowError.invalid }
        starts6 = Self.header + 2 * count; starts4 = starts6 + 8 * rows6
        places6 = starts4 + 4 * rows4; places4 = places6 + rows6
        guard data.count == places4 + rows4 else { throw ApplicationFlowError.invalid }
        self.month = String(format: "%04d-%02d", month / 100, month % 100)
        codes = (0..<count).map { String(decoding: data[(Self.header + 2 * $0)..<(Self.header + 2 * $0 + 2)], as: UTF8.self) }
        self.data = data
        guard Set(codes).count == count, codes.allSatisfy(Self.isCode), start4(0) == 0, start6(0) == 0 else { throw ApplicationFlowError.invalid }
    }
    public init(contentsOf file: URL) throws { try self.init(Data(contentsOf: file, options: .mappedIfSafe)) }

    public static func isCode(_ text: String) -> Bool { text.utf8.count == 2 && text.utf8.allSatisfy { (65...90).contains($0) } }

    /// The position in `codes`.
    public func place(ipv4: UInt32) -> Int { place(rows4, places4) { start4($0) <= ipv4 } }
    /// Only the first 64 bits count: they are one network.
    public func place(ipv6: UInt64) -> Int { place(rows6, places6) { start6($0) <= ipv6 } }
    public func code(ipv4: UInt32) -> String? { known(place(ipv4: ipv4)) }
    public func code(ipv6: UInt64) -> String? { known(place(ipv6: ipv6)) }

    private func known(_ place: Int) -> String? {
        guard codes.indices.contains(place), codes[place] != Self.unknown else { return nil }
        return codes[place]
    }
    /// The last row that begins at or before the address. The first one begins at 0.
    private func place(_ rows: Int, _ places: Int, _ begins: (Int) -> Bool) -> Int {
        var low = 0, high = rows
        while high - low > 1 {
            let middle = (low + high) / 2
            if begins(middle) { low = middle } else { high = middle }
        }
        return data.withUnsafeBytes { Int($0.load(fromByteOffset: places + low, as: UInt8.self)) }
    }
    private func start4(_ row: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: starts4 + 4 * row, as: UInt32.self)) }
    }
    private func start6(_ row: Int) -> UInt64 {
        data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: starts6 + 8 * row, as: UInt64.self)) }
    }
}

/// The selected ones of a plan, ready to be asked for every new connection.
public struct RegionChoice: Sendable {
    private let table: RegionTable
    /// By position in the table: where in the plan it is selected.
    private let slots: [Int?]

    /// A code that the table does not know is an error and not a region without addresses.
    public init(_ codes: [String], in table: RegionTable) throws {
        var slots = [Int?](repeating: nil, count: table.codes.count)
        for (slot, code) in codes.enumerated() {
            guard code != RegionTable.unknown, let place = table.codes.firstIndex(of: code) else { throw ApplicationFlowError.invalid }
            slots[place] = slot
        }
        self.table = table; self.slots = slots
    }
    public func slot(ipv4: UInt32) -> Int? { slot(table.place(ipv4: ipv4)) }
    public func slot(ipv6: UInt64) -> Int? { slot(table.place(ipv6: ipv6)) }
    private func slot(_ place: Int) -> Int? { slots.indices.contains(place) ? slots[place] : nil }
}
