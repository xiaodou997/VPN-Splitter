// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ProviderConfiguration

private final class FileItems: ManagedConfigurationFileBackend, @unchecked Sendable {
    var items: [String: Data] = [:]
    var locked = false
    private func open() throws { if locked { throw ManagedCredentialBackendError.denied } }
    func value(account: String) throws -> Data? { try open(); return items[account] }
    func store(account: String, value: Data) throws {
        try open()
        guard items[account] == nil else { throw ManagedCredentialBackendError.duplicate }
        items[account] = value
    }
    func remove(account: String) throws { try open(); items[account] = nil }
    func removeConnections() throws { try open(); items = [:] }
}

final class ManagedConfigurationFilesTests: XCTestCase {
    func testOneFilePerConnection() async throws {
        let items = FileItems(), files = ManagedConfigurationFiles(backend: items, own: FileItems()), first = UUID(), second = UUID()
        let none = try await files.read(first)
        XCTAssertNil(none)
        try await files.save(Data("one".utf8), for: first)
        try await files.save(Data("two".utf8), for: second)
        try await files.save(Data("new".utf8), for: first)
        let read = try await files.read(first)
        XCTAssertEqual(read, Data("new".utf8)); XCTAssertEqual(items.items.count, 2)
        try await files.remove(first); try await files.remove(first)
        XCTAssertEqual(items.items, [second.uuidString: Data("two".utf8)])
    }
    func testAnUninstallRemovesBothKindsOrSaysThatItDidNot() async throws {
        let items = FileItems(), own = FileItems(), files = ManagedConfigurationFiles(backend: items, own: own)
        try await files.save(Data("one".utf8), for: UUID())
        try await files.save(Data("two".utf8), for: UUID(), .openVPN)
        items.locked = true
        do { try await files.removeAll(); XCTFail() } catch { XCTAssertEqual(error as? ManagedTransferError, .unavailable) }
        XCTAssertEqual(items.items.count, 1); XCTAssertTrue(own.items.isEmpty)
        items.locked = false
        try await files.removeAll(); try await files.removeAll()
        XCTAssertTrue(items.items.isEmpty)
    }
    func testLimitsAndALockedKeychainAreErrorsAndNotAMissingFile() async throws {
        let items = FileItems(), files = ManagedConfigurationFiles(backend: items, own: FileItems()), id = UUID()
        for value in [Data(), Data(count: ManagedWireGuardInput.maximumBytes + 1)] {
            do { try await files.save(value, for: id); XCTFail() } catch { XCTAssertEqual(error as? ManagedTransferError, .capacity) }
        }
        items.locked = true
        do { _ = try await files.read(id); XCTFail() } catch { XCTAssertEqual(error as? ManagedTransferError, .unavailable) }
        do { try await files.save(Data([1]), for: id); XCTFail() } catch { XCTAssertEqual(error as? ManagedTransferError, .unavailable) }
    }
    func testReasonSurvivesWrappingAndNothingElseIsGuessed() {
        for reason in ManagedRunFailure.allCases {
            XCTAssertEqual(ManagedRunFailure(reported: reason.error), reason)
            XCTAssertEqual(ManagedRunFailure(reported: NSError(domain: "system", code: 9, userInfo: [NSUnderlyingErrorKey: reason.error])), reason)
        }
        XCTAssertEqual(ManagedRunFailure(reported: NSError(domain: "VPNSplitter.Managed", code: 2004)), .configuration)
        XCTAssertEqual(ManagedRunFailure(reported: NSError(domain: "VPNSplitter.Managed", code: 2003)), .unavailable)
        XCTAssertNil(ManagedRunFailure(reported: NSError(domain: "system", code: 4)))
        XCTAssertNil(ManagedRunFailure(reported: nil))
    }
    func testTheApplicationSplitConfigurationIsNotAWireGuardOne() throws {
        let profile = try ManagedProfileDescriptor(profileID: UUID(), credentialID: UUID(), policyRevision: UUID(), generation: 1)
        XCTAssertTrue(ManagedLaunchContract.isApplicationSplit(["VPNSplitterApplicationsV8": UUID().uuidString]))
        XCTAssertFalse(ManagedLaunchContract.isApplicationSplit(ManagedLaunchContract.providerConfiguration(for: profile)))
        XCTAssertFalse(ManagedLaunchContract.isApplicationSplit(nil))
    }
}
