// SPDX-License-Identifier: MIT
import Foundation

protocol ManagedConfigurationFileBackend: Sendable {
    func value(account: String) throws -> Data?
    func store(account: String, value: Data) throws
    func replace(account: String, value: Data) throws
    func remove(account: String) throws
    /// Every connection of this app, with the records made from them.
    func removeConnections() throws
}
extension ManagedConfigurationFileBackend {
    func replace(account: String, value: Data) throws {
        try remove(account: account)
        try store(account: account, value: value)
    }
}

/// The saved connections, one item each: imported WireGuard files with their keys in the
/// App's private Keychain, OpenVPN connections with their account in the app's own folder.
/// The App needs them again whenever the rules change. They never leave it except as the
/// material of a connection the user starts.
public actor ManagedConfigurationFiles {
    private let backend: any ManagedConfigurationFileBackend
    private let own: any ManagedConfigurationFileBackend
    init(backend: any ManagedConfigurationFileBackend, own: any ManagedConfigurationFileBackend) {
        self.backend = backend; self.own = own
    }
    private func holder(_ kind: ManagedProtocol) -> any ManagedConfigurationFileBackend { kind == .openVPN ? own : backend }

    /// Nil when this connection has no file here, for instance one from an older version.
    public func read(_ connection: UUID, _ kind: ManagedProtocol = .wireGuard) throws -> Data? {
        do {
            guard let value = try holder(kind).value(account: connection.uuidString) else { return nil }
            guard (1...ManagedWireGuardInput.maximumBytes).contains(value.count) else { throw ManagedCredentialBackendError.invalidResult }
            return value
        } catch { throw ManagedTransferError.unavailable }
    }
    public func save(_ file: Data, for connection: UUID, _ kind: ManagedProtocol = .wireGuard) throws {
        guard (1...ManagedWireGuardInput.maximumBytes).contains(file.count) else { throw ManagedTransferError.capacity }
        do {
            let holder = holder(kind)
            try holder.replace(account: connection.uuidString, value: file)
            guard try holder.value(account: connection.uuidString) == file else { throw ManagedCredentialBackendError.writeUnconfirmed }
        } catch { throw ManagedTransferError.unavailable }
    }
    public func remove(_ connection: UUID, _ kind: ManagedProtocol = .wireGuard) throws {
        do { try holder(kind).remove(account: connection.uuidString) } catch { throw ManagedTransferError.unavailable }
    }
    /// For an uninstall that does not keep the connections. It cannot be undone.
    public func removeAll() throws {
        do { try own.removeConnections(); try backend.removeConnections() } catch { throw ManagedTransferError.unavailable }
    }
}
