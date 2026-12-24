// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore

final class ExternalNetworkChangesTests: XCTestCase {
    private func message(_ type: UInt8, version: UInt8 = 5, error: Int32 = 0, addresses: Int32 = 1, family: UInt8 = 2) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 124)
        bytes[0] = 124
        bytes[2] = version
        bytes[3] = type
        withUnsafeBytes(of: addresses) { bytes.replaceSubrange(12..<16, with: $0) }
        withUnsafeBytes(of: error) { bytes.replaceSubrange(24..<28, with: $0) }
        bytes[92] = 16
        bytes[93] = family
        return bytes
    }
    private func matters(_ bytes: [UInt8]) -> Bool { bytes.withUnsafeBytes(ExternalRouteEvent.matters) }

    func testOnlyMessagesThatCannotChangeAnIPv4SnapshotAreIgnored() {
        for type in [0x1, 0x2, 0x3, 0x6, 0xb, 0xc, 0xd, 0xe, 0x12, 0xff] as [UInt8] { XCTAssertTrue(matters(message(type)), "\(type)") }
        for type in [0x4, 0x5, 0x7, 0x8, 0xf, 0x10] as [UInt8] { XCTAssertFalse(matters(message(type)), "\(type)") }
        for type in [0x1, 0x2, 0x3] as [UInt8] {
            XCTAssertFalse(matters(message(type, error: 17)))
            XCTAssertFalse(matters(message(type, family: 30)))
            XCTAssertTrue(matters(message(type, addresses: 2, family: 30))) // No destination to judge.
        }
        // Not understood means that something may have changed.
        XCTAssertTrue(matters(message(0x4, version: 6)))
        for length in 0..<28 { XCTAssertTrue(matters(Array(message(0x4).prefix(length)))) }
        XCTAssertTrue(matters(Array(message(0x1).prefix(93))))
    }

    func testReviewFollowsChangesAndRestsWithoutThem() {
        var schedule = ExternalReviewSchedule(interval: .seconds(1), rest: .seconds(15))
        let start = ContinuousClock.now
        func due(_ seconds: Double, _ count: UInt64?) -> Bool { schedule.due(at: start + .seconds(seconds), count: count) }
        XCTAssertTrue(due(0, 4))
        schedule.reviewed(at: start, count: 4)
        XCTAssertFalse(due(0.5, 5)) // Never more often than before.
        XCTAssertTrue(due(1, 5))
        XCTAssertFalse(due(14.9, 4))
        XCTAssertTrue(due(15, 4))
        XCTAssertTrue(due(1, nil)) // The change source is gone: back to the timer.
        schedule.reviewed(at: start, count: nil)
        XCTAssertFalse(due(0.9, nil))
        XCTAssertTrue(due(1, nil))
        XCTAssertTrue(due(1, 4))
    }

    func testChangeDuringACaptureIsReviewedNextTime() {
        var schedule = ExternalReviewSchedule(interval: .milliseconds(400))
        let start = ContinuousClock.now, tally = ExternalChangeTally()
        let before = tally.count
        tally.note()
        schedule.reviewed(at: start, count: before)
        XCTAssertTrue(schedule.due(at: start + .milliseconds(400), count: tally.count))
    }

    private func pair() throws -> (Int32, Int32) {
        var ends: [Int32] = [0, 0]
        #if canImport(Darwin)
        let kind = SOCK_DGRAM
        #else
        let kind = Int32(SOCK_DGRAM.rawValue)
        #endif
        guard socketpair(AF_UNIX, kind, 0, &ends) == 0 else { throw ExternalError.readFailed }
        return (ends[0], ends[1])
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }

    func testListenerCountsRelevantMessagesAndReportsALostSocket() async throws {
        let (reader, writer) = try pair(), tally = ExternalChangeTally()
        let listener = ExternalRouteListener(socket: reader, tally: tally, queue: .init(label: "test"))
        for bytes in [message(0x1), message(0x4), message(0x1, family: 30), message(0xe)] {
            XCTAssertEqual(send(writer, bytes, bytes.count, 0), bytes.count)
        }
        await eventually { tally.count == 2 }
        // A burst larger than one wake-up is still counted to the end.
        for _ in 0..<600 {
            let bytes = message(0x2)
            while send(writer, bytes, bytes.count, Int32(MSG_DONTWAIT)) < 0 { try await Task.sleep(for: .milliseconds(1)) }
        }
        await eventually { tally.count == 602 }
        XCTAssertEqual(send(writer, [UInt8](), 0, 0), 0) // Ends the stream for the reader.
        await eventually { tally.count == nil }
        listener.cancel()
        close(writer)
    }
}
