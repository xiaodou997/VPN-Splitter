// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Darwin
import ExternalCore
import AppKit
import UniformTypeIdentifiers

enum ExternalRuleFiles {
    static func load(_ url: URL, mode: SplitRuleMode = .external) throws -> ExternalSavedProfile {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, ["json", "txt"].contains(ext) else { throw RuleInputError.format }
        let fd = url.path.withCString { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) }
        guard fd >= 0 else { throw RuleInputError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let limit = ExternalProfileStore.maximumBytes
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0, info.st_size <= limit,
              let data = try file.read(upToCount: limit + 1), data.count == info.st_size else {
            throw RuleInputError.file
        }
        return try ExternalRuleTransfer.decode(data, plainText: ext == "txt", mode: mode)
    }

    @MainActor static func choose(mode: SplitRuleMode) async throws -> ExternalSavedProfile? {
        let panel = NSOpenPanel()
        panel.title = "导入分流规则"
        panel.message = mode.listsApplications ? "选择从「只有选中的应用走 VPN」导出的 JSON。" : mode.managed ? "选择 WireGuard 规则 JSON，或每行一个 IPv4 地址或网段的 TXT。" : "选择导出的 JSON，或每行一个域名、IPv4 地址或网段的 TXT 文件。"
        panel.allowedContentTypes = [.json, .plainText]
        panel.resolvesAliases = false
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        return try await Task.detached { try load(url, mode: mode) }.value
    }

    @MainActor static func export(_ profile: ExternalSavedProfile, mode: SplitRuleMode) async throws {
        let data = try ExternalRuleTransfer.encode(profile, mode: mode)
        let panel = NSSavePanel()
        panel.title = "导出当前方案"
        panel.message = "文件含域名、IP 和应用偏好，请只分享给可信任的人。不会导出密钥或连接配置。"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = mode == .wireGuard ? "WireGuard-Include.json" : mode == .wireGuardBypass ? "WireGuard-Bypass.json" : mode == .wireGuardApplications ? "WireGuard-Applications.json" : "VPN-Splitter.json"
        guard await panel.begin() == .OK, let url = panel.url else { return }
        try await Task.detached {
            guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw RuleInputError.format }
            try data.write(to: url, options: .atomic)
        }.value
    }
}
#endif
