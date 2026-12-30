// SPDX-License-Identifier: MIT
#if os(macOS)
import ExternalCore
import Foundation

extension SplitProduct {
    struct CheckKey: Equatable {
        let source: SplitSource
        let list: SplitList?
        let attempt: UUID
        let failed: Bool
    }
    var appCheckKey: CheckKey {
        .init(source: source, list: lists.currentList(way, source: source), attempt: auditAttempt,
              failed: source == .app ? power.problem != nil : tunnel.failed || tunnel.programs.problem != nil)
    }
    var appIssues: [ApplicationIssue] {
        guard let audit = applicationAudit, audit.list == lists.currentList(way, source: source) else { return [] }
        return audit.issues
    }
    func checkApplications() async {
        let key = appCheckKey
        auditFailure = nil
        guard let list = key.list, list.enabledRules.contains(where: { $0.sourceApp != nil }) else {
            applicationAudit = nil; checkingApplications = false; return
        }
        checkingApplications = true
        defer { if !Task.isCancelled, appCheckKey == key { checkingApplications = false } }
        do {
            let result = try await inspectApplications(list)
            guard !Task.isCancelled, appCheckKey == key else { return }
            applicationAudit = result
        } catch {
            guard !Task.isCancelled, appCheckKey == key else { return }
            applicationAudit = nil
            auditFailure = L("未能完成应用检查，请重新检查。")
        }
    }

    /// A successful preview never substitutes for a fresh signature check at save.
    func saveApplications(_ rows: [ExternalSavedRule], replacing old: ExternalSavedRule?,
                          expected: [String: ApplicationFamily], snapshot: SplitList,
                          confirmedLocal: Bool = false) async throws {
        let key = appCheckKey
        guard key.list == snapshot, !rows.isEmpty, rows.allSatisfy({ $0.kind == .application }) else {
            throw ExternalProfileError.staleRevision
        }
        let probe = SplitList(id: snapshot.id, rules: rows.map { row in
            var next = row
            if old == nil, let previous = snapshot.rules.first(where: { $0.condition == row.condition }) {
                next = previous; next.target = row.target
            }
            next.enabled = true
            return next
        })
        let audit = try await inspectApplications(probe)
        try Task.checkCancellation()
        let problems = audit.issues.filter {
            $0.reason != .confirm && !(confirmedLocal && ($0.reason == .localBuild || $0.reason == .unsigned))
        }
        guard problems.isEmpty else { throw ApplicationIssues(items: problems) }
        var proposed = rows
        for index in proposed.indices {
            guard let id = proposed[index].applicationIdentifier, let fresh = audit.families[id],
                  let checked = expected[id], fresh == checked,
                  fresh.first.identity == .developer || confirmedLocal else { throw ExternalProfileError.staleRevision }
            if fresh.first.identity == .unsigned { proposed[index].enabled = false }
        }
        guard appCheckKey == key, editable else { throw ExternalProfileError.staleRevision }
        if let old { try editor.save(proposed[0], replacing: old) }
        else { try editor.add(proposed, selectedApplications: true) }
        let consent = ApplicationConsent(list: snapshot.id, defaults: applicationDefaults)
        for item in rows {
            guard let id = item.applicationIdentifier, let family = audit.families[id],
                  let actual = rules.first(where: { $0.condition == item.condition && $0.target == item.target }) else { continue }
            consent.record(family, row: actual.id, includeVersions: family.multiple)
        }
        auditAttempt = UUID()
    }

    func repair(_ issue: ApplicationIssue, in audit: ApplicationAudit) async throws {
        let key = appCheckKey
        guard canSelectPlan, key.list == audit.list, audit.issues.contains(issue),
              let row = audit.list.rules.first(where: { $0.id == issue.id }), let owner = row.sourceApp,
              let expected = audit.families[owner.identifier] else { throw ExternalProfileError.staleRevision }
        let fresh = try await inspectApplications(audit.list)
        try Task.checkCancellation()
        guard key == appCheckKey, canSelectPlan, fresh.issues.contains(issue),
              fresh.families[owner.identifier] == expected else { throw ExternalProfileError.staleRevision }
        let consent = ApplicationConsent(list: audit.list.id, defaults: applicationDefaults)
        switch issue.reason {
        case .handler:
            guard expected.first.command, expected.problem == nil else { throw ExternalProfileError.invalidRules }
            var new = row
            if row.kind == .application {
                new.target = expected.first.displayName
            } else {
                let tool = RuleApplication(name: expected.first.displayName, identifier: expected.first.id)
                new.routing = RuleRouting(row.path(way), application: tool)
            }
            try editor.save(new, replacing: row)
            consent.record(expected, row: row.id, includeVersions: false)
        case .confirm:
            consent.record(expected, row: row.id, includeVersions: true)
        default: throw ExternalProfileError.invalidRules
        }
        dismissNotice()
        auditAttempt = UUID()
    }

    /// Resolve against the exact displayed plan. Never start a newer edit or a different VPN.
    func disableIssues(_ ids: Set<UUID>, in audit: ApplicationAudit, start: Bool) async throws {
        guard canSelectPlan, applicationAudit?.list == audit.list, appIssues == audit.issues,
              ids.isSubset(of: Set(audit.issues.map(\.id))) else { throw ExternalProfileError.staleRevision }
        let use = Use(source: source, way: way), file = connection?.id
        let key = appCheckKey
        let current = try await inspectApplications(audit.list)
        try Task.checkCancellation()
        guard appCheckKey == key, canSelectPlan, current.issues == audit.issues, connection?.id == file else {
            throw ExternalProfileError.staleRevision
        }
        var next = audit.list
        for i in next.rules.indices where ids.contains(next.rules[i].id) { next.rules[i].enabled = false }
        if start {
            guard switchable, !next.enabledRules.isEmpty, ids == Set(audit.issues.map(\.id)) else {
                throw ExternalProfileError.invalidRules
            }
            try checkForPlan(next.rules, way: way)
        }
        try editor.batch(.enable(false), selected: ids, in: audit.list)
        dismissNotice()
        guard start else { return }
        while lists.busy { try await Task.sleep(for: .milliseconds(40)) }
        let saved = try await lists.confirmed(use.way, source: use.source)
        try Task.checkCancellation()
        guard saved.list == next, lists.failure == nil, canSelectPlan, source == use.source, way == use.way,
              connection?.id == file, switchable else { throw ExternalProfileError.staleRevision }
        startFromControl()
    }
}
#endif
