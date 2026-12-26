// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Security
import LocalAuthentication
import Darwin

extension ManagedCredentialVault {
    /// Does not read or write Keychain until prepare/load/revoke is explicitly called.
    /// The factory pins items to the containing App's OWN signed application identifier,
    /// never the new Mach-service App Group. No login/System Keychain fallback exists.
    public static func forContainingApp(expectedBundleIdentifier: String) throws -> ManagedCredentialVault {
        let applicationID = try ManagedAppKeychain.containingApp(expectedBundleIdentifier)
        let keychain = ManagedAppKeychain(service: expectedBundleIdentifier + ".managed-credentials.v1", accessGroup: applicationID)
        let files = try ManagedPrivateFiles.forContainingApp(expectedBundleIdentifier)
        return try ManagedCredentialVault(backend: ManagedRecordStorage(keychain: keychain, files: files), ownerUID: getuid())
    }
}

extension ManagedConfigurationFiles {
    /// The same signed-App rules as the vault, in a service of its own.
    public static func forContainingApp(expectedBundleIdentifier: String) throws -> ManagedConfigurationFiles {
        let applicationID = try ManagedAppKeychain.containingApp(expectedBundleIdentifier)
        return ManagedConfigurationFiles(backend: ManagedAppKeychain(
            service: expectedBundleIdentifier + ".wireguard-files.v1", accessGroup: applicationID),
            own: try ManagedPrivateFiles.forContainingApp(expectedBundleIdentifier))
    }
}

/// What this module keeps in Application Support, named after the app.
public enum ManagedAppFolder {
    static let connections = ".openvpn", lease = ".managed"
    public static func names(_ bundleIdentifier: String) -> [String] { [connections, lease].map { bundleIdentifier + $0 } }
}

extension ManagedPrivateFiles {
    /// Nothing is created before the first OpenVPN connection is saved.
    static func forContainingApp(_ bundleIdentifier: String) throws -> ManagedPrivateFiles {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return .init(directory: base.appendingPathComponent(bundleIdentifier + ManagedAppFolder.connections, isDirectory: true), ownerUID: getuid())
    }
}

extension ManagedAppKeychain {
    static func containingApp(_ expectedBundleIdentifier: String) throws -> String {
        guard !expectedBundleIdentifier.isEmpty, expectedBundleIdentifier.utf8.count <= 200,
              Bundle.main.bundleIdentifier == expectedBundleIdentifier,
              Bundle.main.bundleURL.pathExtension == "app",
              getuid() > 0, geteuid() == getuid() else {
            throw ManagedCredentialError(reason: .invalidAppContext)
        }
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let signing = info as? [String: Any],
              let entitlements = signing[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let applicationID = entitlements["com.apple.application-identifier"] as? String,
              applicationID.hasSuffix("." + expectedBundleIdentifier), applicationID.utf8.count <= 240,
              applicationID != expectedBundleIdentifier else {
            throw ManagedCredentialError(reason: .invalidAppContext)
        }
        return applicationID
    }
}

/// APP USER CONTEXT ONLY. The access group is the signed containing App identifier,
/// not a group shared with the root system extension. No extension-side reader.
struct ManagedAppKeychain: ManagedCredentialBackend {
    let service: String
    let accessGroup: String

    // Query builders let macOS tests inspect Security keys WITHOUT real item access.
    func query(reference: Data? = nil, account: String? = nil, scoped: Bool = true) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var result: [String: Any] = [
            kSecUseDataProtectionKeychain as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        if scoped {
            result[kSecClass as String] = kSecClassGenericPassword
            result[kSecAttrService as String] = service
            result[kSecAttrAccessGroup as String] = accessGroup
            result[kSecAttrSynchronizable as String] = false
        }
        if let reference { result[kSecValuePersistentRef as String] = reference }
        if let account { result[kSecAttrAccount as String] = account }
        return result
    }
    func addQuery(account: String, value: Data) -> [String: Any] {
        var result = query(account: account)
        result[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        result[kSecValueData as String] = value
        result[kSecReturnPersistentRef as String] = true
        return result
    }
    func readQuery(reference: Data) -> [String: Any] {
        var result = query(reference: reference)
        result[kSecMatchLimit as String] = kSecMatchLimitOne
        result[kSecReturnAttributes as String] = true
        result[kSecReturnData as String] = true
        return result
    }
    func existsQuery(reference: Data) -> [String: Any] {
        var result = query(reference: reference, scoped: false)
        result[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        result[kSecMatchLimit as String] = kSecMatchLimitOne
        result[kSecReturnAttributes as String] = true
        return result
    }
    func add(account: String, value: Data) throws -> Data {
        var result: CFTypeRef?
        let status = SecItemAdd(addQuery(account: account, value: value) as CFDictionary, &result)
        try check(status)
        guard let reference = result as? Data, !reference.isEmpty,
              reference.count <= ManagedLaunchContract.maximumReferenceBytes else {
            throw ManagedCredentialBackendError.writeUnconfirmed
        }
        return Data(reference)
    }
    func read(reference: Data) throws -> ManagedCredentialStoredItem {
        var result: CFTypeRef?
        try check(SecItemCopyMatching(readQuery(reference: reference) as CFDictionary, &result))
        guard let fields = result as? [String: Any],
              fields[kSecAttrService as String] as? String == service,
              fields[kSecAttrAccessGroup as String] as? String == accessGroup,
              fields[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              let account = fields[kSecAttrAccount as String] as? String,
              let value = fields[kSecValueData as String] as? Data,
              value.count <= ManagedCredentialRecord.maximumBytes else {
            throw ManagedCredentialBackendError.invalidResult
        }
        return ManagedCredentialStoredItem(account: account, value: Data(value))
    }
    func delete(reference: Data, account: String) throws {
        let status = SecItemDelete(query(reference: reference, account: account) as CFDictionary)
        guard status != errSecItemNotFound else { return } // Vault still checks exact-ref absence.
        try check(status)
    }
    func exists(reference: Data) throws -> Bool {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(existsQuery(reference: reference) as CFDictionary, &result)
        if status == errSecItemNotFound { return false }
        try check(status)
        guard result != nil else { throw ManagedCredentialBackendError.invalidResult }
        return true
    }
    func removeRecords() throws { try removeItems() }
    /// Everything under the one service and access group of this value. One call may remove
    /// a single match or all of them, so it is repeated until nothing is found.
    private func removeItems() throws {
        for _ in 0..<10_000 {
            let status = SecItemDelete(query() as CFDictionary)
            if status == errSecItemNotFound { return }
            try check(status)
        }
        throw ManagedCredentialBackendError.writeUnconfirmed
    }
    fileprivate func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw ManagedCredentialBackendError.missing
        case errSecDuplicateItem: throw ManagedCredentialBackendError.duplicate
        case errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled, errSecMissingEntitlement:
            throw ManagedCredentialBackendError.denied
        default: throw ManagedCredentialBackendError.unavailable
        }
    }
}

extension ManagedAppKeychain: ManagedConfigurationFileBackend {
    func valueQuery(account: String) -> [String: Any] {
        var result = query(account: account)
        result[kSecMatchLimit as String] = kSecMatchLimitOne
        result[kSecReturnData as String] = true
        return result
    }
    func value(account: String) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(valueQuery(account: account) as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let value = result as? Data else { throw ManagedCredentialBackendError.invalidResult }
        return Data(value)
    }
    func store(account: String, value: Data) throws { _ = try add(account: account, value: value) }
    func remove(account: String) throws {
        let status = SecItemDelete(query(account: account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
    func removeConnections() throws { try removeRecords() } // Another service than the records.
}
#endif
