// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import XCTest
@testable import ExternalCore

final class ExternalTablePipeTests: XCTestCase {
    func testDelayedFragmentsAndEOF() throws {
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        let expected = Data(repeating: 65, count: 68_001)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) {
            defer { try? writer.close() }
            try? writer.write(contentsOf: expected.prefix(1))
            try? writer.write(contentsOf: expected.dropFirst())
        }
        let data = try ExternalSystemSnapshotReader.readTablePipe(pipe.fileHandleForReading.fileDescriptor,
                                                                 deadline: .now() + .seconds(2))
        XCTAssertEqual(data, expected)
    }

    func testDeadlineInvalidDescriptorAndCancellationAreFailures() {
        let pipe = Pipe()
        let fd = pipe.fileHandleForReading.fileDescriptor
        defer { try? pipe.fileHandleForWriting.close() }
        XCTAssertThrowsError(try ExternalSystemSnapshotReader.readTablePipe(fd, deadline: .now() + .milliseconds(5)))
        XCTAssertThrowsError(try ExternalSystemSnapshotReader.readTablePipe(-1, deadline: .now() + .seconds(1)))
        let task = Task.detached {
            try ExternalSystemSnapshotReader.readTablePipe(fd, deadline: .now() + .seconds(5))
        }
        task.cancel()
        let cancelled = expectation(description: "cancelled read")
        Task.detached {
            if case .failure(ExternalError.readFailed) = await task.result { cancelled.fulfill() }
        }
        wait(for: [cancelled], timeout: 1)
    }

    func testFirstBytePastBudgetFailsEvenWithEOF() {
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        DispatchQueue.global().async {
            defer { try? writer.close() }
            try? writer.write(contentsOf: Data(repeating: 32, count: ExternalRouteTable.maximumBytes + 1))
        }
        XCTAssertThrowsError(try ExternalSystemSnapshotReader.readTablePipe(
            pipe.fileHandleForReading.fileDescriptor, deadline: .now() + .seconds(3))) {
            XCTAssertEqual($0 as? ExternalError, .limitExceeded)
        }
    }
}
#endif
