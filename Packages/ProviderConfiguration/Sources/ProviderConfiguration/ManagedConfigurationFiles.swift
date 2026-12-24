// SPDX-License-Identifier: MIT
import Foundation

protocol ManagedConfigurationFileBackend: Sendable {
    func value(account: String) throws -> Data?
    func store(account: String, value: Data) throws
    func remove(account: String) throws
}

/// The imported .conf files, keys included, in the App's private Keychain: one item per
/// connection. The App needs them again whenever the rules change. They never leave it
/// except as the material of a connection the user starts.
public actor ManagedConfigurationFiles {
    private let backend: any ManagedConfigurationFileBackend
    init(backend: any ManagedConfigurationFileBackend) { self.backend = backend }

    /// Nil when this connection has no file here, for instance one from an older version.
    public func read(_ connection: UUID) throws -> Data? {
        do {
            guard let value = try backend.value(account: connection.uuidString) else { return nil }
            guard (1...ManagedWireGuardInput.maximumBytes).contains(value.count) else { throw ManagedCredentialBackendError.invalidResult }
            return value
        } catch { throw ManagedTransferError.unavailable }
    }
    public func save(_ file: Data, for connection: UUID) throws {
        guard (1...ManagedWireGuardInput.maximumBytes).contains(file.count) else { throw ManagedTransferError.capacity }
        do {
            try backend.remove(account: connection.uuidString)
            try backend.store(account: connection.uuidString, value: file)
            guard try backend.value(account: connection.uuidString) == file else { throw ManagedCredentialBackendError.writeUnconfirmed }
        } catch { throw ManagedTransferError.unavailable }
    }
    public func remove(_ connection: UUID) throws {
        do { try backend.remove(account: connection.uuidString) } catch { throw ManagedTransferError.unavailable }
    }
}
