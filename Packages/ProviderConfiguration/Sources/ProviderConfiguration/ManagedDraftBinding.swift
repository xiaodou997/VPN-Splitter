// SPDX-License-Identifier: MIT
import Foundation
import AppCore

/// Non-secret comparison inputs, never an authority to install network settings.
public struct ManagedDraftBinding: Sendable {
    public let draft: UUID
    public let revision: UUID
    public let archive: Data
    private let metadata: ManagedConnectionMetadata
    private let scope: ManagedTrafficScope

    public var kind: ManagedProtocol { metadata.kind }

    public init(draft: UUID, revision: UUID, metadata: ManagedConnectionMetadata, targets: String, scope: ManagedTrafficScope = .listed) throws {
        _ = try metadata.review(targets: targets, scope: scope)
        self.draft = draft
        self.revision = revision
        self.metadata = metadata
        self.scope = scope
        archive = try ManagedWireGuardInput.encodePolicy(targets, scope: scope)
    }

    public func matches(_ profile: ManagedProfileDescriptor?) -> Bool {
        profile?.profileID == draft && profile?.policyRevision == revision && profile?.kind == kind
    }

    public func check(_ input: CheckedManagedInput) throws {
        guard input.metadata == metadata, input.scope == scope, input.policy == (try ManagedWireGuardInput.decodePolicy(archive)) else {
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
