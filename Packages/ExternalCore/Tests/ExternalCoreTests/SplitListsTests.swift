// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import ExternalCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class SplitListsTests: XCTestCase {
    func testCoveringRowsKeepScopeFamilyAndFirstOriginalIndex() throws {
        let app = RuleApplication(name: "Chat", identifier: "org.example.chat")
        let scoped = RuleRouting(.vpn, application: app)
        let rows: [ExternalSavedRule] = [
            .init(kind: .domainSuffix, target: "example.org", enabled: false),
            .init(kind: .domainSuffix, target: "example.org", routing: scoped),
            .init(kind: .domain, target: "a.example.org"),
            .init(kind: .domain, target: "a.example.org", routing: scoped),
            .init(kind: .domainSuffix, target: "a.example.org"),
            .init(kind: .domain, target: "notexample.org", routing: scoped),
            .init(target: "8.8.0.0/16", routing: scoped),
            .init(target: "8.8.8.0/24"),
            .init(target: "8.8.8.8/32", routing: scoped),
            .init(target: "8.8.8.8/32"),
            .init(kind: .ipCIDR6, target: "2400::/64"),
            .init(kind: .ipCIDR6, target: "2400::1/128", routing: scoped),
            app.rule(UUID()),
            .init(kind: .region, target: "CN", routing: scoped),
            .init(kind: .region, target: "CN"),
            .init(kind: .region, target: "CN", enabled: false)
        ]
        let list = try SplitList(rules: rows).validated()
        let expected: [Int?] = [nil, nil, nil, 1, nil, nil, nil, nil, 6, 7, nil, 10, nil, 12, nil, nil]
        for length in 0...rows.count {
            XCTAssertEqual(list.coveringRows(first: length), Array(expected.prefix(length)))
        }
        XCTAssertFalse(rows[7].covers(rows[6]))
        XCTAssertFalse(rows[10].covers(rows[9]))
    }

    func testOnlyWhatCanRunIsAList() throws {
        let app = ExternalSavedRule(kind: .application, target: "Chat", applicationIdentifier: "org.example.chat")
        XCTAssertNoThrow(try SplitList(rules: [app, .init(kind: .domain, target: "example.org"), .init(kind: .ipCIDR, target: "192.0.2.0/24")]).validated())
        for rule in [ExternalSavedRule(kind: .application, target: "Chat"), .init(kind: .domainKeyword, target: "video"), .init(kind: .domainSuffix, target: "org"),
                     .init(kind: .domain, target: "Example.org"), .init(kind: .domain, target: "*.example.org"), .init(kind: .ipCIDR, target: "192.0.2.1"),
                     .init(kind: .ipCIDR, target: "::1", enabled: false), .init(kind: .application, target: "Chat", applicationIdentifier: "bad id")] {
            XCTAssertThrowsError(try SplitList(rules: [rule]).validated(), rule.target)
        }
        XCTAssertThrowsError(try SplitList(rules: [app, app]).validated())
        XCTAssertThrowsError(try SplitList(rules: (0...SplitList.maximumRules).map { _ in .init(kind: .domain, target: "example.org") }).validated())
        let id = UUID()
        XCTAssertThrowsError(try SplitLists(except: .init(id: id), only: .init(id: id)).validated())
    }

    func testTheDocumentHoldsOnlyTheLists() throws {
        let lists = SplitLists(revision: UUID(), except: .init(rules: [.init(kind: .domain, target: "private.example")]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(lists)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["format", "revision", "except", "only"])
        XCTAssertEqual(Set(try XCTUnwrap(json["except"] as? [String: Any]).keys), ["id", "rules"])
        XCTAssertFalse(String(reflecting: lists).contains("private")); XCTAssertEqual(Mirror(reflecting: lists).children.count, 0)
    }
}

