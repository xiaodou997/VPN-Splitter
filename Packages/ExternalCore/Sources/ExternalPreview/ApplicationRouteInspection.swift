// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import NetworkExtension
import Security
import ExternalCore

/// Only classifications and counts leave the check. No NE manager, native rule,
/// signing information or network snapshot can be handed to a session.
struct ApplicationRouteInspection: Equatable, Sendable {
    enum Baseline: Equatable, Sendable {
        case globalTunnel, ambiguous, unconfirmed

        static func assess(_ observation: ExternalObservation, now: TimeInterval) -> Self {
            do {
                _ = try ExternalPlanner.topology(observation, now: now)
                return .globalTunnel
            } catch ExternalError.physicalAmbiguous, ExternalError.tunnelAmbiguous {
                return .ambiguous
            } catch { return .unconfirmed }
        }

        var explanation: String {
            switch self {
            case .globalTunnel: "检测到全局 IPv4 隧道路由，未选应用仍可能走 VPN。"
            case .ambiguous: "存在多条候选路径，无法确认默认直连。"
            case .unconfirmed: "未确认默认直连，无法保证其他应用的出口。"
            }
        }
    }

    enum Scope: Equatable, Sendable {
        case includesSpawnedTools
        case toolsOnly(Int)
    }

    let baseline: Baseline
    let scopes: [UUID: Scope]
    var canApply: Bool { false }
}

/// A disposable in-memory experiment for a provider we would own. It cannot
/// inspect, take over or change a third-party VPN manager.
actor NativeApplicationInspector {
    static let shared = NativeApplicationInspector()

    func inspect(_ review: ApplicationReview) async throws -> ApplicationRouteInspection {
        guard review.direction == .include else { throw ApplicationSplitFailure.unsupported }
        try review.checkScope()
        try Task.checkCancellation()
        let fresh = try await review.selection.inventory()
        try Task.checkCancellation()
        let scopes = try Self.compare(review, fresh: fresh)
        try Task.checkCancellation()
        let baseline: ApplicationRouteInspection.Baseline
        do {
            let observation = try await ExternalSystemReader().capture()
            baseline = .assess(observation, now: ProcessInfo.processInfo.systemUptime)
        } catch { baseline = .unconfirmed }
        try Task.checkCancellation()
        return .init(baseline: baseline, scopes: scopes)
    }

    static func compare(_ review: ApplicationReview, fresh: ApplicationReview) throws -> [UUID: ApplicationRouteInspection.Scope] {
        guard review.direction == .include else { throw ApplicationSplitFailure.unsupported }
        try review.checkScope()
        try review.checkInventory(fresh)
        var scopes: [UUID: ApplicationRouteInspection.Scope] = [:]
        var rules: [NEAppRule] = []
        var paths = Set<String>()
        for group in review.groups {
            try Task.checkCancellation()
            guard let main = group.candidates.first, main.kind == "main", main.identifier == group.owner else {
                throw ApplicationSplitFailure.bindings
            }
            let parent = try rule(main)
            guard let path = parent.matchPath, paths.insert(path).inserted else { throw ApplicationSplitFailure.bindings }
            if group.chosen.contains(main) {
                // nil also includes spawned tools. Compare only, never interpret
                // this broader rule as the requested exact component selection.
                scopes[group.id] = .includesSpawnedTools
            } else {
                guard group.team?.isEmpty == false, !group.selected.isEmpty else {
                    throw ApplicationSplitFailure.bindings
                }
                let tools = try group.selected.map(rule)
                for tool in tools {
                    guard let path = tool.matchPath, paths.insert(path).inserted else { throw ApplicationSplitFailure.bindings }
                }
                parent.matchTools = tools
                guard let nested = parent.matchTools, equivalent(tools, nested) else { throw ApplicationSplitFailure.bindings }
                scopes[group.id] = .toolsOnly(tools.count)
            }
            rules.append(parent)
        }
        // Each root contains its own matchTools array. Decoding a top-level
        // NSArray of rules can trip Foundation's nested collection limit.
        var bytes = 0
        let copied = try rules.map { root in
            let data = try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: true)
            bytes += data.count
            guard bytes <= 4 * 1024 * 1024 else { throw ApplicationSplitFailure.capacity }
            guard let copy = try NSKeyedUnarchiver.unarchivedObject(ofClass: NEAppRule.self, from: data),
                  equivalent([root], [copy]) else { throw ApplicationSplitFailure.bindings }
            return copy
        }
        let manager = NETunnelProviderManager.forPerAppVPN()
        manager.appRules = copied
        guard manager.routingMethod == .sourceApplication, equivalent(rules, manager.appRules) else {
            throw ApplicationSplitFailure.bindings
        }
        return scopes
    }

    private static func rule(_ component: ApplicationComponent) throws -> NEAppRule {
        guard let identity = component.nativeIdentity,
              identity.executable.hasPrefix("/"), identity.executable.utf8.count < 4096,
              !identity.executable.utf8.contains(0), (1...8192).contains(identity.requirement.utf8.count),
              !identity.requirement.utf8.contains(0) else { throw ApplicationSplitFailure.bindings }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(identity.requirement as CFString, [], &requirement) == errSecSuccess,
              requirement != nil else { throw ApplicationSplitFailure.bindings }
        let result = NEAppRule(signingIdentifier: component.identifier, designatedRequirement: identity.requirement)
        result.matchPath = identity.executable
        guard result.matchSigningIdentifier == component.identifier,
              result.matchDesignatedRequirement == identity.requirement, result.matchPath == identity.executable,
              result.matchTools == nil else { throw ApplicationSplitFailure.bindings }
        return result
    }

    private static func equivalent(_ rules: [NEAppRule], _ copy: [NEAppRule]) -> Bool {
        guard rules.count == copy.count else { return false }
        return zip(rules, copy).allSatisfy { expected, actual in
            guard expected.matchSigningIdentifier == actual.matchSigningIdentifier,
                  expected.matchDesignatedRequirement == actual.matchDesignatedRequirement,
                  expected.matchPath == actual.matchPath,
                  actual.matchDomains?.isEmpty != false else { return false }
            switch (expected.matchTools, actual.matchTools) {
            case (nil, nil): return true
            case let (tools?, read?): return !tools.isEmpty && equivalent(tools, read)
            default: return false
            }
        }
    }
}
#endif
