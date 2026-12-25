// SPDX-License-Identifier: MIT
import Foundation
import AppCore
import PolicyCore

/// One OpenVPN connection as the app saves it and hands it to the extension: the profile
/// written from the accepted directives, and what the user typed. Never logged or shown.
public struct ManagedOpenVPNFile: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let profile: OVProfile
    public let username: String
    public let password: String
    public let keyPassword: String

    public init(profile: OVProfile, username: String = "", password: String = "", keyPassword: String = "") throws {
        guard [username, password, keyPassword].allSatisfy({ $0.isEmpty || OpenVPNImport.isCredential($0) }) else {
            throw ManagedWireGuardInputError.configuration
        }
        let metadata = profile.metadata
        self.profile = profile
        // Nothing is kept that the connection has no use for.
        self.username = metadata.needsAccount ? username : ""
        self.password = metadata.needsAccount ? password : ""
        self.keyPassword = metadata.lockedKey ? keyPassword : ""
    }
    /// The user has nothing left to type.
    public var complete: Bool {
        (!profile.metadata.needsAccount || !username.isEmpty && !password.isEmpty) && (!profile.metadata.lockedKey || !keyPassword.isEmpty)
    }

    private struct Stored: Codable {
        var schema = "openvpn-connection-v1"
        let profile: String
        var username: String?, password: String?, keyPassword: String?
    }
    public init(_ data: Data) throws {
        guard !data.isEmpty, data.count <= ManagedWireGuardInput.maximumBytes else { throw ManagedWireGuardInputError.resourceLimit }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.schema == Stored(profile: "").schema,
              let profile = try? OpenVPNImport.read(Data(stored.profile.utf8)).profile, profile.text() == stored.profile else {
            throw ManagedWireGuardInputError.configuration
        }
        try self.init(profile: profile, username: stored.username ?? "", password: stored.password ?? "", keyPassword: stored.keyPassword ?? "")
    }
    public func encoded() throws -> Data {
        func value(_ text: String) -> String? { text.isEmpty ? nil : text }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(Stored(profile: profile.text(), username: value(username), password: value(password),
                                                    keyPassword: value(keyPassword))) else { throw ManagedWireGuardInputError.configuration }
        guard data.count <= ManagedWireGuardInput.maximumBytes else { throw ManagedWireGuardInputError.resourceLimit }
        return data
    }
    public var description: String { "ManagedOpenVPNFile(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// Checked before saving, before handing over and again inside the extension. What the
/// server assigns is known only after connecting; the rules are then checked once more.
public struct CheckedManagedOpenVPNInput: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let file: ManagedOpenVPNFile
    public let policy: IPv4Policy
    public let scope: ManagedTrafficScope
    fileprivate let configuration: Data
    fileprivate let policyArchive: Data
    public var metadata: OVMetadata { file.profile.metadata }
    public var description: String { "CheckedManagedOpenVPNInput(<redacted>; configuration-only)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

public enum ManagedOpenVPNInput {
    public static func prepare(configuration: Data, policyArchive: Data) throws -> CheckedManagedOpenVPNInput {
        guard !policyArchive.isEmpty, policyArchive.count <= ManagedWireGuardInput.maximumBytes else { throw ManagedWireGuardInputError.resourceLimit }
        let source = configuration.withUnsafeBytes { Data($0) }, archive = policyArchive.withUnsafeBytes { Data($0) }
        let file = try ManagedOpenVPNFile(source)
        let (policy, scope) = try ManagedWireGuardInput.decode(archive)
        _ = try review(file.profile.metadata, policy: policy)
        return .init(file: file, policy: policy, scope: scope, configuration: source, policyArchive: archive)
    }

    /// The rules against what the file alone tells: the addresses of its servers and those
    /// that never use a tunnel. Returns how many address blocks use the VPN.
    static func review(_ metadata: OVMetadata, policy: IPv4Policy) throws -> Int {
        do { try metadata.validate() } catch { throw ManagedWireGuardInputError.configuration }
        let hosts = Set(metadata.servers.filter { !$0.isHostname }.map(\.host)).sorted()
        guard hosts.allSatisfy(ManagedWireGuardInput.isUnicast) else { throw ManagedWireGuardInputError.endpoint }
        let context = PlanContext(sessionID: "material-validation-only", backendID: BackendCapabilities.openVPN.backendID, generation: 0, networkEpoch: 0)
        let fixed = try ManagedWireGuardInput.reserved() + hosts.enumerated().map {
            InfrastructureRequirement(id: "server-\($0 + 1)", role: .vpnEndpoint, cidr: try IPv4CIDR($1 + "/32"))
        }
        do {
            let plan = try IPv4ConstrainedPolicyCompiler.compile(ManagedWireGuardInput.keepingDirect(policy, fixed), capabilities: .openVPN,
                context: context, constraints: .init(context: context, infrastructure: fixed),
                limits: .init(maxRules: ManagedWireGuardInput.maximumRules + fixed.count))
            let count = plan.routes.filter { $0.action == .vpn }.count
            guard count > 0 else { throw ManagedWireGuardInputError.policy }
            return count
        } catch let error as PolicyCompilationError { throw ManagedWireGuardInput.reason(error, policy) }
    }
}

/// The part of a saved connection that is no secret: what the app compares and shows.
public enum ManagedConnectionMetadata: Equatable, Sendable {
    case wireGuard(WGMetadata), openVPN(OVMetadata)

    public var kind: ManagedProtocol {
        switch self { case .wireGuard: .wireGuard; case .openVPN: .openVPN }
    }
    /// How many address blocks would use the VPN, or why these rules cannot work.
    public func review(targets: String, scope: ManagedTrafficScope = .listed) throws -> Int {
        switch self {
        case .wireGuard(let value): try ManagedWireGuardInput.reviewDraft(value, targets: targets, scope: scope)
        case .openVPN(let value): try ManagedOpenVPNInput.review(value, policy: ManagedWireGuardInput.draftPolicy(targets, scope: scope))
        }
    }
}

/// The material of either protocol after its own checks.
public enum CheckedManagedInput: Sendable {
    case wireGuard(CheckedManagedWireGuardInput), openVPN(CheckedManagedOpenVPNInput)

    public static func prepare(_ kind: ManagedProtocol, configuration: Data, policyArchive: Data) throws -> Self {
        switch kind {
        case .wireGuard: .wireGuard(try ManagedWireGuardInput.prepare(configuration: configuration, policyArchive: policyArchive))
        case .openVPN: .openVPN(try ManagedOpenVPNInput.prepare(configuration: configuration, policyArchive: policyArchive))
        }
    }
    public var metadata: ManagedConnectionMetadata {
        switch self { case .wireGuard(let value): .wireGuard(value.metadata); case .openVPN(let value): .openVPN(value.metadata) }
    }
    public var policy: IPv4Policy {
        switch self { case .wireGuard(let value): value.policy; case .openVPN(let value): value.policy }
    }
    public var scope: ManagedTrafficScope {
        switch self { case .wireGuard(let value): value.scope; case .openVPN(let value): value.scope }
    }
    /// The bytes that passed the checks, for the one place that keeps them.
    func withValidatedSource<T>(_ body: (Data, Data) throws -> T) rethrows -> T {
        switch self {
        case .wireGuard(let value): try value.withValidatedSource(body)
        case .openVPN(let value): try body(value.configuration, value.policyArchive)
        }
    }
}
