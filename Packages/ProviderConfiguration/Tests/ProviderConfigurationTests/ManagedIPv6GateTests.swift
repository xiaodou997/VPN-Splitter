// SPDX-License-Identifier: MIT
import Foundation
import XCTest
import PolicyCore
@testable import ProviderConfiguration

final class ManagedIPv6GateTests: XCTestCase {
    private let me = [0xFD] + [UInt8](repeating: 0, count: 14) + [2], site = [0x20, 1, 0x0D, 0xB8] + [UInt8](repeating: 0, count: 11) + [9]
    private let closed = ManagedIPv6Gate([])

    private func packet(_ kind: UInt8, _ content: [UInt8], from: [UInt8]? = nil, to: [UInt8]? = nil) -> Data {
        Data([0x60, 0, 0, 0, UInt8(content.count >> 8), UInt8(content.count & 255), kind, 64] + (from ?? me) + (to ?? site) + content)
    }
    private func segment(flags: UInt8, number: UInt32 = 100, acknowledged: UInt32 = 0, options: Int = 0, data: Int = 0) -> [UInt8] {
        func bytes(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
        return [0xC0, 1, 1, 0xBB] + bytes(number) + bytes(acknowledged) + [UInt8((5 + options) << 4), flags, 0xFF, 0xFF, 0, 0, 0, 0] +
            [UInt8](repeating: 1, count: options * 4 + data)
    }
    /// The answer's content, after checking everything the system checks before it believes one.
    private func answer(_ packet: Data, _ kind: UInt8, line: UInt = #line) throws -> [UInt8] {
        let bytes = [UInt8](try XCTUnwrap(closed.refusal(packet), line: line))
        guard bytes.count >= 48 else { XCTFail("no answer", line: line); return [UInt8](repeating: 0, count: 60) }
        XCTAssertEqual(bytes[0], 0x60, line: line); XCTAssertEqual(bytes[6], kind, line: line)
        XCTAssertEqual(Int(bytes[4]) << 8 | Int(bytes[5]), bytes.count - 40, line: line)
        XCTAssertEqual(Array(bytes[8..<24]), Array(packet[24..<40]), line: line); XCTAssertEqual(Array(bytes[24..<40]), Array(packet[8..<24]), line: line)
        let covered = Array(bytes[8..<40]) + [0, 0, bytes[4], bytes[5], 0, 0, 0, kind] + bytes[40...] + (bytes.count % 2 == 0 ? [] : [0])
        var sum = stride(from: 0, to: covered.count, by: 2).reduce(0) { $0 + Int(covered[$1]) << 8 + Int(covered[$1 + 1]) }
        while sum > 0xFFFF { sum = sum & 0xFFFF + sum >> 16 }
        XCTAssertEqual(sum, 0xFFFF, "checksum", line: line)
        return Array(bytes[40...])
    }

    func testAConnectionIsRefusedLikeByAHostWithoutTheService() throws {
        // A first packet with options: the answer confirms the number after it.
        XCTAssertEqual(try answer(packet(6, segment(flags: 2, options: 5)), 6).prefix(16).map(Int.init), [1, 0xBB, 0xC0, 1, 0, 0, 0, 0, 0, 0, 0, 101, 0x50, 20, 0, 0])
        XCTAssertEqual(try answer(packet(6, segment(flags: 2, number: .max)), 6)[8..<12].map(Int.init), [0, 0, 0, 0])
        // One that was open before the routes changed ends with the number it expects.
        XCTAssertEqual(try answer(packet(6, segment(flags: 24, acknowledged: 0x01020304, data: 7)), 6).prefix(14).map(Int.init), [1, 0xBB, 0xC0, 1, 1, 2, 3, 4, 0, 0, 0, 0, 0x50, 4])
        XCTAssertEqual(try answer(packet(6, segment(flags: 1, data: 3)), 6)[8..<12].map(Int.init), [0, 0, 0, 104])
    }
    func testDatagramsAndPingsGetTheirReason() throws {
        let small = packet(17, [1, 2, 0, 53, 0, 9, 0, 0, 5]), large = packet(17, [UInt8](repeating: 7, count: 1_400))
        var content = try answer(small, 58)
        XCTAssertEqual(content.prefix(2), [1, 4]); XCTAssertEqual(Data(content[8...]), small)
        content = try answer(large, 58)
        XCTAssertEqual(content.count, 1_240); XCTAssertEqual(Data(content[8...]), large.prefix(1_232)) // The answer fits every link.
        XCTAssertEqual(try answer(packet(58, [128, 0, 0, 0, 0, 1, 0, 1]), 58).prefix(2), [1, 0])
    }
    func testWhatDeservesNoAnswerGetsNone() throws {
        let multicast = [0xFF, 2] + [UInt8](repeating: 0, count: 13) + [1], linkLocal = [0xFE, 0x80] + [UInt8](repeating: 0, count: 13) + [1]
        let nobody = [UInt8](repeating: 0, count: 16)
        for silent in [packet(6, segment(flags: 4)), packet(6, segment(flags: 20)), packet(6, [1, 2, 3]), packet(6, Array(segment(flags: 2, options: 5).prefix(24))),
                       packet(58, [1, 0, 0, 0, 0, 0, 0, 0]), packet(58, []), packet(44, [17, 0, 0, 1, 0, 0, 0, 1]), packet(17, [1], to: multicast),
                       packet(17, [1], to: linkLocal), packet(17, [1], to: nobody), packet(17, [1], from: nobody)] {
            XCTAssertEqual(closed.refusal(silent), Data())
        }
        let whole = packet(17, [1, 2, 3])
        for broken in [Data(), whole.prefix(39), whole.dropLast(), whole + [0], Data([0x45] + whole.dropFirst())] { XCTAssertEqual(closed.refusal(Data(broken)), Data()) }
    }
    func testTheVPNGetsWhatItCarries() throws {
        let gate = ManagedIPv6Gate([try IPv6CIDR("fd00::/8"), try IPv6CIDR("2001:db8::/32")]), open = ManagedIPv6Gate([try IPv6CIDR("::/0")])
        XCTAssertNil(gate.refusal(packet(17, [1])))
        XCTAssertNotNil(gate.refusal(packet(17, [1], to: [0x20, 2] + site.dropFirst(2))))
        XCTAssertNil(open.refusal(packet(17, [1])))
        XCTAssertEqual(open.refusal(packet(58, [135, 0], to: [0xFF, 2] + site.dropFirst(2))), Data()) // Talk of the link itself stays here.
        // A slice keeps its own indices.
        XCTAssertNil(gate.refusal((Data([9, 9]) + packet(17, [1])).dropFirst(2)))
    }
    func testDamagedPacketsAreHandled() {
        let whole = [UInt8](packet(6, segment(flags: 2, options: 5, data: 40)))
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            var bytes = whole
            for _ in 0..<4 { bytes[.random(in: 0..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator) }
            _ = closed.refusal(Data(bytes.prefix(.random(in: 0...bytes.count, using: &generator))))
        }
    }
}
