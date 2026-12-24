// SPDX-License-Identifier: MIT
#if os(macOS)
import Darwin
import Foundation
import PolicyCore
import XCTest
@testable import ExternalCore

/// Synthetic bytes via SDK declarations. Never invokes sysctl, if_indextoname or netstat.
final class ExternalNativeRouteTableTests: XCTestCase {
    private let host = RTF_UP | RTF_HOST | RTF_GATEWAY | RTF_STATIC | RTF_PROTO2
    private let neighbor = RTF_UP | RTF_HOST | RTF_LLINFO | RTF_WASCLONED | RTF_IFSCOPE

    private func ipv4(_ address: UInt32) -> [UInt8] {
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = UInt8(AF_INET)
        sa.sin_addr.s_addr = address.bigEndian
        return withUnsafeBytes(of: sa, Array.init)
    }

    private func frame(ip: UInt32 = 0xc6336404, gateway: [UInt8]? = nil, mask: [UInt8]? = nil,
                       flags: Int32? = nil, parent: Int32 = 0, expiry: Int32 = 0,
                       mutate: (inout rt_msghdr2) -> Void = { _ in }) -> Data {
        var h = rt_msghdr2()
        h.rtm_type = UInt8(RTM_GET2)
        h.rtm_version = UInt8(RTM_VERSION)
        h.rtm_index = 7
        h.rtm_flags = flags ?? host
        h.rtm_parentflags = parent
        h.rtm_rmx.rmx_expire = expiry
        h.rtm_addrs = RTA_DST | RTA_GATEWAY
        var body = ipv4(ip) + (gateway ?? ipv4(0xc0000201))
        if let mask {
            h.rtm_addrs |= RTA_NETMASK
            body += mask
        }
        while !body.count.isMultiple(of: 4) { body.append(0xee) }
        h.rtm_msglen = UInt16(MemoryLayout<rt_msghdr2>.size + body.count)
        mutate(&h)
        return withUnsafeBytes(of: h) { Data($0) } + Data(body)
    }

    private func read(_ bytes: Data) throws -> ExternalNativeRouteTable {
        try ExternalNativeRouteTable.decode(bytes, now: 100) { $0 == 7 ? "en7" : nil }
    }

    func testAllNetworkMaskLengthsWithOpaqueFamilyAndNonzeroPadding() throws {
        for prefix in 0...32 {
            let mask: UInt32 = prefix == 0 ? 0 : UInt32.max << (32 - prefix)
            let n = 4 + (prefix + 7) / 8
            var encoded = Array(ipv4(mask).prefix(n))
            encoded[0] = UInt8(n)
            encoded[1] = 255
            let route = frame(ip: 0xc6336404 & mask, mask: prefix == 0 ? [0, 0, 0, 0] : encoded,
                              flags: RTF_UP | RTF_GATEWAY | RTF_STATIC)
            let result = try read(route)
            XCTAssertEqual(result.rows.first?.destination.prefixLength, prefix)
            XCTAssertEqual(result.rows.first?.gateway, "192.0.2.1")
        }
    }

    func testOwnedScopedAndExpiryVsTextParser() throws {
        let bytes = frame(expiry: 101) + frame(ip: 0xc6336406, flags: host | RTF_IFSCOPE, expiry: 100)
        let text = "Internet:\nDestination Gateway Flags Netif Expire\n198.51.100.4 192.0.2.1 UGHS2 en7 1\n198.51.100.6 192.0.2.1 UGHS2I en7 !\n"
        XCTAssertEqual(try read(bytes).rows, try ExternalRouteTable.parse(Data(text.utf8)))
        XCTAssertEqual(try read(frame(flags: RTF_UP | RTF_HOST | RTF_REJECT)).rows.first?.usable, false)
        XCTAssertEqual(try read(frame(flags: RTF_UP | RTF_HOST | RTF_BLACKHOLE)).rows.first?.usable, false)
    }

    func testLinkAddressesAndVisibilityAreIndependentOfEpoch() throws {
        let link: [UInt8] = [8, 18, 7, 0, 6, 0, 0, 0]
        let mac: [UInt8] = [14, 18, 7, 0, 6, 0, 6, 0, 10, 0, 255, 1, 2, 3, 0, 0]
        let connected = frame(ip: 0xc0000200, gateway: link, mask: [7,0,0,0,255,255,255], flags: RTF_UP | RTF_CLONING)
        let cloned = frame(gateway: mac, flags: neighbor | RTF_IFREF)
        let reference = try read(connected).rows
        XCTAssertEqual(reference.first?.gateway, "link#7")
        let visible = try read(connected + cloned)
        XCTAssertEqual(visible.rows.first(where: { $0.flags == "UHLWIi" })?.gateway, "a:0:ff:1:2:3")
        XCTAssertEqual(ExternalRouteEpoch.rows(visible.rows), reference)
        let hidden = try read(connected + frame(gateway: mac, flags: neighbor, parent: RTF_PRCLONING))
        XCTAssertEqual(hidden.hidden, 1)
        XCTAssertEqual(hidden.rows, reference)
        let router = try read(connected + frame(gateway: mac, flags: neighbor | RTF_ROUTER))
        XCTAssertNotEqual(ExternalRouteEpoch.rows(router.rows), reference)
    }

