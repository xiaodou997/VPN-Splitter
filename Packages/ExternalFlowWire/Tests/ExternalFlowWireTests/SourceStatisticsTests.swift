// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalFlowWire

final class SourceStatisticsTests: XCTestCase {
    func testBoundedCategoriesAndNonIdentifyingReport() throws {
        var report = ExternalFlowProbeReport()
        let ids = ["com.google.Chrome.helper", "com.microsoft.VSCode", "org.python.Python",
                   "com.apple.example", "org.example.private"]
        for (index, id) in ids.enumerated() {
            report.record(transport: .tcp, category: .classify(id), hasSource: true,
                          hasHostname: index == 0, applicationMatched: index == 1, skippedDomain: index == 2)
        }
        for i in 0..<1024 {
            report.record(transport: .udp, category: .classify("org.example.other-\(i)"),
                          hasSource: true, hasHostname: false)
        }
        XCTAssertEqual(report.applicationMatches, 1)
        XCTAssertEqual(report.domainRuleSkippedHostnameNil, 1)
        XCTAssertEqual(report.buckets?.count, 5)
        XCTAssertEqual(report.buckets?["other"]?.total, 1025)
        XCTAssertEqual(report.buckets?["electron"]?.applicationMatches, 1)
        XCTAssertEqual(report.buckets?["browser"]?.withRemoteHostname, 1)
        let data = try JSONEncoder().encode(report.validated())
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertLessThan(data.count, ExternalFlowProbeSnapshotStore.maximumBytes)
        for raw in ids + ["org.example", "sourceAppSigningIdentifier"] { XCTAssertFalse(text.contains(raw)) }
        XCTAssertEqual(try JSONDecoder().decode(ExternalFlowProbeReport.self, from: data).validated(), report)
    }

    func testLegacyIsDistinctFromZeroAndCannotSmuggleV2Fields() throws {
        var report = ExternalFlowProbeReport()
        report.record(transport: .tcp, category: .other, hasSource: false, hasHostname: false)
        XCTAssertEqual(report.applicationMatches, 0)
        let old = try report.legacyReport().validated()
        XCTAssertNil(old.applicationMatches)
        XCTAssertNil(old.domainRuleSkippedHostnameNil)
        let encoder = JSONEncoder()
        let bytes = try encoder.encode(old)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("buckets"))
        XCTAssertEqual(try JSONDecoder().decode(ExternalFlowProbeReport.self, from: bytes).validated(), old)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(report)) as? [String: Any])
        object["format"] = old.format
        XCTAssertThrowsError(try JSONDecoder().decode(ExternalFlowProbeReport.self,
            from: JSONSerialization.data(withJSONObject: object)).validated())
    }

    func testCategoryPrefixMustMatchComponent() {
        XCTAssertEqual(FlowSourceCategory.classify("com.google.ChromeBetaImposter"), .other)
        XCTAssertEqual(FlowSourceCategory.classify("com.apple.Safari.helper"), .browser)
        XCTAssertEqual(FlowSourceCategory.classify(nil), .other)
        XCTAssertEqual(FlowSourceCategory.classify("com.apple." + String(repeating: "a", count: 129)), .other)
    }

    func testInvalidOrInconsistentCountsAndUnknownKeysRejectWholeReport() throws {
        var report = ExternalFlowProbeReport()
        report.record(transport: .tcp, category: .browser, hasSource: true, hasHostname: true)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        let buckets = try XCTUnwrap(object["buckets"] as? [String: [String: Int]])
        let row = try XCTUnwrap(buckets["browser"])
        func reject(_ key: String, _ value: Any) throws {
            var changed = object
            changed[key] = value
            let data = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try JSONDecoder().decode(ExternalFlowProbeReport.self, from: data).validated())
        }
        try reject("buckets", ["org.example.secret": row])
        try reject("buckets", [String: Int]())
        try reject("buckets", NSNull())
        try reject("domainRuleSkippedHostnameNil", 1)
        try reject("domainRuleSkippedHostnameNil", -1)
        for key in ["tcp", "udp", "total", "withRemoteHostname", "applicationMatches"] {
            for number in [-1, 2, Int.max] {
                var bad = row; bad[key] = number
                try reject("buckets", ["browser": bad])
            }
        }
    }
}
