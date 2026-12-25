// SPDX-License-Identifier: MIT
import Foundation
import AppCore

/// Non-secret comparison inputs, never an authority to install network settings.
public struct ManagedDraftBinding: Sendable {
    public let draft: UUID
    public let revision: UUID
    public let archive: Data
    public let rules: ManagedTrafficRules
    private let metadata: ManagedConnectionMetadata

    public var kind: ManagedProtocol { metadata.kind }

    public init(draft: UUID, revision: UUID, metadata: ManagedConnectionMetadata, targets: String, scope: ManagedTrafficScope = .listed) throws {
        _ = try metadata.review(targets: targets, scope: scope)
        self.draft = draft
        self.revision = revision
        self.metadata = metadata
        archive = try ManagedWireGuardInput.encodePolicy(targets, scope: scope)
        rules = try ManagedWireGuardInput.decode(archive)
    }

    public func matches(_ profile: ManagedProfileDescriptor?) -> Bool {
        profile?.profileID == draft && profile?.policyRevision == revision && profile?.kind == kind
    }

    public func check(_ input: CheckedManagedInput) throws {
        guard input.metadata == metadata, input.rules == rules else {
            throw ManagedTransferError.selectionChanged
        }
    }
}

extension ManagedConnectionMetadata {
    public init?(_ draft: ProfileDraft) {
        if let value = draft.wireGuard { self = .wireGuard(value) }
        else if let value = draft.openVPN { self = .openVPN(value) }
        else { return nil }
    }
}
