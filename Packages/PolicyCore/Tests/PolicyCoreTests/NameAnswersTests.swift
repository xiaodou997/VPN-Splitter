// SPDX-License-Identifier: MIT
import XCTest
import PolicyCore

final class NameAnswersTests: XCTestCase {
    private func address(_ last: Int) -> IPv4Address { try! IPv4Address("198.51.100.\(last)") }

    func testAnAddressStaysForAWhileAndAFailureChangesNothing() {
        var answers = NameAnswers<IPv4Address>()
        XCTAssertNil(answers.addresses("a.test"))
        answers.record("a.test", [], at: 0)
        XCTAssertEqual(answers.addresses("a.test"), [])
        answers.record("a.test", [address(2), address(1)], at: 10)
        answers.record("a.test", [address(3)], at: 70)
        XCTAssertEqual(answers.addresses("a.test"), [address(3), address(1), address(2)]) // Newest first, then in order.
        answers.record("a.test", [], at: 5_000)
        XCTAssertEqual(answers.addresses("a.test")?.count, 3)
        // Ten minutes after the last sight of the old ones, and not before.
        answers.record("a.test", [address(3)], at: 609)
        XCTAssertEqual(answers.addresses("a.test")?.count, 3)
        answers.record("a.test", [address(3)], at: 610)
        XCTAssertEqual(answers.addresses("a.test"), [address(3)])
        XCTAssertNil(answers.addresses("b.test"))
    }
    func testManyAddressesKeepTheNewest() {
        var answers = NameAnswers<IPv4Address>()
        answers.record("a.test", Set((1...8).map(address)), at: 0)
        answers.record("a.test", Set((20...22).map(address)), at: 60)
        XCTAssertEqual(answers.addresses("a.test"), [20, 21, 22, 1, 2, 3, 4, 5].map(address))
    }
}
