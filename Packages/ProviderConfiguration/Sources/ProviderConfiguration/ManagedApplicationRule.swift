// SPDX-License-Identifier: MIT
import Foundation

/// One signed program whose traffic uses the tunnel, as the system identifies it. The
/// signature decides, so an update keeps its place and a copy with the same name does not
/// get one. Without a list of tools, the system also counts the tools a program starts.
public struct ManagedApplicationRule: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    public static let maximumCount = 256
    public let identifier: String
    public let requirement: String

    public init?(identifier: String, requirement: String) {
        guard (1...255).contains(identifier.utf8.count), (1...8192).contains(requirement.utf8.count),
              !(identifier + requirement).unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.identifier = identifier; self.requirement = requirement
    }
    public var description: String { "ManagedApplicationRule(<redacted>)" }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

#if os(macOS)
import NetworkExtension

extension ManagedApplicationRule {
    /// Nil for a rule this app would not have written.
    init?(_ native: NEAppRule) {
        let requirement: String? = native.matchDesignatedRequirement
        guard native.matchPath == nil, native.matchTools?.isEmpty != false, native.matchDomains?.isEmpty != false,
              let requirement else { return nil }
        self.init(identifier: native.matchSigningIdentifier, requirement: requirement)
    }
    var native: NEAppRule { NEAppRule(signingIdentifier: identifier, designatedRequirement: requirement) }
}
#endif
