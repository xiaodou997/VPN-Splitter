// SPDX-License-Identifier: MIT
@testable import ExternalFlowWire
import Foundation
import XCTest

/// ADR-RULE-GEO-01.
final class RegionTableTests: XCTestCase {
    /// The layout of `tools/external/regions.py`.
    private func bytes(_ codes: [String], _ ipv4: [(UInt32, UInt8)], _ ipv6: [(UInt64, UInt8)], month: UInt32 = 202_612) -> Data {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data("VSREGN01".utf8)
        for number in [month, UInt32(codes.count), UInt32(ipv4.count), UInt32(ipv6.count)] { data += le(number) }
        data += Data(codes.joined().utf8)
        for row in ipv6 { data += le(row.0) }
        for row in ipv4 { data += le(row.0) }
        return data + Data(ipv6.map(\.1)) + Data(ipv4.map(\.1))
    }
    private let small: ([String], [(UInt32, UInt8)], [(UInt64, UInt8)]) =
        (["CN", "JP", "ZZ"], [(0, 2), (0x0100_0000, 0), (0x0200_0000, 1), (0xE000_0000, 2)], [(0, 2), (0x2001_0200_0000_0000, 1), (0x2400_0000_0000_0000, 0)])

    func testEveryAddressBelongsToTheLastRowThatBeganBeforeIt() throws {
        let table = try RegionTable(bytes(small.0, small.1, small.2))
        XCTAssertEqual(table.month, "2026-12"); XCTAssertEqual(table.codes, ["CN", "JP", "ZZ"])
        for (address, code) in [(UInt32(0), nil), (0x00FF_FFFF, nil), (0x0100_0000, "CN"), (0x01FF_FFFF, "CN"), (0x0200_0000, "JP"),
                                (0xDFFF_FFFF, "JP"), (0xE000_0000, nil), (.max, nil)] as [(UInt32, String?)] {
            XCTAssertEqual(table.code(ipv4: address), code, String(address, radix: 16))
        }
        for (address, code) in [(UInt64(0), nil), (0x2001_01FF_FFFF_FFFF, nil), (0x2001_0200_0000_0000, "JP"), (0x23FF_FFFF_FFFF_FFFF, "JP"),
                                (0x2400_0000_0000_0000, "CN"), (.max, "CN")] as [(UInt64, String?)] {
            XCTAssertEqual(table.code(ipv6: address), code, String(address, radix: 16))
        }
        // Also when the bytes are a part of something longer.
        let part = (Data([1, 2, 3]) + bytes(small.0, small.1, small.2)).dropFirst(3)
        XCTAssertEqual(try RegionTable(part).code(ipv4: 0x0100_0001), "CN")
    }

    func testAFileThatIsNotATableIsRefused() throws {
        let good = bytes(small.0, small.1, small.2)
        XCTAssertNoThrow(try RegionTable(good))
        for bad in [Data(), Data("VSREGN01".utf8), good.dropLast(), good + Data([0]), Data("VSREGN02".utf8) + good.dropFirst(8),
                    bytes(small.0, small.1, small.2, month: 202_613), bytes(["CN", "CN", "ZZ"], small.1, small.2), bytes(["cn", "JP", "ZZ"], small.1, small.2),
                    bytes(small.0, Array(small.1.dropFirst()), small.2), bytes(small.0, small.1, Array(small.2.dropFirst())), bytes(small.0, [], small.2)] {
            XCTAssertThrowsError(try RegionTable(Data(bad)))
        }
        // A position outside the codes is nobody's, not a crash.
        XCTAssertNil(try RegionTable(bytes(small.0, [(0, 9)], small.2)).code(ipv4: 5))
    }

    func testAChoiceKnowsWhereThePlanSelectsARegion() throws {
        let table = try RegionTable(bytes(small.0, small.1, small.2))
        let choice = try RegionChoice(["JP", "CN"], in: table)
        XCTAssertEqual(choice.slot(ipv4: 0x0200_0001), 0); XCTAssertEqual(choice.slot(ipv4: 0x0100_0001), 1); XCTAssertNil(choice.slot(ipv4: 1))
        XCTAssertEqual(choice.slot(ipv6: 0x2400_0000_0000_0001), 1)
        XCTAssertNil(try RegionChoice(["JP"], in: table).slot(ipv4: 0x0100_0001))
        // Neither an unknown code nor the addresses of nobody can be selected.
        for codes in [["XX"], ["ZZ"], ["JP", "QQ"]] { XCTAssertThrowsError(try RegionChoice(codes, in: table)) }
    }

    /// The table that the app carries, with a few addresses that everybody knows.
    func testTheTableOfTheAppAnswersQuickly() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let table = try RegionTable(contentsOf: root.appendingPathComponent("third-party/dbip/" + RegionTable.file))
        func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }
        XCTAssertEqual(table.code(ipv4: ip(223, 5, 5, 5)), "CN"); XCTAssertEqual(table.code(ipv4: ip(114, 114, 114, 114)), "CN")
        XCTAssertEqual(table.code(ipv4: ip(8, 8, 8, 8)), "US"); XCTAssertEqual(table.code(ipv4: ip(202, 12, 27, 33)), "JP")
        XCTAssertEqual(table.code(ipv6: 0x2400_3200_0000_0000), "CN"); XCTAssertEqual(table.code(ipv6: 0x2001_0200_0000_0000), "JP")
        for local in [ip(10, 0, 0, 1), ip(192, 168, 1, 1), ip(127, 0, 0, 1), ip(169, 254, 1, 1), ip(100, 64, 0, 1), ip(224, 0, 0, 1)] { XCTAssertNil(table.code(ipv4: local)) }
        XCTAssertTrue(Set(["CN", "HK", "MO", "TW", "JP", "KR", "SG", "US", "GB", "DE"]).isSubset(of: table.codes))
        let choice = try RegionChoice(["CN"], in: table), rounds: UInt32 = 200_000
        var hits = 0
        let time = ContinuousClock().measure { for i in 0..<rounds where choice.slot(ipv4: i &* 21_473) != nil { hits += 1 } }
        print("region lookup: \(time / Int(rounds)) each")
        XCTAssertGreaterThan(hits, 0); XCTAssertLessThan(time, .seconds(20))
    }
}
