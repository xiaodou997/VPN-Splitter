// SPDX-License-Identifier: MIT
import AppCore
import Foundation
import PolicyCore
import XCTest
@testable import ProviderConfiguration

final class ManagedOpenVPNTests: XCTestCase {
    private func pem(_ label: String) -> String { "-----BEGIN \(label)-----\nU1lOVEhFVElD\n-----END \(label)-----" }
    private func profile(_ extra: String = "auth-user-pass", server: String = "vpn.example.com 1194") throws -> OVProfile {
        try XCTUnwrap(OpenVPNImport.read(Data("client\nremote \(server)\n\(extra)\n<ca>\n\(pem("CERTIFICATE"))\n</ca>".utf8)).profile)
    }
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("openvpn"))
    }
    private func mode(_ url: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) }

    func testTheSavedFileRoundTripsAndKeepsOnlyWhatIsUsed() throws {
        let file = try ManagedOpenVPNFile(profile: profile(), username: "tester", password: "synthetic \"secret\"", keyPassword: "unused")
        XCTAssertTrue(file.complete); XCTAssertEqual(file.keyPassword, "")
        XCTAssertEqual(try ManagedOpenVPNFile(file.encoded()), file)
        XCTAssertFalse(try ManagedOpenVPNFile(profile: profile(), username: "tester").complete)
        XCTAssertFalse("\(file) \(String(reflecting: file)) \(Mirror(reflecting: file).children.count)".contains("secret"))
        XCTAssertThrowsError(try ManagedOpenVPNFile(profile: profile(), username: "two\nlines", password: "x"))
        // Text that did not come from this app is not accepted, even when it means the same.
        let text = String(decoding: try file.encoded(), as: UTF8.self)
        XCTAssertThrowsError(try ManagedOpenVPNFile(Data(text.replacingOccurrences(of: "client\\n", with: "client\\nup /bin/sh\\n").utf8)))
        XCTAssertThrowsError(try ManagedOpenVPNFile(Data(text.replacingOccurrences(of: "openvpn-connection-v1", with: "v2").utf8)))
        XCTAssertThrowsError(try ManagedOpenVPNFile(Data(count: ManagedWireGuardInput.maximumBytes + 1)))
    }

    func testRulesAreCheckedAgainstTheFile() throws {
        let file = try ManagedOpenVPNFile(profile: profile(server: "203.0.113.9 1194"), username: "a", password: "b")
        let metadata = ManagedConnectionMetadata.openVPN(file.profile.metadata)
        XCTAssertEqual(try metadata.review(targets: "10.0.0.0/8\n192.0.2.1"), 2)
        XCTAssertGreaterThan(try metadata.review(targets: "203.0.113.0/24"), 1) // The server itself stays direct.
        XCTAssertThrowsError(try metadata.review(targets: "203.0.113.9")) { XCTAssertEqual($0 as? ManagedWireGuardInputError, .infrastructureConflict) }
        XCTAssertGreaterThan(try metadata.review(targets: "", scope: .applications), 0)
        XCTAssertThrowsError(try metadata.review(targets: "10.0.0.1/8")) { XCTAssertEqual($0 as? ManagedWireGuardInputError, .policy) }
        XCTAssertThrowsError(try ManagedConnectionMetadata.openVPN(profile(server: "127.0.0.1 1194").metadata).review(targets: "10.0.0.0/8"))

        let archive = try ManagedWireGuardInput.encodePolicy("10.0.0.0/8", scope: .listed)
        let checked = try CheckedManagedInput.prepare(.openVPN, configuration: file.encoded(), policyArchive: archive)
        let binding = try ManagedDraftBinding(draft: UUID(), revision: UUID(), metadata: metadata, targets: "10.0.0.0/8")
        XCTAssertEqual(binding.kind, .openVPN)
        try binding.check(checked)
        XCTAssertThrowsError(try ManagedDraftBinding(draft: UUID(), revision: UUID(), metadata: metadata, targets: "10.0.0.0/9").check(checked))
        XCTAssertThrowsError(try CheckedManagedInput.prepare(.wireGuard, configuration: file.encoded(), policyArchive: archive))
        XCTAssertThrowsError(try CheckedManagedInput.prepare(.openVPN, configuration: Data("[Interface]".utf8), policyArchive: archive))
    }

    func testTheSystemConfigurationNamesTheFileAndNotTheKeychain() throws {
        let own = ManagedPrivateRecord.reference("x"), keychain = Data([1, 2])
        for (kind, right, wrong) in [(ManagedProtocol.openVPN, own, keychain), (.wireGuard, keychain, own)] {
            let profile = try ManagedProfileDescriptor(profileID: UUID(), credentialID: UUID(), policyRevision: UUID(), generation: 1, kind: kind)
            XCTAssertEqual(try ManagedProfileDescriptor(propertyList: profile.propertyList), profile)
            func saved(_ reference: Data, field: Data?) throws -> Data {
                try ManagedLaunchContract.saved(ManagedLaunchContract.providerConfiguration(for: profile, reference: reference), passwordReference: field).reference
            }
            XCTAssertEqual(try saved(right, field: kind == .wireGuard ? right : nil), right)
            XCTAssertThrowsError(try saved(wrong, field: kind == .wireGuard ? wrong : nil))
            XCTAssertThrowsError(try saved(right, field: kind == .wireGuard ? nil : keychain))
        }
    }

    func testTheFolderBelongsToTheUserAloneAndForgetsCompletely() async throws {
        try withFolder { folder in
            let files = ManagedPrivateFiles(directory: folder, ownerUID: getuid()), id = UUID()
            XCTAssertNil(try files.value(account: id.uuidString)); try files.remove(account: id.uuidString)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path)) // Nothing is made by looking.
            try files.replace(account: id.uuidString, value: Data("one".utf8))
            try files.replace(account: id.uuidString, value: Data("two".utf8))
            XCTAssertEqual(try files.value(account: id.uuidString), Data("two".utf8))
            XCTAssertThrowsError(try files.store(account: id.uuidString, value: Data("three".utf8)))
            let item = folder.appendingPathComponent(id.uuidString + ".connection")
            XCTAssertEqual(try mode(folder), 0o700); XCTAssertEqual(try mode(item), 0o600)
            // Records of this connection go with it, those of another one stay.
            func account(_ profile: UUID) -> String { "v1-openvpn:501:\(profile.uuidString):\(UUID().uuidString):\(UUID().uuidString):1" }
            let mine = account(id), first = try files.add(account: mine, value: Data("record".utf8))
            let other = account(UUID()), second = try files.add(account: other, value: Data("other".utf8))
            XCTAssertEqual(try files.read(reference: first).account, mine); XCTAssertThrowsError(try files.add(account: mine, value: Data()))
            XCTAssertThrowsError(try files.delete(reference: second, account: mine))
            try files.remove(account: id.uuidString)
            XCTAssertFalse(try files.exists(reference: first)); XCTAssertEqual(try files.read(reference: second).value, Data("other".utf8))
            try files.delete(reference: second, account: other)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
            // Anything that others could read or that points elsewhere is not used.
            try files.store(account: id.uuidString, value: Data("x".utf8))
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: item.path)
            XCTAssertThrowsError(try files.value(account: id.uuidString))
            try FileManager.default.removeItem(at: item)
            try FileManager.default.createSymbolicLink(at: item, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
            XCTAssertThrowsError(try files.value(account: id.uuidString))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            XCTAssertThrowsError(try files.replace(account: UUID().uuidString, value: Data("x".utf8)))
            for name in ["../x", "", id.uuidString.lowercased()] { XCTAssertThrowsError(try files.value(account: name)) }
            XCTAssertThrowsError(try files.read(reference: ManagedPrivateRecord.reference("../../etc/hosts")))
        }
    }

    func testAnUninstallTakesOnlyItsOwnFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ManagedPrivateFiles(directory: folder, ownerUID: getuid()), id = UUID()
        try files.removeRecords(); try files.removeConnections() // Nothing was ever saved here.
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try files.store(account: id.uuidString, value: Data("connection".utf8))
        let account = "v1-openvpn:501:\(id.uuidString):\(UUID().uuidString):\(UUID().uuidString):1"
        let reference = try files.add(account: account, value: Data("record".utf8))
        func write(_ name: String) throws { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        try write(".\(UUID().uuidString).tmp"); try write("notes.txt")
        try files.removeRecords()
        XCTAssertFalse(try files.exists(reference: reference))
        XCTAssertEqual(try files.value(account: id.uuidString), Data("connection".utf8))
        _ = try files.add(account: account, value: Data("record".utf8))
        try files.removeConnections()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["notes.txt"])
    }

    func testOnlyOpenVPNRecordsGoToTheFolder() async throws {
        final class Refusing: ManagedCredentialBackend, @unchecked Sendable {
            var used = 0
            func add(account: String, value: Data) throws -> Data { used += 1; throw ManagedCredentialBackendError.denied }
            func read(reference: Data) throws -> ManagedCredentialStoredItem { used += 1; throw ManagedCredentialBackendError.denied }
            func delete(reference: Data, account: String) throws { used += 1 }
            func exists(reference: Data) throws -> Bool { used += 1; return true }
            func removeRecords() throws { used += 1 }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keychain = Refusing()
        let vault = try ManagedCredentialVault(backend: ManagedRecordStorage(keychain: keychain, files: .init(directory: folder, ownerUID: getuid())), ownerUID: getuid())
        let material = try ManagedCredentialMaterial(configuration: Data("{}".utf8), policyArchive: Data([1]))
        func descriptor(_ kind: ManagedProtocol) throws -> ManagedProfileDescriptor {
            try .init(profileID: UUID(), credentialID: UUID(), policyRevision: UUID(), generation: 1, kind: kind)
        }
        let handle = try await vault.prepare(profile: descriptor(.openVPN), material: material)
        let loaded = try await vault.load(handle)
        XCTAssertEqual(loaded, material)
        try await vault.revoke(handle)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertEqual(keychain.used, 0)
        do { _ = try await vault.prepare(profile: descriptor(.wireGuard), material: material); XCTFail() } catch {}
        XCTAssertEqual(keychain.used, 1)
    }
}