// Stateless async XCTest fixture. Each test owns its temporary directory and actors.
final class SplitListStoreTests: XCTestCase, @unchecked Sendable {
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("split-lists-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
    private func folder(_ root: URL) -> URL { root.appendingPathComponent("store", isDirectory: true) }
    private func file(_ root: URL) -> URL { root.appendingPathComponent("store/lists.json") }
    private func sample(_ target: String = "example.org") -> SplitLists { .init(except: .init(rules: [.init(kind: .domain, target: target)])) }
    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url); XCTAssertEqual(chmod(url.path, 0o600), 0)
    }
    private func fails(_ expected: ExternalProfileError? = nil, _ line: UInt = #line, _ work: () async throws -> Void) async {
        do { try await work(); XCTFail("accepted", line: line) }
        catch { if let expected { XCTAssertEqual(error as? ExternalProfileError, expected, line: line) } }
    }

    func testRoundTripWithANewRevisionEachTime() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SplitListStore(directory: folder(root))
        let empty = try await store.load(), same = try await store.load()
        XCTAssertNil(empty.revision); XCTAssertEqual(empty, same) // Nothing was written, and asking again gives the same.
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
        let first = try await store.save(sample(), expectedRevision: nil)
        var next = first; next.only.rules = [.init(kind: .ipCIDR, target: "192.0.2.7/32", enabled: false)]
        let second = try await store.save(next, expectedRevision: first.revision), loaded = try await store.load()
        XCTAssertNotEqual(first.revision, second.revision); XCTAssertEqual(loaded, second); XCTAssertEqual(loaded.except, first.except)
        XCTAssertEqual(loaded.saved(.only)?.enabledRules, []); XCTAssertEqual(loaded.saved(.except)?.revision, second.revision)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file(root).path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder(root).path)), ["lists.json", "profiles.lock"])
    }

    func testAnOlderCopyCannotOverwriteANewerOne() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let a = SplitListStore(directory: folder(root)), b = SplitListStore(directory: folder(root))
        let first = try await a.save(sample(), expectedRevision: nil)
        let latest = try await b.save(sample("newer.example"), expectedRevision: first.revision)
        await fails(.staleRevision) { _ = try await a.save(first, expectedRevision: first.revision) }
        await fails(.staleRevision) { _ = try await a.save(first, expectedRevision: nil) }
        let now = try await a.load(); XCTAssertEqual(now, latest)
    }

    func testABrokenOrForeignFileIsNeverResetOrOverwritten() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SplitListStore(directory: folder(root)), first = try await store.save(sample(), expectedRevision: nil)
        let good = try Data(contentsOf: file(root))
        let later = Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: SplitLists.schema, with: "split-lists-v9").utf8)
        for (data, reason) in [(Data("{not JSON".utf8), ExternalProfileError.invalidDocument), (later, .unsupportedVersion),
                               (Data(repeating: 65, count: PrivateFolder.maximumBytes + 1), .unsafeStorage)] {
            try write(data, to: file(root))
            await fails(reason) { _ = try await store.load() }
            await fails(reason) { _ = try await store.save(first, expectedRevision: first.revision) }
            XCTAssertEqual(try Data(contentsOf: file(root)), data)
        }
    }

    func testOnlyAPlainFileOfThisUserIsRead() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SplitListStore(directory: folder(root)); _ = try await store.load()
        let outside = root.appendingPathComponent("outside"); try write(Data("untouched".utf8), to: outside)
        XCTAssertEqual(symlink(outside.path, file(root).path), 0)
        await fails(.unsafeStorage) { _ = try await store.load() }
        await fails { _ = try await store.save(self.sample(), expectedRevision: nil) }
        XCTAssertEqual(try Data(contentsOf: outside), Data("untouched".utf8))
        try FileManager.default.removeItem(at: file(root))
        XCTAssertEqual(mkfifo(file(root).path, 0o600), 0) // Must not wait for a writer.
        await fails(.unsafeStorage) { _ = try await store.load() }
        try FileManager.default.removeItem(at: file(root))
        _ = try await store.save(sample(), expectedRevision: nil)
        let alias = root.appendingPathComponent("alias.json"); XCTAssertEqual(link(file(root).path, alias.path), 0)
        await fails(.unsafeStorage) { _ = try await store.load() }
        try FileManager.default.removeItem(at: alias); XCTAssertEqual(chmod(file(root).path, 0o644), 0)
        await fails(.unsafeStorage) { _ = try await store.load() }
        let link = root.appendingPathComponent("link"); XCTAssertEqual(symlink(folder(root).path, link.path), 0)
        await fails { _ = try await SplitListStore(directory: link).load() }
    }

    func testAnotherProgramWithTheLockIsRespected() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let store = SplitListStore(directory: folder(root)); _ = try await store.load()
        let path = folder(root).appendingPathComponent("profiles.lock").path, fd = open(path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0); defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        await fails(.busy) { _ = try await store.save(self.sample(), expectedRevision: nil) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path))
        XCTAssertEqual(flock(fd, LOCK_UN), 0)
        _ = try await store.save(sample(), expectedRevision: nil)
        var opened = stat(), named = stat(); XCTAssertEqual(fstat(fd, &opened), 0); XCTAssertEqual(lstat(path, &named), 0)
        XCTAssertEqual(opened.st_ino, named.st_ino) // Never removed.
    }

    // MARK: From the versions before 3.0

    private struct Old { let id = UUID(); var rules: [(String?, String, Bool)]; var selected = false }
    private func old(_ format: String, _ lists: [Old], connection: UUID? = nil) throws -> Data {
        let profiles = lists.map { list in
            ["id": list.id.uuidString, "name": "x", "rules": list.rules.map { kind, target, enabled in
                var rule: [String: Any] = ["id": UUID().uuidString, "target": target, "enabled": enabled]
                rule["kind"] = kind
                if kind == "APPLICATION", target != "Unbound" { rule["applicationIdentifier"] = "org.example." + target }
                return rule
            }] as [String: Any]
        }
        var document: [String: Any] = ["format": format, "revision": UUID().uuidString, "profiles": profiles]
        document["selectedID"] = lists.first(where: \.selected)?.id.uuidString
        document["connection"] = connection?.uuidString
        return try JSONSerialization.data(withJSONObject: document)
    }

    func testTheListInUseKeepsItsSwitchesAndTheOthersArriveOff() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let drafts = root.appendingPathComponent("drafts", isDirectory: true), work = UUID(), home = UUID()
        _ = try await SplitListStore(directory: folder(root)).load()
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let spare = Old(rules: [("DOMAIN", "spare.example", true), ("DOMAIN", "used.example", true)])
        let used = Old(rules: [("APPLICATION", "Chat", true), ("DOMAIN-SUFFIX", "used.example", true), (nil, "192.0.2.9/32", false), ("DOMAIN-KEYWORD", "video", true),
                               ("APPLICATION", "Unbound", true)], selected: true)
        try write(old("external-profiles-v2", [spare, used]), to: folder(root).appendingPathComponent("profiles.json"))
        let apps = Old(rules: [("APPLICATION", "Mail", true)], selected: true), sites = Old(rules: [("DOMAIN", "intranet.example", true)], selected: true)
        let around = Old(rules: [("IP-CIDR", "10.0.0.0/8", true)], selected: true)
        try write(old("wireguard-applications-drafts-v1", [apps], connection: work), to: drafts.appendingPathComponent("applications-\(work.uuidString).json"))
        try write(old("wireguard-include-drafts-v1", [sites], connection: work), to: drafts.appendingPathComponent("include-\(work.uuidString).json"))
        try write(old("wireguard-bypass-drafts-v1", [around], connection: home), to: drafts.appendingPathComponent("bypass-\(home.uuidString).json"))
        let before = try Data(contentsOf: folder(root).appendingPathComponent("profiles.json"))

        func merged(_ current: EarlierLists.Current) throws -> SplitLists {
            try XCTUnwrap(EarlierLists(external: folder(root), connections: drafts, current: current).merged())
        }
        func on(_ list: SplitList) -> [String] { list.enabledRules.map(\.target) }
        let next = try merged(.external)
        XCTAssertEqual(next.except.id, used.id) // The component choices are found again.
        XCTAssertEqual(next.except.rules.map(\.target), ["Chat", "used.example", "192.0.2.9/32", "spare.example", "10.0.0.0/8"])
        XCTAssertEqual(on(next.except), ["Chat", "used.example"]); XCTAssertEqual(next.except.rules[1].kind, .domain)
        XCTAssertEqual(on(next.only), []); XCTAssertEqual(Set(next.only.rules.map(\.target)), ["Mail", "intranet.example"])
        let managed = try merged(.connection(work, .applications))
        XCTAssertEqual(on(managed.only), ["Mail"]); XCTAssertEqual(managed.only.rules.count, 2); XCTAssertEqual(on(managed.except), [])
        XCTAssertEqual(on(try merged(.connection(home, .bypass)).except), ["10.0.0.0/8"])

        // Once, and the old files stay as they are.
        let earlier = EarlierLists(external: folder(root), connections: drafts, current: .external)
        let store = SplitListStore(directory: folder(root), earlier: earlier), first = try await store.load()
        XCTAssertNotNil(first.revision); XCTAssertEqual(on(first.except), ["Chat", "used.example"])
        XCTAssertEqual(try Data(contentsOf: folder(root).appendingPathComponent("profiles.json")), before)
        var emptied = first; emptied.except.rules = []; emptied.only.rules = []
        _ = try await store.save(emptied, expectedRevision: first.revision)
        let again = try await SplitListStore(directory: folder(root), earlier: earlier).load()
        XCTAssertEqual(again.except.rules, [])
        try EarlierLists.remove(work, from: drafts)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drafts.path).filter { $0.hasSuffix(".json") }, ["bypass-\(home.uuidString).json"])
    }

    func testEarlierListsThatCannotBeReadAreNotTakenForNone() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let drafts = root.appendingPathComponent("drafts", isDirectory: true)
        let store = SplitListStore(directory: folder(root), earlier: .init(external: folder(root), connections: drafts, current: .external))
        let none = try await store.load(); XCTAssertNil(none.revision) // A new user.
        XCTAssertFalse(FileManager.default.fileExists(atPath: drafts.path)) // And nothing is made by looking.
        let profiles = folder(root).appendingPathComponent("profiles.json")
        for (data, reason) in [(Data("broken".utf8), ExternalProfileError.invalidDocument), (try old("external-profiles-v3", []), .unsupportedVersion)] {
            try write(data, to: profiles)
            await fails(reason) { _ = try await store.load() }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file(root).path)); XCTAssertEqual(try Data(contentsOf: profiles), data)
        }
        try FileManager.default.removeItem(at: profiles)
        // A list that was copied to the name of another connection.
        try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try write(old("wireguard-include-drafts-v1", [], connection: UUID()), to: drafts.appendingPathComponent("include-\(UUID().uuidString).json"))
        await fails(.invalidDocument) { _ = try await store.load() }
    }
}

