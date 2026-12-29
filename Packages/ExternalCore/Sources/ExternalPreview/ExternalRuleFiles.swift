// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Darwin
import ExternalCore
import AppKit
import UniformTypeIdentifiers

enum ExternalRuleFiles {
    static func load(_ url: URL) throws -> ExternalRuleTransfer.Incoming {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, ["json", "txt"].contains(ext) else { throw RuleInputError.format }
        let fd = url.path.withCString { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) }
        guard fd >= 0 else { throw RuleInputError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let limit = 262_144
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0, info.st_size <= limit,
              let data = try file.read(upToCount: limit + 1), data.count == info.st_size else {
            throw RuleInputError.file
        }
        return try ExternalRuleTransfer.decode(data, plainText: ext == "txt")
    }

    @MainActor static func choose() async throws -> ExternalRuleTransfer.Incoming? {
        let panel = NSOpenPanel()
        panel.message = L("选择导出的 JSON，或每行一个网站、IPv4 地址或网段的 TXT 文件。")
        panel.allowedContentTypes = [.json, .plainText]
        panel.resolvesAliases = false
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        return try await Task.detached { try load(url) }.value
    }

    @MainActor static func export(_ list: SplitList, way: SplitWay) async throws {
        let data = try ExternalRuleTransfer.encode(list, way: way)
        let panel = NSSavePanel()
        panel.message = L("文件里有你选的应用、网站和 IP，请只分享给信任的人。不含密钥和连接配置。")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = way == .except ? L("VPN-Splitter-不走VPN.json") : L("VPN-Splitter-走VPN.json")
        guard await panel.begin() == .OK, let url = panel.url else { return }
        try await Task.detached {
            guard url.isFileURL, url.pathExtension.lowercased() == "json" else { throw RuleInputError.format }
            try data.write(to: url, options: .atomic)
        }.value
    }
}
#endif
