// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import Combine
import ExternalCore
import Foundation
import ProviderConfiguration

/// The open part of the saved connections. Keys and passwords are never in here.
actor ConnectionDrafts {
    nonisolated let directory: URL?
    /// Without a directory nothing can be saved, and that is said.
    init(directory: URL?) { self.directory = directory }

    func update(adding draft: ProfileDraft? = nil, removing id: UUID? = nil) throws -> [ProfileDraft] {
        guard let directory else { throw DraftError.readFailed }
        if draft == nil, id == nil, !FileManager.default.fileExists(atPath: directory.path) { return [] }
        let lease = try WorkspaceLease(directory: directory)
        defer { withExtendedLifetime(lease) {} }
        let store = DraftStore(directory: directory)
        var workspace = try store.load()
        if let draft { workspace.profiles.append(draft) }
        if let id { workspace.profiles.removeAll { $0.id == id } }
        guard workspace.schemaVersion <= 2, workspace.profiles.allSatisfy({
            $0.credential == nil && ManagedConnectionMetadata($0) != nil && $0.rules.isEmpty
        }) else { throw DraftError.invalidDraft }
        if draft != nil || id != nil {
            workspace.schemaVersion = 2
            try store.save(workspace)
        }
        return workspace.profiles
    }
}

/// The connections made from files, and which one of each protocol is used.
@MainActor
final class ConnectionLibrary: ObservableObject {
    let drafts: ConnectionDrafts
    /// Only where this app can connect.
    let files: ManagedConfigurationFiles?
    private let defaults: UserDefaults
    @Published private(set) var saved: [ProfileDraft] = []
    @Published private(set) var loaded = false
    @Published private(set) var busy = false
    @Published private(set) var failure: String?

    init(drafts: ConnectionDrafts, files: ManagedConfigurationFiles? = nil, defaults: UserDefaults = .standard) {
        self.drafts = drafts; self.files = files; self.defaults = defaults
        reload()
    }

    func reload() {
        guard !busy else { return }
        busy = true; failure = nil
        Task {
            do { saved = try await drafts.update(); loaded = true } catch { failure = L("读不到保存的 VPN 连接。请重试。") }
            busy = false
        }
    }
    func all(_ kind: ManagedProtocol) -> [ProfileDraft] { saved.filter { ManagedConnectionMetadata($0)?.kind == kind } }
    func current(_ kind: ManagedProtocol) -> ProfileDraft? {
        let all = all(kind), id = defaults.string(forKey: key(kind))
        return all.first { $0.id.uuidString == id } ?? all.first
    }
    func choose(_ draft: ProfileDraft) {
        guard let kind = ManagedConnectionMetadata(draft)?.kind else { return }
        objectWillChange.send()
        defaults.set(draft.id.uuidString, forKey: key(kind))
    }
    private func key(_ kind: ManagedProtocol) -> String { "splitConnection." + kind.name }

    func add(_ draft: ProfileDraft, file: Data? = nil) async throws {
        guard !busy else { throw ExternalProfileError.busy }
        guard let kind = ManagedConnectionMetadata(draft)?.kind else { throw DraftError.invalidDraft }
        busy = true
        defer { busy = false }
        if let files, let file { try await files.save(file, for: draft.id, kind) }
        do { saved = try await drafts.update(adding: draft); loaded = true }
        catch {
            try? await files?.remove(draft.id, kind)
            throw error
        }
        choose(draft)
    }
    func remove(_ id: UUID) async throws {
        guard !busy else { throw ExternalProfileError.busy }
        busy = true
        defer { busy = false }
        // The secrets go first: a removed connection must not leave them behind. The entry
        // itself goes last, so a removal that failed half way can be repeated.
        if let kind = try await drafts.update().first(where: { $0.id == id }).flatMap(ManagedConnectionMetadata.init)?.kind {
            try await files?.remove(id, kind)
        }
        if let directory = drafts.directory { try EarlierLists.remove(id, from: directory) }
        saved = try await drafts.update(removing: id)
    }

    func openVPNFile(_ id: UUID) async throws -> ManagedOpenVPNFile {
        guard let data = try await files?.read(id, .openVPN) else { throw ManagedTransferError.selectionMissing }
        return try ManagedOpenVPNFile(data)
    }
    func save(_ file: ManagedOpenVPNFile, for id: UUID) async throws {
        guard let files else { throw ManagedTransferError.unavailable }
        try await files.save(try file.encoded(), for: id, .openVPN)
    }
}

extension ManagedWireGuardInputError {
    var consumerMessage: String {
        switch self {
        case .outsideAllowedIPs: L("这个 VPN 不提供这些地址。请检查 IP 地址或网段。")
        case .infrastructureConflict: L("清单里有地址属于 VPN 服务器或系统保留地址，不能走 VPN。请先关掉它。")
        case .endpoint: L("文件缺少服务器地址，或服务器只有 IPv6 地址。请向提供方确认。")
        case .partialAllowedIPs: L("这份配置只允许部分地址走 VPN。请改用「\(SplitWay.only.name)」。")
        case .configuration: L("文件内容不完整或格式有误。请向提供方重新索取配置文件。")
        case .file: L("请选择配置文件本身，大小不超过 64 KB。")
        case .ipv6: L("此文件只含 IPv6 地址，暂不支持。请向提供方索取含 IPv4 的文件。")
        default: message(in: SplitLanguage.current.bundle)
        }
    }
}
#endif
