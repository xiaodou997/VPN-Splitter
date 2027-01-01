// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalFlowWire
import ExternalCore

/// Each viewer has its own buffer. Outstanding relays cannot populate a later viewer.
final class LiveMonitor: @unchecked Sendable {
    let viewer: UUID
    private let lock = NSLock()
    private var expiry: ContinuousClock.Instant?
    private var ids: [UUID] = []
    private var rows: [UUID: LiveConnection] = [:]

    init(_ viewer: UUID, now: ContinuousClock.Instant = .now) {
        self.viewer = viewer
        expiry = now + .seconds(4)
    }

    func close() {
        lock.withLock {
            expiry = nil
            ids.removeAll()
            rows.removeAll()
        }
    }

    func active(at now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { expiry.map { now < $0 } ?? false }
    }

    func poll(at now: ContinuousClock.Instant = .now) -> [LiveConnection]? {
        lock.withLock {
            guard let until = expiry, now < until else { return nil }
            expiry = now + .seconds(4)
            return ids.reversed().compactMap { rows[$0] }
        }
    }

    static func domain(_ name: String?) -> String? {
        guard let name, name.utf8.count <= 254, OrderedRules.names(name) != nil else { return nil }
        return ExternalSavedRule.normalizedDomainValue(name, suffix: false)
    }

    func add(_ row: LiveConnection) -> LiveSample {
        lock.withLock {
            guard expiry != nil else { return }
            if ids.count == LiveSnapshot.capacity { rows.removeValue(forKey: ids.removeFirst()) }
            rows[row.id] = row
            ids.append(row.id)
        }
        return LiveSample(monitor: self, id: row.id)
    }

    fileprivate func update(_ id: UUID, _ apply: (inout LiveConnection) -> Void) {
        lock.withLock {
            guard rows[id] != nil else { return }
            apply(&rows[id]!)
        }
    }
}

struct LiveSample: Sendable {
    weak var monitor: LiveMonitor?
    let id: UUID
    func update(_ apply: (inout LiveConnection) -> Void) { monitor?.update(id, apply) }
    func received(_ bytes: Int) { update { $0.bytes += Int64(bytes) } }
}
#endif
