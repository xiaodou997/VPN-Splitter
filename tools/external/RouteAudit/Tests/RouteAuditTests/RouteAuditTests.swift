// SPDX-License-Identifier: MIT
import ExternalCore
import Foundation
import PolicyCore
import XCTest
@testable import RouteAudit

/// Synthetic rows only. The decoder has its own tests in ExternalCore.
final class RouteAuditTests: XCTestCase {
    private func row(_ last: UInt32, _ flags: String, gateway: String = "192.0.2.1", expired: Bool = false) throws -> ExternalRoute {
        .init(destination: try IPv4CIDR(address: IPv4Address(rawValue: 0xc6336400 + last), prefixLength: 32),
              gateway: gateway, interface: "en7", flags: flags, isExpired: expired)
    }

    func testCoverageCountersAndReportNeverDiscloseRawFields() throws {
        var summary = AuditSummary()
        summary.countCoverage(.init(rows: [try row(4, "UGHS2"), try row(6, "UHLWIi", expired: true)]))
        XCTAssertEqual(summary.lastMatched?.proto2, 1)
        XCTAssertEqual(summary.lastMatched?.neighborPattern, 1)
        XCTAssertEqual(summary.windowsWithScoped, 1)
        XCTAssertEqual(summary.windowsWithExpired, 1)
        let text = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        for field in ["198.51.", "192.0.", "en7", "UGHS2", "UHLWIi"] { XCTAssertFalse(text.contains(field)) }
    }

    func testNoMatchCreditForInstabilityOrEpochOnlyEquality() throws {
        let a: Set = [try row(4, "UGHS2")]
        let b = a.union([try row(8, "UHLWI", gateway: "a:0:ff:1:2:3")])
        XCTAssertEqual(ExternalRouteEpoch.rows(a), ExternalRouteEpoch.rows(b))
        XCTAssertEqual(Window.classify(before: a, first: a, second: b, after: b), .changed)
        XCTAssertEqual(Window.classify(before: a, first: a, second: b, after: a), .mismatch)
        XCTAssertEqual(Window.classify(before: a, first: a, second: a, after: a), .equal)
    }
}
