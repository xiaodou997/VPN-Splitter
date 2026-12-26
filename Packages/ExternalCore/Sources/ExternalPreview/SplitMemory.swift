// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation

/// What the user looked at last. Every VPN has its own last way.
@MainActor
struct SplitMemory {
    let defaults: UserDefaults
    private static let source = "splitSource", way = "splitWay."

    /// Nil before the first choice with this version.
    var source: SplitSource? {
        get { defaults.string(forKey: Self.source).flatMap(SplitSource.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.source) }
    }
    /// The VPN of another application has only the one way.
    func way(_ source: SplitSource) -> SplitWay {
        source == .app ? .except : defaults.string(forKey: Self.way + source.rawValue).flatMap(SplitWay.init(rawValue:)) ?? .except
    }
    func remember(_ way: SplitWay, _ source: SplitSource) {
        if source != .app { defaults.set(way.rawValue, forKey: Self.way + source.rawValue) }
    }

    /// What a version before 3.0 used. Its own entries stay, so that it still finds them.
    var earlier: EarlierLists.Current {
        guard let id = defaults.string(forKey: "selectedWireGuardDraftID").flatMap(UUID.init(uuidString:)) else { return .external }
        func has(_ key: String) -> Bool { defaults.stringArray(forKey: key)?.contains(id.uuidString) == true }
        return .connection(id, has("wireGuardApplicationDraftIDs") ? .applications : has("wireGuardBypassDraftIDs") ? .bypass : .include)
    }
}
#endif
