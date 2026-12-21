// SPDX-License-Identifier: MIT
import Foundation

public enum ExternalControlIdentity {
    // A product daemon is compiled for one peer family only. Both generations
    // occupy the same launchd slot, so an old registration must be retired first.
    #if VPN_UNIFIED_HELPER
    public static let unified = true
    #if EXTERNAL_HELPER_ROUTE_TRIAL
    private static let marker = "P2Trial"
    #else
    private static let marker = "P2Review"
    #endif
    #else
    private static let marker = Bundle.main.object(forInfoDictionaryKey: "VPNUnifiedTrial") as? Bool == true ? "P2Trial" : "P2Review"
    public static let unified = Bundle.main.bundleIdentifier == "io.github.xiaodou997.VPNSplitter" &&
        Bundle.main.object(forInfoDictionaryKey: "VPNUnifiedHost") as? String == marker
    #endif
    public static let app = unified ? "io.github.xiaodou997.VPNSplitter" : "io.github.xiaodou997.VPNSplitter.ExternalControl"
    public static let helper = unified ? "io.github.xiaodou997.VPNSplitter.UnifiedHelper" : "io.github.xiaodou997.VPNSplitter.ExternalHelper"
    public static let service = "io.github.xiaodou997.VPNSplitter.ExternalHelper.v2"
    public static let plist = service + ".plist"
    public static func requirement(team: String, helper: Bool) throws -> String {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else {
            throw ExternalControlError.authentication
        }
        var value = "anchor apple generic and identifier \"\(helper ? Self.helper : app)\" and certificate leaf[subject.OU] = \"\(team)\""
        if unified && !helper { value += " and info[VPNUnifiedHost] = \"\(marker)\"" }
        for entitlement in ["com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation",
                            "com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.allow-unsigned-executable-memory"] {
            value += " and ! (entitlement[\"\(entitlement)\"] exists)"
        }
        return value
    }
}
#if os(macOS)
import Security
import Darwin

@objc public protocol ExternalHelperXPC {
    func request(_ data: Data, reply: @escaping @Sendable (Data) -> Void)
}
public extension ExternalControlIdentity {
    /// Team comes from our own validated code signature, never the caller or environment.
    static func currentTeam(helper: Bool) throws -> String {
        guard helper ? (getuid() == 0 && geteuid() == 0) : (getuid() > 0 && geteuid() == getuid()) else {
            throw ExternalControlError.authentication
        }
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], let team = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              let flags = fields[kSecCodeInfoFlags as String] as? NSNumber,
              flags.uint32Value & 0x10000 != 0 /* public kSecCodeSignatureRuntime */ else { throw ExternalControlError.authentication }
        let own = try requirement(team: team, helper: helper)
        guard SecCodeCheckValidity(code, SecCSFlags(rawValue: 0), try compiledRequirement(own)) == errSecSuccess else {
            throw ExternalControlError.authentication
        }
        // Validate both strings before the Foundation setters, which can raise ObjC exceptions.
        _ = try compiledRequirement(requirement(team: team, helper: !helper))
        return team
    }
    static func compiledRequirement(_ text: String) throws -> SecRequirement {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, SecCSFlags(rawValue: 0), &result) == errSecSuccess,
              let result else { throw ExternalControlError.authentication }
        return result
    }
}
#endif