extension SplitListStoreTests {
    func testPrototypeLocksSurviveRestartAndNeverDowngradeInProduction() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SplitListStore(prototypeDirectory: folder(root))
        let normal = SplitListStore(directory: folder(root))
        let row = ExternalSavedRule(target: "203.0.113.7/32")
        var doc = SplitLists(only: .init(rules: [row]))
        try doc.only.setLocked(true, ruleID: row.id, way: .only)
        doc.only.rules[0].routing = .init(.direct)
        doc.only.rules[0].enabled = false
        let requested = doc
        await fails(.unsupportedVersion) { _ = try await normal.save(requested, expectedRevision: nil) }
        let first = try await store.save(doc, expectedRevision: nil)
        XCTAssertEqual(first.format, SplitLists.guardedSchema)
        await fails(.unsupportedVersion) { _ = try await normal.load() }
        let reloaded = try await SplitListStore(prototypeDirectory: folder(root)).load()
        XCTAssertEqual(reloaded, first)
        XCTAssertTrue(reloaded.only.isLocked(row.id))
        var copy = reloaded.only.duplicate()
        XCTAssertNotEqual(copy.id, first.only.id)
        XCTAssertTrue(try copy.validated().isLocked(row.id))
        copy.rules.removeAll()
        copy.rules.append(row)
        XCTAssertFalse(copy.isLocked(row.id))
        XCTAssertTrue(reloaded.only.isLocked(row.id))
        doc = reloaded
        try doc.only.setLocked(false, ruleID: row.id, way: .only)
        let unlocked = try await store.save(doc, expectedRevision: first.revision)
        XCTAssertEqual(unlocked.format, SplitLists.orderedSchema)
        let ordinary = try await normal.load()
        XCTAssertEqual(ordinary, unlocked)
    }
}

extension SplitListStoreTests {
    func testCandidateNeverOverwritesOrdinaryLists() async throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let normal = SplitListStore(directory: folder(root))
        let first = try await normal.save(sample(), expectedRevision: nil)
        let original = try Data(contentsOf: file(root))
        let trial = SplitListStore(prototypeDirectory: folder(root), candidateCopy: true)
        var doc = try await trial.load()
        XCTAssertEqual(doc, first)
        let row = ExternalSavedRule(target: "203.0.113.9/32", routing: .init(.vpn))
        doc.except.rules.append(row)
        try doc.except.setLocked(true, ruleID: row.id, way: .except)
        let next = try await trial.save(doc, expectedRevision: first.revision)
        XCTAssertEqual(try Data(contentsOf: file(root)), original)
        let copy = try await trial.load()
        XCTAssertEqual(next, copy)
        let old = try await normal.load()
        XCTAssertEqual(old, first)
    }
}
