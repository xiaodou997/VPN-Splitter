// SPDX-License-Identifier: MIT
import Foundation
import XCTest
#if os(macOS)
import ServiceManagement
#endif
@testable import ExternalControl

final class RouteServiceTests: XCTestCase {
    func testBoundedTypedRequests() throws {
        let id = UUID()
        func validate(_ action: RouteRequest.Action, _ index: UInt32 = 7,
                      _ add: [UInt32] = [], _ release: [UInt32] = [], _ sites: [RouteBlock]? = nil) throws {
            let input = RouteRequest(action, session: id, sequence: 1, index: index, add: add, release: release, sites: sites)
            let bytes = try JSONEncoder().encode(input)
            XCTAssertLessThanOrEqual(bytes.count, RouteRequest.maximumBytes)
            let copy = try JSONDecoder().decode(RouteRequest.self, from: bytes)
            XCTAssertEqual(copy.session, id)
            XCTAssertEqual(copy.id, input.id)
            XCTAssertEqual(copy.sites, sites)
            try copy.validate()
        }
        try validate(.hello, 0)
        try validate(.open)
        try validate(.leave)
        try validate(.update, 7, [1, 2], [3])
        try validate(.stop)
        XCTAssertThrowsError(try validate(.open, 0))
        XCTAssertThrowsError(try validate(.update, 7, [1], [1]))
        XCTAssertThrowsError(try validate(.update, 7, [1, 1]))
        XCTAssertThrowsError(try validate(.update, 7, [], Array(1...9)))
        XCTAssertThrowsError(try validate(.stop, 7, [1]))
        XCTAssertThrowsError(try validate(.audit, 0, [], [2]))
        // The largest list with the largest host batch still fits one message.
        let base = UInt32.max - 511
        let full = (0..<UInt32(RouteRequest.maximumSites)).map { RouteBlock(address: base + $0, prefix: 32) }
        try validate(.update, 7, (1...8).map { UInt32.max - $0 }, (9...16).map { UInt32.max - $0 }, full)
        try validate(.update, 7, [], [], [])
        try validate(.update, 7, [], [], [.init(address: 0x08080800, prefix: 24)])
        XCTAssertThrowsError(try validate(.update, 7, [], [], full + [.init(address: 1, prefix: 32)]))
        XCTAssertThrowsError(try validate(.update, 7, [], [], [full[0], full[0]]))
        for bad in [RouteBlock(address: 0x08080801, prefix: 24), .init(address: 0x08080000, prefix: 23), .init(address: 1, prefix: 33),
                    .init(address: 0, prefix: 0)] {
            XCTAssertThrowsError(try validate(.update, 7, [], [], [bad]))
        }
        for action in [RouteRequest.Action.open, .leave, .stop, .audit] {
            XCTAssertThrowsError(try validate(action, 7, [], [], []))
        }
        XCTAssertThrowsError(try RouteRequest(.open, session: id, sequence: .max, index: 1).validate())
    }

    // ADR-RULE-WILD-01: names with a port, or nothing to end it. Never a top-level or empty domain.
    func testNamesAreBoundedAndNeverWide() throws {
        func validate(_ names: [String]?, _ port: UInt16?, _ action: RouteRequest.Action = .names, sites: [RouteBlock]? = nil) throws {
            let request = RouteRequest(action, session: UUID(), sequence: 3, index: 7, sites: sites, names: names, port: port)
            let copy = try JSONDecoder().decode(RouteRequest.self, from: JSONEncoder().encode(request))
            XCTAssertEqual(copy.names, names); XCTAssertEqual(copy.port, port)
            try copy.validate()
        }
        try validate(["example.com", "a-b.example.org"], 49_152); try validate([], nil)
        let many = (0..<16).map { "n\($0).example.com" }
        try validate(many, 1024)
        for bad in [["com"], [""], ["*.example.com"], ["Example.com"], ["example.com."], [".example.com"], ["a..b"], ["-a.b"], ["a_b.example.com"], ["bücher.example"],
                    [String(repeating: "a", count: 64) + ".com"], ["example.com", "example.com"], many + ["x.example.com"]] {
            XCTAssertThrowsError(try validate(bad, 49_152), bad.first ?? "")
        }
        XCTAssertThrowsError(try validate(["example.com"], 53)); XCTAssertThrowsError(try validate(["example.com"], nil))
        XCTAssertThrowsError(try validate([], 49_152)); XCTAssertThrowsError(try validate(nil, nil)); XCTAssertThrowsError(try validate(nil, 49_152))
        for action in [RouteRequest.Action.hello, .open, .update, .leave, .stop] { XCTAssertThrowsError(try validate(["example.com"], 49_152, action)) }
        XCTAssertThrowsError(try validate(["example.com"], 49_152, sites: []))
        let largest = RouteRequest(.names, session: UUID(), sequence: 3, index: 7, names: (0..<16).map { n in String(repeating: "a.", count: 125) + "b\(n % 10)\(n / 10)" }, port: 65_535)
        try largest.validate(); XCTAssertLessThan(try JSONEncoder().encode(largest).count, RouteRequest.maximumBytes)
    }

    // An older service must refuse this app, not run a session without its sites.
    func testOlderServiceCannotReadTheOpeningRequest() throws {
        enum Older: String, Codable { case hello, begin, update, stop, audit, quiesce }
        struct OldRequest: Codable { let action: Older }
        for request in [RouteRequest(.open, session: UUID(), sequence: 1, index: 7), .init(.names, session: UUID(), sequence: 2, index: 7, names: ["example.com"], port: 5000)] {
            XCTAssertThrowsError(try JSONDecoder().decode(OldRequest.self, from: JSONEncoder().encode(request)))
        }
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

    func testOnlyAddedHostsCanBeRefused() throws {
        let request = RouteRequest(.update, session: UUID(), sequence: 3, index: 7, add: Array(1...8), release: [9])
        func read(_ response: RouteResponse) throws -> [UInt32] {
            let data = try JSONEncoder().encode(response)
            XCTAssertLessThanOrEqual(data.count, 512) // The client's limit.
            return try JSONDecoder().decode(RouteResponse.self, from: data).refusals(of: request)
        }
        XCTAssertEqual(try read(.init(request.id)), [])
        XCTAssertNil(RouteResponse(request.id).refused)
        XCTAssertEqual(try read(.init(request.id, refused: [2, 8])), [2, 8])
        XCTAssertEqual(try read(.init(request.id, refused: Array(1...8))).count, 8)
        for wrong in [[9], [10], [2, 2]] as [[UInt32]] { XCTAssertThrowsError(try read(.init(request.id, refused: wrong))) }
        let widest = RouteResponse(UUID(), refused: (0..<8).map { UInt32.max - $0 })
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(widest).count, 512)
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

    /// macOS reports removing nothing as an error, so an uninstall does not ask for it.
    @MainActor func testOnlyAServiceThatIsThereIsRemoved() {
        for status in [SMAppService.Status.enabled, .requiresApproval] { XCTAssertTrue(RouteServiceClient.isRegistered(status)) }
        for status in [SMAppService.Status.notRegistered, .notFound] { XCTAssertFalse(RouteServiceClient.isRegistered(status)) }
    }
    #endif
}
