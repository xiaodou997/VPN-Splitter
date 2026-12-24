// SPDX-License-Identifier: MIT
import Foundation
import AppCore

/// Non-secret comparison inputs, never an authority to install network settings.
public struct ManagedDraftBinding: Sendable {
    public let draft: UUID
    public let revision: UUID
    public let archive: Data
    private let metadata: WGMetadata
    private let scope: ManagedTrafficScope

    public init(draft: UUID, revision: UUID, metadata: WGMetadata, targets: String, scope: ManagedTrafficScope = .listed) throws {
        _ = try ManagedWireGuardInput.reviewDraft(metadata, targets: targets, scope: scope)
        self.draft = draft
        self.revision = revision
        self.metadata = metadata
        self.scope = scope
        archive = try ManagedWireGuardInput.encodePolicy(targets, scope: scope)
    }

    public func matches(_ profile: ManagedProfileDescriptor?) -> Bool {
        profile?.profileID == draft && profile?.policyRevision == revision
    }

    public func check(_ input: CheckedManagedWireGuardInput) throws {
        guard input.metadata == metadata, input.scope == scope, input.policy == (try ManagedWireGuardInput.decodePolicy(archive)) else {
            throw ManagedTransferError.selectionChanged
        }
    }
}
