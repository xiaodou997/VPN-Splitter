// SPDX-License-Identifier: MIT
import Foundation
import PolicyCore

/// What a list means (ADR-EX-UI-05).
public enum SplitWay: String, Codable, CaseIterable, Sendable {
    /// Everything uses the VPN except what the list names.
    case except
    /// Only what the list names uses the VPN.
    case only
}

/// One ordered plan. Entries without an explicit action inherit the old exception action.
public struct SplitList: Codable, Equatable, Sendable {
    public static let maximumRules = 256
    /// The chosen components of the applications are remembered under it.
    public let id: UUID
    public var rules: [ExternalSavedRule] {
        didSet {
            guard protection != nil else { return }
            protection?.retainRules(in: rules)
            if protection?.locked.isEmpty == true { protection = nil }
        }
    }
    private var protection: DisconnectProtection?
    var hasLocks: Bool { protection != nil }
    public func isLocked(_ id: UUID) -> Bool { protection?.locked.contains(id) == true }

    public mutating func setLocked(_ value: Bool, ruleID: UUID, way: SplitWay) throws {
        var choice = protection ?? DisconnectProtection(planID: id)
        try choice.setLocked(value, ruleID: ruleID, in: self, way: way)
        protection = choice.locked.isEmpty ? nil : choice
    }

    public func duplicate() -> Self {
        var result = Self(rules: rules)
        result.protection = protection?.copied(to: result.id)
        return result
    }
    public init(id: UUID = UUID(), rules: [ExternalSavedRule] = []) { self.id = id; self.rules = rules }

    public var enabledRules: [ExternalSavedRule] { rules.filter(\.enabled) }

    /// Only what a list can really carry out: an application with an identity, one website, a
    /// website with everything below it, IPv4, or a country.
    static func accepts(_ rule: ExternalSavedRule) -> Bool {
        switch rule.kind {
        case .application: rule.applicationIdentifier != nil
        case .domain, .ipCIDR, .ipCIDR6, .region, .geoSite: true
        case .domainSuffix: isName(rule.target)
        case .domainKeyword: false
        }
    }
    /// At least two parts, and not what a wrong address looks like.
    static func isName(_ text: String) -> Bool {
        text.contains(".") && text.split(separator: ".").last?.contains(where: \.isLetter) == true
    }
    public func validated() throws -> Self {
        guard rules.count <= Self.maximumRules else { throw ExternalProfileError.limitExceeded }
        guard Set(rules.map(\.id)).count == rules.count else { throw ExternalProfileError.invalidDocument }
        if let protection {
            guard protection.planID == id, !protection.locked.isEmpty,
                  protection.locked.isSubset(of: Set(rules.map { $0.id })) else {
                throw ExternalProfileError.invalidDocument
            }
        }
        for rule in rules {
            guard Self.accepts(rule), try rule.validated() == rule else { throw ExternalProfileError.invalidRules }
        }
        return self
    }
}

/// One list as it is on disk. `revision` changes with every save.
public struct SavedSplitList: Equatable, Sendable {
    public let way: SplitWay
    public let revision: UUID
    public let list: SplitList
    public init(way: SplitWay, revision: UUID, list: SplitList) { self.way = way; self.revision = revision; self.list = list }
    public var enabledRules: [ExternalSavedRule] { list.enabledRules }
}

