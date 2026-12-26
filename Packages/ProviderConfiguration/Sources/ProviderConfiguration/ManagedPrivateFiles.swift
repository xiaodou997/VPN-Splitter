// SPDX-License-Identifier: MIT
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// OpenVPN connections, name and password included, in one folder of the app that only the
/// current macOS user can open. Not the Keychain, by the user's decision (ADR-OV-INT-01):
/// other programs of the same user can read these files, as they can any other file.
/// One file per connection, and next to it the record that the system configuration names.
struct ManagedPrivateFiles: ManagedCredentialBackend, ManagedConfigurationFileBackend {
    static let maximumBytes = 200_000
    let directory: URL
    let ownerUID: UInt32

    // MARK: connections
    func value(account: String) throws -> Data? { try read(connection(account)) }
    func store(account: String, value: Data) throws { try write(value, connection(account), replacing: false) }
    func replace(account: String, value: Data) throws { try write(value, connection(account), replacing: true) }
    /// The connection and every record made from it: no copy of a password stays behind.
    func remove(account: String) throws {
        let name = try connection(account), prefix = String(name.dropLast(Self.connectionSuffix.count)) + "."
        guard let folder = try open(create: false) else { return }
        defer { close(folder) }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for item in names where item.hasPrefix(prefix) { try unlink(item, folder) }
    }

    // MARK: records
    func add(account: String, value: Data) throws -> Data {
        let name = try record(account)
        let content = try PropertyListSerialization.data(fromPropertyList: ["account": account, "value": value], format: .binary, options: 0)
        try write(content, name, replacing: false)
        return ManagedPrivateRecord.reference(name)
    }
    func read(reference: Data) throws -> ManagedCredentialStoredItem {
        guard let data = try read(name(reference)) else { throw ManagedCredentialBackendError.missing }
        guard let fields = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              Set(fields.keys) == ["account", "value"], let account = fields["account"] as? String,
              let value = fields["value"] as? Data else { throw ManagedCredentialBackendError.invalidResult }
        return .init(account: account, value: value)
    }
    func delete(reference: Data, account: String) throws {
        let name = try name(reference)
        guard try record(account) == name else { throw ManagedCredentialBackendError.denied }
        guard let folder = try open(create: false) else { return }
        defer { close(folder) }
        try unlink(name, folder)
    }
    func exists(reference: Data) throws -> Bool { try read(name(reference)) != nil }

    // MARK: uninstall
    func removeRecords() throws { try removeFiles([Self.recordSuffix, Self.temporarySuffix]) }
    func removeConnections() throws { try removeFiles([Self.connectionSuffix, Self.recordSuffix, Self.temporarySuffix]) }
    /// Only names that this type gives. A file of someone else stays.
    private func removeFiles(_ suffixes: [String]) throws {
        guard let folder = try open(create: false) else { return }
        defer { close(folder) }
        for item in try FileManager.default.contentsOfDirectory(atPath: directory.path) where suffixes.contains(where: item.hasSuffix) {
            try unlink(item, folder)
        }
    }

    // MARK: names
    private static let connectionSuffix = ".connection", recordSuffix = ".record", temporarySuffix = ".tmp"
    private func connection(_ account: String) throws -> String {
        guard let id = ManagedWire.uuid(account) else { throw ManagedCredentialBackendError.invalidResult }
        return id.uuidString + Self.connectionSuffix
    }
    /// `v1-openvpn:owner:profile:credential:revision:generation` names its file by two of its UUIDs.
    private func record(_ account: String) throws -> String {
        let parts = account.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6, let profile = ManagedWire.uuid(parts[2]), let credential = ManagedWire.uuid(parts[3]) else {
            throw ManagedCredentialBackendError.invalidResult
        }
        return "\(profile.uuidString).\(credential.uuidString)" + Self.recordSuffix
    }
    private func name(_ reference: Data) throws -> String {
        guard let name = ManagedPrivateRecord.name(reference) else { throw ManagedCredentialBackendError.invalidResult }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[2] == "record", ManagedWire.uuid(parts[0]) != nil, ManagedWire.uuid(parts[1]) != nil else {
            throw ManagedCredentialBackendError.invalidResult
        }
        return name
    }

    // MARK: files
    private func open(create: Bool) throws -> Int32? {
        if create, mkdir(directory.path, 0o700) != 0, errno != EEXIST { throw ManagedCredentialBackendError.unavailable }
        let folder = directory.path.withCString { posixOpen($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
        guard folder >= 0 else {
            if errno == ENOENT, !create { return nil }
            throw ManagedCredentialBackendError.unavailable
        }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == ownerUID, info.st_mode & 0o077 == 0 else {
            close(folder); throw ManagedCredentialBackendError.denied
        }
        return folder
    }
    private func read(_ name: String) throws -> Data? {
        guard let folder = try open(create: false) else { return nil }
        defer { close(folder) }
        let file = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else {
            if errno == ENOENT { return nil }
            throw ManagedCredentialBackendError.unavailable
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == ownerUID,
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size <= Self.maximumBytes else { throw ManagedCredentialBackendError.denied }
        guard let data = try? handle.read(upToCount: Self.maximumBytes + 1), data.count <= Self.maximumBytes else {
            throw ManagedCredentialBackendError.unavailable
        }
        return data
    }
    /// A private sibling first, then one rename: a failure keeps what was there.
    private func write(_ data: Data, _ name: String, replacing: Bool) throws {
        guard data.count <= Self.maximumBytes, let folder = try open(create: true) else { throw ManagedCredentialBackendError.invalidResult }
        defer { close(folder) }
        let temporary = ".\(UUID().uuidString)" + Self.temporarySuffix
        let file = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw ManagedCredentialBackendError.unavailable }
        defer { unlinkat(folder, temporary, 0) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); throw ManagedCredentialBackendError.unavailable }
        if replacing {
            guard renameat(folder, temporary, folder, name) == 0 else { throw ManagedCredentialBackendError.unavailable }
        } else {
            guard linkat(folder, temporary, folder, name, 0) == 0 else {
                throw errno == EEXIST ? ManagedCredentialBackendError.duplicate : .unavailable
            }
        }
    }
    private func unlink(_ name: String, _ folder: Int32) throws {
        guard unlinkat(folder, name, 0) == 0 || errno == ENOENT else { throw ManagedCredentialBackendError.unavailable }
    }
}
/// The method above hides the system call of the same name.
private func posixOpen(_ path: UnsafePointer<CChar>, _ flags: Int32) -> Int32 { open(path, flags) }

/// WireGuard records stay in the Keychain; OpenVPN records go to the app's own folder.
/// The account decides for a new record, the reference for one that exists.
struct ManagedRecordStorage: ManagedCredentialBackend {
    let keychain: any ManagedCredentialBackend
    let files: ManagedPrivateFiles
    private func holder(_ reference: Data) -> any ManagedCredentialBackend {
        ManagedPrivateRecord.isReference(reference) ? files : keychain
    }
    func add(account: String, value: Data) throws -> Data {
        try (account.hasPrefix(ManagedCredentialHandle.openVPN) ? files : keychain).add(account: account, value: value)
    }
    func read(reference: Data) throws -> ManagedCredentialStoredItem { try holder(reference).read(reference: reference) }
    func delete(reference: Data, account: String) throws { try holder(reference).delete(reference: reference, account: account) }
    func exists(reference: Data) throws -> Bool { try holder(reference).exists(reference: reference) }
    func removeRecords() throws { try files.removeRecords(); try keychain.removeRecords() }
}
