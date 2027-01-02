// SPDX-License-Identifier: MIT
#if os(macOS)
import Combine
import Foundation
import ExternalCore

/// Both lists on the screen. Every action of the user is saved at once; when that does not
/// work, the screen goes back to what is on disk (ADR-EX-UI-05).
@MainActor
final class SplitListModel: ObservableObject {
    /// Nil until they were read.
    @Published private(set) var lists: SplitLists? {
        // An edit is visible before its revision changes on disk. Rollbacks and reloads
        // also replace the document, even when the list identifier stays the same.
        didSet { coverage = nil }
    }
    private var coverage: (list: UUID, rows: [Int?])?
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    /// Something new is on disk.
    var onSaved: (() -> Void)?
    var autoLock: () -> Bool = { false }
    var approve: ((SplitLists, SplitLists) -> Bool)?
    private let store: SplitListStore?
    private var saved: SplitLists?
    private struct Change {
        let source: SplitSource
        let way: SplitWay
        let before: SplitList
        let after: SplitList
    }
    private var lastChange: Change?

    func currentList(_ way: SplitWay, source: SplitSource) -> SplitList? {
        guard let lists else { return nil }
        return lists.selected(source.rawValue, way)?.list ?? lists[way]
    }

    func coveringRow(for id: UUID, at position: Int? = nil, way: SplitWay, source: SplitSource) -> Int? {
        guard let list = currentList(way, source: source) else { return nil }
        let index: Int
        if let position, list.rules.indices.contains(position), list.rules[position].id == id {
            index = position
        } else if let found = list.rules.firstIndex(where: { $0.id == id }) {
            index = found
        } else { return nil }
        if let coverage, coverage.list == list.id, coverage.rows.indices.contains(index) {
            return coverage.rows[index]
        }
        // The first screen doesn't need the whole table. Double the prefix while
        // scrolling, or jump straight to a distant search result.
        let rows = list.coveringRows(first: max(16, 2 * (index + 1)))
        coverage = (list.id, rows)
        return rows[index]
    }

    func canUndo(_ way: SplitWay, source: SplitSource) -> Bool {
        guard let change = lastChange, change.source == source, change.way == way else { return false }
        return currentList(way, source: source) == change.after
    }

    func undo(_ way: SplitWay, source: SplitSource) throws {
        guard let change = lastChange, canUndo(way, source: source) else { throw ExternalProfileError.staleRevision }
        try editPlan(way, source: source) { $0 = change.before }
        lastChange = nil
    }

    init(store: SplitListStore?) {
        self.store = store
        reload()
    }

    func rules(_ way: SplitWay, source: SplitSource = .app) -> [ExternalSavedRule] {
        guard let lists else { return [] }
        return (lists.selected(source.rawValue, way)?.list ?? lists[way]).rules
    }
    func dismiss() { if lists != nil { failure = nil } }

    func reload() {
        guard !busy else { return }
        guard let store else { failure = ExternalProfileError.unsafeStorage.message; return }
        lastChange = nil
        busy = true; failure = nil
        Task {
            do { let value = try await store.load(); saved = value; lists = value }
            catch { failure = Self.message(error) }
            busy = false
        }
    }

    /// One complete action. Nothing changes when `body` throws or the result is no valid list.
    func edit(_ way: SplitWay, source: SplitSource = .app, _ body: (inout [ExternalSavedRule]) throws -> Void) throws {
        try editPlan(way, source: source) { list in
            let existing = Set(list.rules.map { $0.id })
            try body(&list.rules)
            if source == .app, autoLock() {
                for row in list.rules where !existing.contains(row.id) && row.guardCandidate && row.policy(way) == .vpn {
                    try list.setLocked(true, ruleID: row.id, way: way)
                }
            }
        }
    }

    func editPlan(_ way: SplitWay, source: SplitSource, _ body: (inout SplitList) throws -> Void) throws {
        let before = currentList(way, source: source)
        try update { next in
            if let chosen = next.selected(source.rawValue, way), var library = next.library,
               let index = library.plans.firstIndex(where: { $0.id == chosen.id }) {
                try body(&library.plans[index].list)
                next.library = library
            } else { try body(&next[way]) }
        }
        if let before, let after = currentList(way, source: source), before != after {
            lastChange = Change(source: source, way: way, before: before, after: after)
        }
    }
    func update(_ body: (inout SplitLists) throws -> Void) throws {
        guard var next = lists else { throw ExternalProfileError.readFailed }
        try body(&next)
        next = try next.validated()
        guard let previous = lists, next != previous else { return }
        guard approve?(previous, next) != false else { return }
        guard previous == lists else { throw ExternalProfileError.staleRevision }
        lastChange = nil
        lists = next; failure = nil
        save()
    }

    private func save() {
        guard !busy, let store else { return } // The save that is under way goes on with it.
        busy = true
        Task {
            var changed = false
            while let next = lists, let before = saved, next != before {
                do {
                    let value = try await store.save(next, expectedRevision: before.revision)
                    saved = value; lists?.revision = value.revision; changed = true
                } catch {
                    lastChange = nil
                    failure = Self.message(error)
                    if let now = try? await store.load() { saved = now }
                    lists = saved
                    break
                }
            }
            busy = false
            if changed { onSaved?() }
        }
    }

    /// What is on the screen, once it is certain that the disk says the same.
    func confirmed() async throws -> SplitLists {
        guard let store, !busy, let now = lists, now == saved, try await store.load() == now, !busy, lists == now else {
            throw ExternalProfileError.staleRevision
        }
        return now
    }
    func confirmed(_ way: SplitWay, source: SplitSource = .app) async throws -> SavedSplitList {
        guard let list = try await confirmed().projected(source.rawValue).saved(way) else { throw ExternalProfileError.staleRevision }
        return list
    }
    private static func message(_ error: any Error) -> String { (error as? ExternalProfileError ?? .readFailed).message }
}
#endif
