// SPDX-License-Identifier: MIT
import Foundation

/// Offline plan intent only. Never infer an enforced network path from this value.
struct DisconnectProtection: Codable, Equatable, Sendable {
    let planID: UUID
    private(set) var locked: Set<UUID> = []

    mutating func retainRules(in rows: [ExternalSavedRule]) {
        locked.formIntersection(rows.map { $0.id })
    }

    func copied(to id: UUID) -> Self { Self(planID: id, locked: locked) }

    enum SelectionError: Error { case wrongPlan, missingRule, notProxy, unsupported }
    enum Requirement: Equatable {
        case inactive, requireProtectedPath, refuseUnsupported
    }

    // Connection state is deliberately absent. A disconnected VPN can be pre-locked.
    mutating func setLocked(_ value: Bool, ruleID: UUID, in list: SplitList, way: SplitWay) throws {
        guard list.id == planID else { throw SelectionError.wrongPlan }
        guard let row = list.rules.first(where: { $0.id == ruleID }) else { throw SelectionError.missingRule }
        if !value {
            locked.remove(ruleID)
            return
        }
        guard row.enabled, row.path(way) == .vpn else { throw SelectionError.notProxy }
        guard Self.isCandidate(row) else { throw SelectionError.unsupported }
        locked.insert(ruleID)
    }

    /// The existing ordered matcher supplies the first enabled match, never a search
    /// for the first locked row. A nil match means the ordinary fallback.
    func requirement(firstMatch row: ExternalSavedRule?, in list: SplitList,
                     way: SplitWay, masterEnabled: Bool) -> Requirement {
        guard masterEnabled else { return .inactive }
        guard list.id == planID else { return .refuseUnsupported }
        guard let row else { return .inactive }
        guard row.enabled, list.rules.contains(row) else { return .refuseUnsupported }
        guard row.path(way) == .vpn, locked.contains(row.id) else { return .inactive }
        return Self.isCandidate(row) ? .requireProtectedPath : .refuseUnsupported
    }

    private static func isCandidate(_ row: ExternalSavedRule) -> Bool {
        guard row.routing?.application == nil else { return false }
        switch row.kind {
        case .application: return row.applicationIdentifier?.isEmpty == false
        case .ipCIDR: return true
        default: return false
        }
    }
}

/// Hypothetical acknowledgements for offline tests. The enforcement layer must
/// invalidate the generation on every plan, policy or tunnel transition.
enum ProtectionAcknowledgement {
    case pending, unavailable, blocked(UUID), constrained(UUID)
    enum Status { case waiting, unknown, blocked, protected }

    func status(generation: UUID, vpnConnected: Bool) -> Status {
        switch self {
        case .pending: .waiting
        case .blocked(generation): .blocked
        case .constrained(generation) where vpnConnected: .protected
        default: .unknown
        }
    }
}
