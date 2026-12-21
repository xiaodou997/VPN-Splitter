// SPDX-License-Identifier: MIT
import Foundation
import AppCore

/// Non-secret comparison inputs, never an authority to install network settings.
public struct ManagedDraftBinding: Sendable {
    public let draft: UUID
    public let revision: UUID
    public let archive: Data
    private let metadata: WGMetadata

    public init(draft: UUID, revision: UUID, metadata: WGMetadata, targets: String) throws {
        _ = try ManagedWireGuardInput.reviewDraft(metadata, targets: targets)
        self.draft = draft
        self.revision = revision
        self.metadata = metadata
        archive = try ManagedWireGuardInput.encodeIncludePolicy(targets)
    }

    public func matches(_ profile: ManagedProfileDescriptor?) -> Bool {
        profile?.profileID == draft && profile?.policyRevision == revision
    }

    public func check(_ input: CheckedManagedWireGuardInput) throws {
        guard input.metadata == metadata, input.policy == (try ManagedWireGuardInput.decodePolicy(archive)) else {
            throw ManagedTransferError.selectionChanged
        }
    }
}