    /// Clones that netstat leaves out can hold anything. Known bits without a
    /// letter and a cloning mask do not show in netstat either.
    func testWhatNetstatDoesNotShowNeverRejectsTheTable() throws {
        let clone = RTF_UP | RTF_HOST | RTF_GATEWAY | RTF_WASCLONED
        let reference = try read(frame()).rows
        for hidden in [
            frame(ip: 0xc6336409, gateway: [4, 30, 0, 0], flags: clone, parent: RTF_PRCLONING),
            frame(ip: 0xc6336409, flags: clone | Int32.min, parent: RTF_PRCLONING),
            frame(ip: 0xc6336409, flags: clone, parent: RTF_PRCLONING) { $0.rtm_index = 8 }
        ] {
            let table = try read(hidden + frame())
            XCTAssertEqual(table.rows, reference)
            XCTAssertEqual(table.hidden, 1)
        }
        for bit in [RTF_LOCAL, RTF_DELCLONE, RTF_NOIFREF, RTF_PINNED, RTF_CONDEMNED, RTF_DEAD] {
            XCTAssertEqual(try read(frame(flags: host | bit)).rows, reference)
        }
        XCTAssertEqual(try read(frame() + frame()).rows, reference)
        // The same clone is judged once its parent makes it visible.
        XCTAssertThrowsError(try read(frame(gateway: [4, 30, 0, 0], flags: clone)))
    }

    func testBridgeRenderingMatchesOnlyAuditedPatterns() throws {
        var bridge: [UInt8] = [14, 18, 7, 0, UInt8(IFT_BRIDGE), 0, 6, 0, 10, 0, 255, 1, 2, 3, 0, 0]
        let table = try read(frame(gateway: bridge, flags: neighbor))
        let text = "Internet:\nDestination Gateway Flags Netif Expire\n198.51.100.4 a.0.ff.1.2.3 UHLWI en7\n"
        XCTAssertEqual(table.rows, try ExternalRouteTable.parse(Data(text.utf8)))
        XCTAssertThrowsError(try read(frame(gateway: bridge, flags: host)))
        bridge[4] = 255
        XCTAssertThrowsError(try read(frame(gateway: bridge, flags: neighbor)))
    }

    func testRowBudgetIncludesFilteredRowsAndNamesAreLocalToOneDecode() throws {
        let hidden = frame(ip: 0xc6336408, flags: neighbor, parent: RTF_PRCLONING)
        var bytes = frame()
        for _ in 1..<8192 { bytes.append(hidden) }
        XCTAssertEqual(try read(bytes).hidden, 8191)
        bytes.append(hidden)
        XCTAssertThrowsError(try read(bytes)) { XCTAssertEqual($0 as? ExternalNativeRouteTable.Failure, .limits) }
        let pair = frame() + frame(ip: 0xc6336405)
        var calls = 0
        for _ in 0..<2 {
            _ = try ExternalNativeRouteTable.decode(pair, now: 100) { _ in calls += 1; return "en7" }
        }
        XCTAssertEqual(calls, 2)
    }

    func testInvalidFramesRejectWholeTable() throws {
        let good = frame()
        for end in 0..<good.count { XCTAssertThrowsError(try read(good.prefix(end))) }
        for bad in [
            frame { $0.rtm_msglen = 0 }, frame { $0.rtm_type = UInt8(RTM_GET) }, frame { $0.rtm_version = 0 },
            frame { $0.rtm_addrs |= RTA_AUTHOR }, frame { $0.rtm_index = 0 }, frame { $0.rtm_index = 8 },
            frame(flags: host | Int32.min), frame(gateway: [8,18,7,0,6,0,6,0]),
            frame(gateway: [255, 2, 0, 0]), frame(gateway: [4, 30, 0, 0]),
            frame(mask: [6,0,0,0,255,32], flags: RTF_UP),
            frame(mask: [5,0,0,0,255]), frame(mask: [7,0,0,0,255,255,255], flags: RTF_UP),
            frame(flags: RTF_UP)
        ] { XCTAssertThrowsError(try read(good + bad)) }
        XCTAssertThrowsError(try read(Data(count: ExternalRouteTable.maximumBytes + 1)))
    }
}
#endif
