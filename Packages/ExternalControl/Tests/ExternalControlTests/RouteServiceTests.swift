// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalControl

final class RouteServiceTests: XCTestCase {
    func testBoundedTypedRequests() throws {
        let id = UUID()
        func validate(_ action: RouteRequest.Action, _ index: UInt32 = 7,
                      _ add: [UInt32] = [], _ release: [UInt32] = []) throws {
            let input = RouteRequest(action, session: id, sequence: 1, index: index, add: add, release: release)
            let bytes = try JSONEncoder().encode(input)
            let copy = try JSONDecoder().decode(RouteRequest.self, from: bytes)
            XCTAssertEqual(copy.session, id)
            XCTAssertEqual(copy.id, input.id)
            try copy.validate()
        }
        try validate(.hello, 0)
        try validate(.begin)
        try validate(.update, 7, [1, 2], [3])
        try validate(.stop)
        XCTAssertThrowsError(try validate(.begin, 0))
        XCTAssertThrowsError(try validate(.update, 7, [1], [1]))
        XCTAssertThrowsError(try validate(.update, 7, [1, 1]))
        XCTAssertThrowsError(try validate(.update, 7, [], Array(1...9)))
        XCTAssertThrowsError(try validate(.stop, 7, [1]))
        XCTAssertThrowsError(try validate(.audit, 0, [], [2]))
        XCTAssertThrowsError(try RouteRequest(.begin, session: id, sequence: .max, index: 1).validate())
    }

    #if os(macOS)
    @MainActor func testFreshServiceRecordIsNotAMissingBundle() throws {
        XCTAssertTrue(try RouteServiceClient.needsRegistration(.notFound, files: true))
        XCTAssertTrue(try RouteServiceClient.needsRegistration(.notRegistered, files: true))
        XCTAssertFalse(try RouteServiceClient.needsRegistration(.enabled, files: true))
        XCTAssertThrowsError(try RouteServiceClient.needsRegistration(.requiresApproval, files: true)) {
            XCTAssertEqual($0 as? RouteServiceError, .permission)
        }
        XCTAssertThrowsError(try RouteServiceClient.needsRegistration(.notFound, files: false)) {
            XCTAssertEqual($0 as? RouteServiceError, .notInstalled)
        }
    }

    func testPeerRequirementsSeparateOldAndCurrentIdentities() throws {
        let team = "ABCDE12345"
        let host = try RouteServiceIdentity.requirement(team, service: false)
        let service = try RouteServiceIdentity.requirement(team, service: true)
        XCTAssertTrue(host.contains("Product1"))
        XCTAssertFalse(host.contains("TrialV6"))
        XCTAssertTrue(service.contains(RouteServiceIdentity.label))
        XCTAssertFalse(service.contains("ScopeAgent"))
        XCTAssertThrowsError(try RouteServiceIdentity.requirement("invalid", service: false))
        XCTAssertThrowsError(try RouteServiceIdentity.team(service: false))
    }
    #endif
}
