// SPDX-License-Identifier: MIT
#if os(macOS)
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

/// Not registered with macOS. This lab provider has no connected/allow-all switch.
final class GuardDataProvider: NEFilterDataProvider {
    private let active = Mutex<DisconnectedFilter?>(nil)

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        do {
            guard let data = filterConfiguration.vendorConfiguration?["guardSnapshot"] as? Data else {
                throw DisconnectedFilter.Failure.invalid
            }
            let snapshot = try DisconnectedFilter(data)
            active.withLock { $0 = snapshot }
            completionHandler(nil)
        } catch {
            completionHandler(DisconnectedFilter.Failure.invalid)
        }
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        if flow.direction == .inbound { return .allow() }
        guard flow.direction == .outbound, let socket = flow as? NEFilterSocketFlow,
              let filter = active.withLock({ $0 }) else { return .drop() }
        let source = filter.needsSource ? DisconnectedFilter.Identity.verified(flow.sourceAppAuditToken) : nil
        return filter.blocks(.init(endpoint: socket.remoteFlowEndpoint), source: source) ? .drop() : .allow()
    }
}
#endif
