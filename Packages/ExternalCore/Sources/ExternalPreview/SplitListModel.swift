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
    @Published private(set) var lists: SplitLists?
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    /// Something new is on disk.
    var onSaved: (() -> Void)?
    private let store: SplitListStore?
    private var saved: SplitLists?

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
        busy = true; failure = nil
        Task {
            do { let value = try await store.load(); saved = value; lists = value }
            catch { failure = Self.message(error) }
            busy = false
        }
    }

    /// One complete action. Nothing changes when `body` throws or the result is no valid list.
    func edit(_ way: SplitWay, source: SplitSource = .app, _ body: (inout [ExternalSavedRule]) throws -> Void) throws {
        try update { next in
            if let chosen = next.selected(source.rawValue, way), var library = next.library,
               let index = library.plans.firstIndex(where: { $0.id == chosen.id }) {
                try body(&library.plans[index].list.rules)
                next.library = library
            } else { try body(&next[way].rules) }
        }
    }
    func update(_ body: (inout SplitLists) throws -> Void) throws {
        guard var next = lists else { throw ExternalProfileError.readFailed }
        try body(&next)
        next = try next.validated()
        guard next != lists else { return }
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
