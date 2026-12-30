// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import ExternalFlowWire
@testable import ExternalFlowProvider
import Foundation
import Network
import XCTest

final class WebPrefaceTests: XCTestCase, @unchecked Sendable {
    private let host = "video.example.org"
    private func vector(_ bytes: [UInt8]) -> [UInt8] {
        [UInt8(bytes.count >> 8), UInt8(bytes.count & 255)] + bytes
    }
    private func hello(_ name: String, duplicate: Bool = false, ech: Bool = false) -> [UInt8] {
        let names = [UInt8(0)] + vector(Array(name.utf8))
        let server = [UInt8(0), 0] + vector(vector(names))
        var fields = server
        if duplicate { fields += server }
        if ech { fields += [0xfe, 0x0d, 0, 1, 0] }
        var body: [UInt8] = [3, 3] + Array(repeating: 5, count: 32)
        body += [0, 0, 2, 19, 1, 1, 0]
        body += vector(fields)
        return [1, 0] + vector(body)
    }
    private func record(_ bytes: [UInt8]) -> Data { Data([22, 3, 1] + vector(bytes)) }

    func testTLSAcrossEveryRecordBoundaryAndByteReads() {
        let bytes = hello(host.uppercased())
        for split in 1..<bytes.count {
            var decoder = WebPreface(port: 443)
            let stream = record(Array(bytes[..<split])) + record(Array(bytes[split...]))
            for byte in stream.dropLast() { XCTAssertEqual(decoder.append(Data([byte])), .more) }
            XCTAssertEqual(decoder.append(stream.suffix(1)), .name(host))
        }
    }

    func testAmbiguityAndLimitsCannotConfirmTheName() {
        for data in [record(hello(host, duplicate: true)), record(hello(host, ech: true)),
                     record(hello("127.0.0.1")), record(hello("wrong..org")), record(hello("")),
                     Data([22,3,3,255,255]), Data([20,3,3,0,0])] {
            var decoder = WebPreface(port: 443)
            XCTAssertEqual(decoder.append(data), .unknown)
        }
        var http = WebPreface(port: 80)
        XCTAssertEqual(http.append(Data(repeating: 65, count: WebPreface.limit)), .unknown)
        for text in ["GET http://other.org/ HTTP/1.1\r\nHost: video.example.org",
                     "GET / HTTP/1.1\r\nHost: other.org\r\nHost: video.example.org",
                     "GET / HTTP/1.1\r\nHost: video.example.org:81",
                     "GET / HTTP/1.1\r\n Host: video.example.org", "GET / HTTP/1.1\r\nOther: video.example.org"] {
            var parser = WebPreface(port: 80)
            XCTAssertEqual(parser.append(Data((text + "\r\n\r\n").utf8)), .unknown)
        }
    }

    func testReplaysEveryReadOnceIncludingTrailingBytes() async throws {
        let http = Data("GET /movie HTTP/1.1\r\nHost: Video.example.org:80\r\n\r\n".utf8)
        for (port, data) in [(UInt16(80), http), (443, record(hello(host)))] {
            for cut in 1..<data.count {
                let original = data + Data([0, 1, 2, 3])
                var chunks = [Data(original.prefix(cut)), Data(original.dropFirst(cut))]
                let capture = try await WebPreface.capture(port: port) { chunks.isEmpty ? nil : chunks.removeFirst() }
                XCTAssertEqual(capture.bytes, original)
                XCTAssertEqual(capture.name, host)
                XCTAssertTrue(chunks.isEmpty)
            }
        }
        do {
            _ = try await WebPreface.capture(port: 443) { nil }
            XCTFail("A closed stream must not cause an outbound connection")
        } catch {}
    }

    func testRechecksExactBindingAndEntireOrderBeforeDirect() throws {
        let endpoint = NWEndpoint.hostPort(host: "2.3.4.5", port: 443)
        let ip: UInt32 = 0x02030405
        let site = ExternalSavedRule(kind: .domainSuffix, target: "example.org")
        let deny = ExternalSavedRule(kind: .domain, target: "private.example.org", routing: .init(.vpn))
        let bytes = try OrderedRules.encode([deny, site], way: .except, owners: [])
        let plan = ApplicationFlowPlan(applications: [], interfaceIndex: 7, order: bytes)
        let relay = try XCTUnwrap(OrderedRelay(plan) { throw ApplicationFlowError.unavailable })
        let flow = try XCTUnwrap(relay.flow(endpoint, hostname: nil, source: .unselected, bound: false, own: false, identified: true))
        var missing = false
        XCTAssertEqual(flow.way(endpoint, paths: nil, ipv6: nil, missingName: { missing = true }), .system)
        XCTAssertTrue(missing)
        let entries = try [host, deny.target, "other.org"].map {
            WebCandidates.Entry(ip, key: try XCTUnwrap(OrderedRules.names($0)?.first), until: 60)
        }
        let snapshot = WebCandidates(tunnel: 42, revision: 2, entries: entries)
        let check = try XCTUnwrap(flow.candidate(snapshot, now: 10))
        XCTAssertEqual(check.directRow(host, current: snapshot, now: 59), 1)
        XCTAssertNil(check.directRow(host, current: snapshot, now: 60))
        XCTAssertNil(check.directRow(host, current: .init(tunnel: 42, revision: 3, entries: []), now: 12))
        XCTAssertNil(flow.candidate(snapshot, now: 60))
        for name: String? in [nil, "other.org", "new.example.org", deny.target] {
            XCTAssertNil(check.directRow(name, current: snapshot, now: 11))
        }
        let ssh = NWEndpoint.hostPort(host: "2.3.4.5", port: 22)
        XCTAssertNil(relay.flow(ssh, hostname: nil, source: .unselected, bound: false, own: false,
                                identified: true)?.candidate(snapshot, now: 10))
    }
}
#endif
