// SPDX-License-Identifier: MIT
import Foundation

/// Why the extension did not start, or ended, a managed connection. Only this number
/// crosses to the app: no addresses, names or framework text.
public enum ManagedRunFailure: Int, Error, Sendable, CaseIterable {
    case unavailable = 1, configuration, network, otherVPN, serverName, ruleConflict, engine, settings, cleanup, routing
    // OpenVPN tells more than WireGuard: the server answers with a reason.
    case credentials, oneTimeCode, serverIdentity, clientIdentity, refused, keyPassword, noAddress, encryption, silent
    /// Nothing of the list can use the VPN: no website has an address that could.
    case siteName

    public static let domain = "VPNSplitter.WireGuard"
    public var error: NSError { NSError(domain: Self.domain, code: rawValue) }

    /// The system may wrap what the extension reported. The entry point has a domain of
    /// its own for requests it refuses before a run exists; 2004 is the configuration.
    public init?(reported error: (any Error)?) {
        var next = error as NSError?
        for _ in 0..<4 {
            guard let current = next else { return nil }
            if current.domain == Self.domain, let value = Self(rawValue: current.code) { self = value; return }
            if current.domain == "VPNSplitter.Managed" { self = current.code == 2004 ? .configuration : .unavailable; return }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}