/// Both lists, shared by every VPN. Never a gateway, a key or anything about a running session.
public struct SplitLists: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public struct Plan: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID { list.id }
        public let name: String
        public let way: SplitWay
        public var list: SplitList
        public init(_ name: String, way: SplitWay, list: SplitList) { self.name = name; self.way = way; self.list = list }
    }
    public struct Library: Codable, Equatable, Sendable {
        public var plans: [Plan] = []
        public var choices: [String: UUID] = [:]
        public init() {}
    }
    public var library: Library?
    public static let schema = "split-lists-v1"
    static let guardedSchema = "split-lists-v3"
    public static let orderedSchema = "split-lists-v2"
    public let format: String
    public var revision: UUID?
    public var except: SplitList
    public var only: SplitList
    public init(revision: UUID? = nil, except: SplitList = .init(), only: SplitList = .init(), library: Library? = nil) {
        self.library = library
        if except.hasLocks || only.hasLocks || library?.plans.contains(where: { $0.list.hasLocks }) == true {
            format = Self.guardedSchema
        } else {
            format = library != nil || (except.rules + only.rules).contains { $0.routing != nil || $0.kind == .geoSite } ? Self.orderedSchema : Self.schema
        }
        self.revision = revision; self.except = except; self.only = only
    }
    public subscript(way: SplitWay) -> SplitList {
        get { way == .except ? except : only }
        set { if way == .except { except = newValue } else { only = newValue } }
    }
    public func saved(_ way: SplitWay) -> SavedSplitList? { revision.map { .init(way: way, revision: $0, list: self[way]) } }
    public func validated() throws -> Self {
        guard format == Self.schema || format == Self.orderedSchema || format == Self.guardedSchema else { throw ExternalProfileError.unsupportedVersion }
        guard except.id != only.id else { throw ExternalProfileError.invalidDocument }
        if let library {
            var ids: Set<UUID> = [except.id, only.id]
            var names = Set<String>()
            guard library.plans.count <= 16 else { throw ExternalProfileError.limitExceeded }
            for item in library.plans {
                guard ids.insert(item.id).inserted, names.insert(item.name.lowercased()).inserted,
                      (1...32).contains(item.name.count), item.name == item.name.trimmingCharacters(in: .whitespacesAndNewlines),
                      item.name.rangeOfCharacter(from: .controlCharacters) == nil else { throw ExternalProfileError.invalidName }
                _ = try item.list.validated()
            }
            for (key, id) in library.choices {
                guard let item = library.plans.first(where: { $0.id == id }),
                      ["app", "openVPN", "wireGuard"].contains(where: { key == $0 + "." + item.way.rawValue }),
                      key != "app.only" else { throw ExternalProfileError.invalidDocument }
            }
        }
        return try .init(revision: revision, except: except.validated(), only: only.validated(), library: library)
    }
    public func selected(_ source: String, _ way: SplitWay) -> Plan? {
        guard let library, let id = library.choices[source + "." + way.rawValue] else { return nil }
        return library.plans.first { $0.id == id && $0.way == way }
    }
    public func projected(_ source: String) -> Self {
        .init(revision: revision, except: selected(source, .except)?.list ?? except, only: selected(source, .only)?.list ?? only)
    }
    public var description: String { "SplitLists(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// The document of both lists, and the only place that writes it.
public actor SplitListStore {
    public nonisolated let directory: URL
    private let folder: PrivateFolder
    private let earlier: EarlierLists?
    private let allowGuardPrototype: Bool
    private let candidateCopy: Bool
    private nonisolated var filename: String { candidateCopy ? "guard-lists.json" : Self.fileName }
    /// Before the first save. It stays the same, so that nothing looks like a change.
    private let empty = SplitLists()
    static let fileName = "lists.json"

    /// `earlier`: the lists of the versions before 3.0. They are read once and stay as they are.
    public init(directory: URL, earlier: EarlierLists? = nil) {
        candidateCopy = false
        allowGuardPrototype = false
        self.directory = directory; self.earlier = earlier
        folder = PrivateFolder(directory)
    }
    // Explicitly separate from all production callers until enforcement is available.
    public init(prototypeDirectory directory: URL, candidateCopy: Bool = false) {
        self.candidateCopy = candidateCopy
        allowGuardPrototype = true
        self.directory = directory
        earlier = nil
        folder = PrivateFolder(directory)
    }
    public func load() throws -> SplitLists {
        if let lists = try folder.locked(read) { return lists }
        guard let earlier, let first = try earlier.merged() else { return empty }
        return try save(first, expectedRevision: nil)
    }
    public func save(_ candidate: SplitLists, expectedRevision: UUID?) throws -> SplitLists {
        var next = try candidate.validated()
        guard allowGuardPrototype || next.format != SplitLists.guardedSchema else { throw ExternalProfileError.unsupportedVersion }
        return try folder.locked { files in
            let current = try read(files)
            guard current?.revision == expectedRevision else { throw ExternalProfileError.staleRevision }
            next.revision = UUID()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(next) else { throw ExternalProfileError.writeFailed }
            guard data.count <= PrivateFolder.maximumBytes else { throw ExternalProfileError.limitExceeded }
            try files.replace(filename, with: data) {
                // Other programs of the same user that ignore the lock are not kept out, only noticed.
                guard try read(files) == current else { throw ExternalProfileError.staleRevision }
            }
            guard (try? read(files)) == next else { throw ExternalProfileError.saveUncertain }
            return next
        }
    }
    private nonisolated func read(_ files: PrivateFolder.Open) throws -> SplitLists? {
        // A signed trial starts from the current list and saves only to its own copy.
        guard let data = try files.read(filename) ?? (candidateCopy ? files.read(Self.fileName) : nil) else { return nil }
        let lists: SplitLists
        do { lists = try JSONDecoder().decode(SplitLists.self, from: data) } catch { throw ExternalProfileError.invalidDocument }
        guard lists.revision != nil else { throw ExternalProfileError.invalidDocument }
        guard allowGuardPrototype || lists.format != SplitLists.guardedSchema else { throw ExternalProfileError.unsupportedVersion }
        let checked = try lists.validated()
        guard checked.format == lists.format else { throw ExternalProfileError.invalidDocument }
        return checked
    }
}

/// The lists of the versions before 3.0: up to 16 for an existing VPN, and three for each
/// connection from a file. Read once, never changed, so that an older version still finds them.
public struct EarlierLists: Sendable {
    public enum Use: String, CaseIterable, Sendable { case include, bypass, applications }
    /// What was in use: a list of an existing VPN, or one of a connection.
    public enum Current: Equatable, Sendable { case external, connection(UUID, Use) }
    let external: URL
    let connections: URL?
    let current: Current
    public init(external: URL, connections: URL?, current: Current) {
        self.external = external; self.connections = connections; self.current = current
    }

    private struct Document: Decodable {
        struct Profile: Decodable {
            struct Rule: Decodable { let id: UUID; let kind: String?, target: String, applicationIdentifier: String?, enabled: Bool }
            let id: UUID, rules: [Rule]
        }
        let format: String
        let connection: UUID?
        let profiles: [Profile]
        let selectedID: UUID?
    }

    /// Nil when there was none. What was in use keeps its switches; everything else arrives
    /// switched off, so that nothing starts to go another way by itself.
    func merged() throws -> SplitLists? {
        var except: [(Document.Profile, Bool)] = [], only: [(Document.Profile, Bool)] = []
        if let document = try Self.documents(external, { $0 == "profiles.json" }).first?.1 {
            guard ["external-profiles-v1", "external-profiles-v2"].contains(document.format) else { throw ExternalProfileError.unsupportedVersion }
            for profile in document.profiles { except.append((profile, profile.id == document.selectedID && current == .external)) }
        }
        if let connections {
            for use in Use.allCases {
                for (name, document) in try Self.documents(connections, { $0.hasPrefix(use.rawValue + "-") && $0.hasSuffix(".json") }) {
                    guard document.format == "wireguard-\(use.rawValue)-drafts-v1" else { throw ExternalProfileError.unsupportedVersion }
                    guard let id = document.connection, name == "\(use.rawValue)-\(id.uuidString).json" else { throw ExternalProfileError.invalidDocument }
                    for profile in document.profiles {
                        let used = current == .connection(id, use) && profile.id == document.selectedID
                        if use == .bypass { except.append((profile, used)) } else { only.append((profile, used)) }
                    }
                }
            }
        }
        guard !except.isEmpty || !only.isEmpty else { return nil }
        return try SplitLists(except: Self.list(except), only: Self.list(only)).validated()
    }

    private static func list(_ sources: [(profile: Document.Profile, used: Bool)]) -> SplitList {
        let sources = sources.filter(\.used) + sources.filter { !$0.used }
        var ids: Set<UUID> = [], targets: Set<[String]> = [], rules: [ExternalSavedRule] = []
        for (profile, used) in sources {
            for old in profile.rules where rules.count < SplitList.maximumRules {
                // A suffix rule only ever stood for the written name. A keyword, or a name of an
                // application without its identity, could never run.
                let kind: ExternalSavedRuleKind
                switch old.kind ?? "IP-CIDR" {
                case "IP-CIDR": kind = .ipCIDR
                case "DOMAIN", "DOMAIN-SUFFIX": kind = .domain
                case "APPLICATION" where old.applicationIdentifier != nil: kind = .application
                default: continue
                }
                guard let rule = try? ExternalSavedRule(id: ids.contains(old.id) ? UUID() : old.id, kind: kind, target: old.target,
                                                        applicationIdentifier: old.applicationIdentifier, enabled: used && old.enabled).validated(),
                      targets.insert([kind.rawValue, rule.applicationIdentifier ?? rule.target]).inserted else { continue }
                ids.insert(rule.id); rules.append(rule)
            }
        }
        // The component choices of the list in use go on with it.
        return .init(id: sources.first?.profile.id ?? UUID(), rules: rules)
    }

    private static func documents(_ directory: URL, _ wanted: (String) -> Bool) throws -> [(String, Document)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try PrivateFolder(directory).locked { files in
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) } catch { throw ExternalProfileError.readFailed }
            return try names.filter(wanted).sorted().compactMap { name in
                guard let data = try files.read(name) else { return nil }
                do { return (name, try JSONDecoder().decode(Document.self, from: data)) } catch { throw ExternalProfileError.invalidDocument }
            }
        }
    }
    /// With a connection that is removed, what earlier versions kept for it goes too.
    public static func remove(_ connection: UUID, from directory: URL) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try PrivateFolder(directory).locked { files in
            for use in Use.allCases { try files.remove("\(use.rawValue)-\(connection.uuidString).json") }
        }
    }
}
