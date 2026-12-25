// SPDX-License-Identifier: MIT
// TEST DOUBLE of the resolver: names under .invalid, no query leaves the process.
import Foundation

enum ManagedServerNames {
    nonisolated(unsafe) private static var known: [String: String] = [:]
    private static let lock = NSLock()
    static func become(_ value: [String: String]) { lock.lock(); known = value; lock.unlock() }
    private static func read(_ name: String?) -> String? { lock.lock(); defer { lock.unlock() }; return name.flatMap { known[$0] } }
    static func resolve(_ names: [String?]) async -> [String?] { names.map(read) }
}
