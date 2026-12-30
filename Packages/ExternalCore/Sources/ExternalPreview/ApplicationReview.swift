// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import ExternalCore
import ExternalFlowWire

/// A local selection hint is never sent to the provider. Each start needs a
/// reviewed snapshot, fresh installation checks and an exact set of sources.
struct ApplicationReview: Sendable {
    struct Group: Identifiable, Equatable, Sendable {
        let id: UUID
        let title: String
        let owner: String
        let team: String?
        let candidates: [ApplicationComponent]
        let excluded: Int
        var builds: [ApplicationFamily.Build] = []
        var versions: [String] { ApplicationFamily.Build.labels(builds) }
        var chosen: Set<ApplicationComponent>
        var delivery: ApplicationFlowPlan.Delivery = .direct

        var selected: [ApplicationComponent] { candidates.filter(chosen.contains) }

        func matching(_ term: String) -> [ApplicationComponent] {
            candidates.filter { $0.matches(term) || ($0.kind == "main" && title.localizedCaseInsensitiveContains(term)) }
        }

        var remembered: Preference {
            .init(rule: id, owner: owner, team: team, components: Set(chosen.map(Key.init)), delivery: delivery)
        }

        mutating func recall(_ preference: Preference) {
            guard preference.rule == id, preference.owner == owner else { return }
            chosen = []
            delivery = .system
            guard team == preference.team, let delivery = preference.delivery else { return }
            let wantsMain = preference.components.contains { $0.kind == "main" && $0.identifier == owner }
            let matches = candidates.filter { item in
                (wantsMain && item.kind == "main" && item.identifier == owner) || preference.components.contains(Key(item))
            }
            let saved = preference.components.filter { $0.kind != "main" }
            guard Set(matches.filter { $0.kind != "main" }.map(Key.init)) == saved,
                  !wantsMain || matches.contains(where: { $0.kind == "main" }) else { return }
            self.delivery = delivery
            chosen = Set(matches)
        }
    }

    struct Key: Codable, Hashable, Sendable {
        let identifier: String
        let name: String
        let kind: String
        init(_ component: ApplicationComponent) {
            identifier = component.identifier
            name = component.name
            kind = component.kind
        }
    }

    struct Preference: Codable, Sendable {
        let rule: UUID
        let owner: String
        let team: String?
        let components: Set<Key>
        var delivery: ApplicationFlowPlan.Delivery?
    }

    let selection: ApplicationSelection
    var groups: [Group]
    /// An opt-in alone must not make an observation-only application list executable.
    private var hasTargets: Bool { !selection.order.isEmpty || !selection.regions.isEmpty || !selection.destinations.isEmpty }
    var complete: Bool { (!groups.isEmpty || hasTargets) && groups.allSatisfy { !$0.chosen.isEmpty } }
    var directCount: Int { groups.filter { $0.delivery == .direct }.count }
    var canExchange: Bool { directCount > 0 && directCount < groups.count }
    var ready: Bool { complete && (directCount > 0 || hasTargets) }

    mutating func exchangeGroups() {
        guard canExchange else { return }
        for i in groups.indices {
            groups[i].delivery = groups[i].delivery == .direct ? .system : .direct
        }
    }
    var total: Int { groups.reduce(0) { $0 + $1.chosen.count } }
    private var preferenceKey: String { "applicationComponents.v2." + selection.list.uuidString }

    init(selection: ApplicationSelection, installed: [ExternalInstalledApplication], defaults: UserDefaults? = nil) throws {
        self.selection = selection
        let audit = ApplicationAudit(list: selection.sourceList, installed: installed, defaults: defaults)
        try audit.requireValid()
        groups = try selection.rules.map { rule in
            guard let id = rule.applicationIdentifier, let family = audit.families[id] else {
                throw ApplicationSplitFailure.missing
            }
            let components = family.components
            return Group(id: rule.id, title: rule.target, owner: id, team: family.first.team, candidates: components,
                         excluded: family.builds.reduce(0) { $0 + $1.excluded }, builds: family.metadata,
                         chosen: Set(components.filter(\.suggested)))
        }
    }

    // V4 only had explicit direct selections. Don't let it read a system
    // assignment as a direct grant on downgrade.
    private func preferences(in defaults: UserDefaults) throws -> [Preference] {
        let legacy = defaults.object(forKey: preferenceKey) == nil
        let key = legacy ? "applicationComponents.v1." + selection.list.uuidString : preferenceKey
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data, data.count <= 4 * 1024 * 1024,
              var values = try? JSONDecoder().decode([Preference].self, from: data),
              values.count <= 64, Set(values.map(\.rule)).count == values.count else {
            throw ApplicationSplitFailure.changed
        }
        if legacy {
            for i in values.indices { values[i].delivery = .direct }
        }
        return values
    }

    mutating func restore(from defaults: UserDefaults) throws {
        let preferences = try preferences(in: defaults)
        for index in groups.indices {
            if let saved = preferences.first(where: { $0.rule == groups[index].id }) {
                groups[index].recall(saved)
            }
        }
    }

