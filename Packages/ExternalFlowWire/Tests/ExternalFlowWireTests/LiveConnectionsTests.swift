// SPDX-License-Identifier: MIT
import XCTest
import ExternalFlowWire

final class LiveConnectionsTests: XCTestCase {
    func testUDP443IsOptionalAndOldReportsStayUnknown() throws {
        let query = LiveQuery(UUID(), UUID(), .poll)
        let old = LiveConnection(source: "org.test", hostname: nil, region: nil, udp: true, ipv6: false,
                                 rule: nil, uncertain: true)
        var six = LiveConnection(source: "org.test", hostname: nil, region: nil, udp: true, ipv6: true,
                                 rule: 1, uncertain: false, udp443: true)
        six.ipv6PathUnavailable = true
        let tcp = LiveConnection(source: "org.test", hostname: nil, region: nil, udp: false, ipv6: true,
                                 rule: nil, uncertain: false, udp443: true)
        let raw = try JSONEncoder().encode(LiveSnapshot(query, [old, six, tcp]))
        let rows = try LiveSnapshot.read(raw, for: query).rows
        XCTAssertNil(rows[0].udp443)
        XCTAssertEqual(rows[1].udp443, true)
        XCTAssertEqual(rows[1].ipv6PathUnavailable, true)
        XCTAssertNil(rows[2].udp443)
    }

    func testSessionAndViewerIsolationAndSize() throws {
        let request = LiveQuery(UUID(), UUID(), .poll)
        let raw = try request.encoded()
        XCTAssertEqual(try LiveQuery.read(raw).viewer, request.viewer)
        XCTAssertThrowsError(try LiveQuery.read(raw + Data(repeating: 0, count: 256)))
        XCTAssertThrowsError(try ApplicationFlowRequest.read(raw))
        let rows = (0..<64).map { index in
            LiveConnection(source: String(repeating: "s", count: 128), hostname: String(repeating: "h", count: 253),
                           region: "CN", udp: false, ipv6: false, rule: index, uncertain: false)
        }
        let data = try JSONEncoder().encode(LiveSnapshot(request, rows))
        XCTAssertEqual(try LiveSnapshot.read(data, for: request).rows, rows)
        XCTAssertThrowsError(try LiveSnapshot.read(data, for: .init(UUID(), request.viewer, .poll)))
        XCTAssertThrowsError(try LiveSnapshot.read(data, for: .init(request.session, UUID(), .poll)))
        let duplicate = try JSONEncoder().encode(LiveSnapshot(request, [rows[0], rows[0]]))
        XCTAssertThrowsError(try LiveSnapshot.read(duplicate, for: request))
        XCTAssertThrowsError(try LiveSnapshot.read(Data(count: 49153), for: request))
    }
}
