// SPDX-License-Identifier: MIT
import XCTest
@testable import PolicyCore

final class WildcardTests: XCTestCase {
    func testAWildcardIsTheNameAndEverythingBelowIt() {
        for name in ["example.com", "www.example.com", "a.b.example.com"] { XCTAssertTrue(Wildcard.covers("example.com", name), name) }
        for name in ["badexample.com", "example.com.org", "com", "example.org"] { XCTAssertFalse(Wildcard.covers("example.com", name), name) }
        XCTAssertEqual(Wildcard.base(of: "x.cdn.example.com", in: ["example.com", "cdn.example.com"]), "cdn.example.com")
        XCTAssertNil(Wildcard.base(of: "example.org", in: ["example.com"]))
    }

    func testAProgramGetsAFewAddressesAndTheSameOnesAgain() {
        var answers = WildcardAnswers<Int>()
        XCTAssertEqual(answers.record("a", [9, 8, 7, 6, 5, 4], at: 1), [4, 5, 6, 7])
        // Another order and new addresses do not need new routes as long as known ones are there.
        XCTAssertEqual(answers.record("a", [1, 2, 7, 9], at: 2), [7, 1, 2, 9])
        XCTAssertEqual(answers.record("b", [7], at: 3), [7])
        XCTAssertEqual(answers.record("c", [], at: 4), [])
        XCTAssertEqual(answers.addresses, [7, 1, 2, 9, 4, 5, 6])
        XCTAssertEqual(answers.names(of: "a", in: ["a", "b"]), ["a": [1, 2, 4, 5, 6, 7, 9]])
    }

    func testTheOldestPlaceIsGivenAway() {
        var answers = WildcardAnswers<Int>()
        for name in 0..<Wildcard.maximumAddresses { _ = answers.record("n\(name).e", [name], at: Double(name)) }
        _ = answers.record("n0.e", [0], at: 500) // Still in use.
        XCTAssertEqual(answers.record("new.e", [1000, 1001], at: 501), [1000, 1001])
        XCTAssertEqual(answers.addresses.count, Wildcard.maximumAddresses)
        XCTAssertTrue(answers.addresses.contains(0)); XCTAssertFalse(answers.addresses.contains(1)); XCTAssertFalse(answers.addresses.contains(2))
        let names = answers.names(of: "e", in: ["e"])
        XCTAssertNil(names["n1.e"]); XCTAssertNil(names["n2.e"]); XCTAssertEqual(names["new.e"], [1000, 1001])
        XCTAssertEqual(names.count, Wildcard.maximumAddresses - 1)
    }
}