    /// The choice a start uses when nobody reviews it: what the user saved, as far as this
    /// version of the application still has it, and otherwise the suggestion. Another
    /// signer is another program and never inherits a choice.
    mutating func settle(from defaults: UserDefaults) throws {
        let preferences = try preferences(in: defaults)
        for index in groups.indices {
            let group = groups[index]
            guard let saved = preferences.first(where: { $0.rule == group.id }) else { continue }
            guard saved.owner == group.owner else { continue } // The user replaced this row with another application.
            guard saved.team == group.team else { throw ApplicationSplitFailure.signer }
            groups[index].recall(saved)
            guard groups[index].chosen.isEmpty else { continue }
            groups[index].chosen = group.chosen.union(group.candidates.filter { saved.components.contains(Key($0)) })
            groups[index].delivery = saved.delivery ?? .direct
        }
    }

    func remember(in defaults: UserDefaults) throws {
        guard ready else { throw ApplicationSplitFailure.unsupported }
        let previous = try preferences(in: defaults)
        let keep = previous.filter { pref in !groups.contains { $0.id == pref.rule } }
        let hints = groups.map(\.remembered) + keep.prefix(max(0, 64 - groups.count))
        let data = try JSONEncoder().encode(hints)
        guard data.count <= 4 * 1024 * 1024 else { throw ApplicationSplitFailure.capacity }
        defaults.set(data, forKey: preferenceKey)
    }

    // Shared scope validation returns no installable action or interface.
    func checkScope() throws {
        guard complete, groups.map(\.id) == selection.rules.map(\.id),
              groups.map(\.owner) == selection.rules.compactMap(\.applicationIdentifier) else {
            throw ApplicationSplitFailure.unsupported
        }
        guard total <= 256, groups.allSatisfy({ $0.chosen.count <= 64 }) else {
            throw ApplicationSplitFailure.capacity
        }
        // Shared code cannot be distinguished at runtime even if only one
        // of the two owners has that component checked.
        var seen = Set<ApplicationFlowPlan.Source>()
        var shared = Set<ApplicationFlowPlan.Source>()
        for candidate in groups.flatMap(\.candidates) {
            let source = ApplicationFlowPlan.Source(identifier: candidate.identifier, code: candidate.code)
            if !seen.insert(source).inserted { shared.insert(source) }
        }
        let owners = Set(groups.map(\.owner))
        for group in groups {
            guard group.chosen.isSubset(of: Set(group.candidates)) else { throw ApplicationSplitFailure.changed }
            for item in group.selected {
                guard item.code.count == 20, !item.identifier.isEmpty,
                      item.identifier == group.owner || !owners.contains(item.identifier),
                      !item.identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter"),
                      !shared.contains(.init(identifier: item.identifier, code: item.code)) else {
                    throw ApplicationSplitFailure.bindings
                }
            }
        }
    }

    func plan(interfaceIndex: UInt32, ipv6Tunnel: UInt32? = nil) throws -> ApplicationFlowPlan {
        guard ready else { throw ApplicationSplitFailure.unsupported }
        guard selection.order.isEmpty || groups.allSatisfy({ $0.delivery == .direct }) else {
            throw ApplicationSplitFailure.orderConflict
        }
        try checkScope()
        let applications = groups.map { group -> ApplicationFlowPlan.Identity in
            let sources = group.selected.map {
                ApplicationFlowPlan.Source(identifier: $0.identifier, code: $0.code)
            }
            return .init(identifier: group.owner, sources: sources, delivery: group.delivery)
        }
        guard selection.dual == (ipv6Tunnel != nil) else { throw ApplicationSplitFailure.ipv6Unavailable }
        let order = selection.order.isEmpty ? nil : try OrderedRules.encode(selection.order, way: selection.way, owners: applications.map(\.identifier))
        let plan = ApplicationFlowPlan(applications: applications, regions: selection.regions.map(\.target),
                                       interfaceIndex: interfaceIndex, ipv6Tunnel: ipv6Tunnel, order: order)
        do {
            _ = try plan.validated()
            let message = ApplicationFlowRequest(session: UUID(), sequence: 0, plan: plan)
            guard try JSONEncoder().encode(message).count <= ApplicationFlowRequest.applicationBytes else {
                throw ApplicationSplitFailure.capacity
            }
        } catch is ApplicationFlowError { throw ApplicationSplitFailure.bindings }
        return plan
    }

    func checkInventory(_ current: ApplicationReview) throws {
        guard selection == current.selection, groups.count == current.groups.count else {
            throw ApplicationSplitFailure.changed
        }
        for (reviewed, fresh) in zip(groups, current.groups) {
            guard reviewed.id == fresh.id, reviewed.owner == fresh.owner, reviewed.team == fresh.team,
                  reviewed.builds == fresh.builds, reviewed.candidates == fresh.candidates, reviewed.excluded == fresh.excluded else {
                throw ApplicationSplitFailure.changed
            }
        }
    }

    func rechecked(_ current: ApplicationReview, interfaceIndex: UInt32, ipv6Tunnel: UInt32? = nil) throws -> ApplicationFlowPlan {
        try checkInventory(current)
        return try plan(interfaceIndex: interfaceIndex, ipv6Tunnel: ipv6Tunnel)
    }
}
#endif
