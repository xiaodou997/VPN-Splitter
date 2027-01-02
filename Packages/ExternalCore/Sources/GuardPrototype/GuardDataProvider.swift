// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Network
import NetworkExtension
import Synchronization
import Security

extension DisconnectedFilter.Identity {
    static func verified(_ token: Data?) -> Self? {
        guard let token, token.count == MemoryLayout<audit_token_t>.size else { return nil }
        var guest: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        let attrs = [kSecGuestAttributeAudit as String: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &guest) == errSecSuccess,
              let guest, SecCodeCheckValidity(guest, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              let hash = values[kSecCodeInfoUnique as String] as? Data else { return nil }
        let identity = Self(identifier: identifier, codeHash: hash)
        return identity.valid ? identity : nil
    }
}


extension DisconnectedFilter.Destination {
    init(endpoint: NWEndpoint?) {
        switch endpoint {
        case .hostPort(.ipv4(let ip), _):
            self = .ipv4(ip.rawValue.reduce(0) { ($0 << 8) | UInt32($1) })
        case .hostPort(.ipv6(let ip), _):
            let bytes = ip.rawValue
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes.dropFirst(10).prefix(2).allSatisfy({ $0 == 255 }) {
                self = .ipv4(bytes.suffix(4).reduce(0) { ($0 << 8) | UInt32($1) })
            } else {
                self = .ipv6
            }
        default: self = .unknown
        }
    }
}

/// Candidate only. The packet filter must be running in this same process.
public final class GuardDataProvider: NEFilterDataProvider {
    private let instance = UUID()

    public override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        GuardGate.shared.start(filterConfiguration, socket: true, instance: instance, completion: completionHandler)
    }

    public override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        GuardGate.shared.stop(socket: true, instance: instance)
        completionHandler()
    }

    public override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        if flow.direction == .inbound { return .allow() }
        guard flow.direction == .outbound, let socket = flow as? NEFilterSocketFlow,
              let policy = GuardGate.shared.socketPolicy(instance) else { return .drop() }
        let source = policy.filter.needsSource ? DisconnectedFilter.Identity.verified(flow.sourceAppAuditToken) : nil
        let dest = DisconnectedFilter.Destination(endpoint: socket.remoteFlowEndpoint)
        switch policy.filter.decision(dest, source: source) {
        case .pass: return .allow()
        case .reject: return .drop()
        case .protect:
            guard case .ipv4 = dest else { return .drop() }
            var port: UInt16?
            if case .hostPort(_, let local) = socket.localFlowEndpoint { port = local.rawValue }
            return GuardGate.shared.admit(policy.id, proto: socket.socketProtocol, port: port) ? .allow() : .drop()
        }
    }
}
#endif
