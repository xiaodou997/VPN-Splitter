// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import PolicyCore

final class IPv6Tests: XCTestCase {
    /// The system's reading and writing of the same text.
    private func system(_ text: String) -> (value: UInt128, text: String)? {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard text.withCString({ inet_pton(AF_INET6, $0, &bytes) }) == 1 else { return nil }
        var written = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, bytes, &written, socklen_t(written.count)) != nil else { return nil }
        return (bytes.reduce(0) { $0 << 8 | UInt128($1) }, String(decoding: written.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    func testReadsAndWritesLikeTheSystem() throws {
        for text in ["::", "::1", "1::", "2001:db8::1", "2001:DB8:0:0:1:0:0:1", "2001:db8:0:1:1:1:1:1", "1:2:3:4:5:6:7:8", "fe80::", "0:0:1::",
                     "1::8", "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8", "64:ff9b::198.51.100.7", "1:2:3:4:5:6:198.51.100.7", "0001:002::"] {
            let expected = try XCTUnwrap(system(text), text), address = try IPv6Address(text)
            XCTAssertEqual(address.rawValue, expected.value, text)
            if !text.contains(".") { XCTAssertEqual(address.description, expected.text) }
            XCTAssertEqual(try IPv6Address(address.description), address)
        }
        for text in ["", ":", ":::", "1", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9", "1::2::3", "1:2:3:4:5:6:7::8", "12345::", "g::", "+1::", "-1::",
                     " ::1", "1.2.3.4", "1.2.3.4::", "::1.2.3", "::1.2.3.4:5", "1:", ":1", "::1/64"] {
            XCTAssertNil(system(text), text)
            XCTAssertThrowsError(try IPv6Address(text), text)
        }
        XCTAssertThrowsError(try IPv6Address("fe80::1%en0")) // The system takes this one; a list or a file has no interfaces.
    }
    func testRandomAddressesKeepTheirValue() throws {
        var seed: UInt64 = 7
        func next() -> UInt64 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return seed >> 7 }
        for _ in 0..<2_000 {
            // Many zero groups, because that is where the short spelling can go wrong.
            let value = (0..<8).reduce(UInt128(0)) { sum, _ in sum << 16 | UInt128(next() % 3 == 0 ? next() & 0xffff : 0) }
            let text = IPv6Address(rawValue: value).description
            XCTAssertEqual(try IPv6Address(text).rawValue, value)
            XCTAssertEqual(system(text)?.value, value)
        }
    }
    func testNetworks() throws {
        let net = try IPv6CIDR("2001:db8:1:2:3::4/64")
        XCTAssertEqual(net.description, "2001:db8:1:2::/64")
        XCTAssertTrue(net.contains(try IPv6Address("2001:db8:1:2:ffff::1"))); XCTAssertFalse(net.contains(try IPv6Address("2001:db8:1:3::1")))
        XCTAssertTrue(try IPv6CIDR("::/0").contains(try IPv6Address("ff02::1")))
        XCTAssertEqual(try IPv6CIDR("fd00::1").prefixLength, 128)
        XCTAssertEqual(try ["fd00::/8", "::/0", "fd00::/7"].map { try IPv6CIDR($0) }.sorted().map(\.description), ["::/0", "fc00::/7", "fd00::/8"])
        for text in ["::/129", "::/-1", "::/01", "::/", "::/1/2", "/64", "10.0.0.0/8"] { XCTAssertThrowsError(try IPv6CIDR(text), text) }
    }
}
