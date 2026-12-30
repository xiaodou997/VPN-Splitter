// SPDX-License-Identifier: MIT
import Foundation
import Observation
import Synchronization

/// Shared by SwiftUI, AppKit and diagnostics built off the main actor. Only the
/// app changes the language. Other clients of ExternalCore have no preference I/O.
public enum SplitLanguage: String, CaseIterable, Sendable {
    case chinese = "zh-Hans"
    case english = "en"

    public var title: String { self == .chinese ? "简体中文" : "English" }
    public var locale: Locale { Locale(identifier: rawValue) }
    public var bundle: Bundle { Self.resources[self] ?? .main }

    public func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }

    private static let resources = Dictionary(uniqueKeysWithValues: allCases.compactMap { language -> (Self, Bundle)? in
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return nil }
        return (language, bundle)
    })

    private static let selection = Selection()
    public static var current: Self { selection.value }
    @MainActor public func apply() { Self.selection.value = self }

    // Register reads in nested view bodies, including those using computed
    // model strings. Switching must not recreate editors or reset a session.
    @Observable fileprivate final class Selection: Sendable {
        private let storage = Mutex<SplitLanguage>(.chinese)
        var value: SplitLanguage {
            get {
                access(keyPath: \.value)
                return storage.withLock { $0 }
            }
            set {
                guard value != newValue else { return }
                withMutation(keyPath: \.value) { storage.withLock { $0 = newValue } }
            }
        }
    }
}
