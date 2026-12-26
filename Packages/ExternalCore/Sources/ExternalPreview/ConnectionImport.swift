// SPDX-License-Identifier: MIT
#if os(macOS)
import AppCore
import AppKit
import ExternalCore
import ProviderConfiguration
import SwiftUI
import UniformTypeIdentifiers

/// A chosen configuration file on its way to a saved connection. Nothing is written before
/// the user confirms, and nothing of the content is shown except what is no secret.
struct ConnectionImport: Identifiable, Sendable {
    enum Content: Sendable {
        case wireGuard(WGMetadata, Data)
        case openVPN(Data, files: [String: Data], OVDocument)
    }
    let id = UUID()
    let name: String
    let folder: URL
    let content: Content

    var kind: ManagedProtocol { if case .openVPN = content { .openVPN } else { .wireGuard } }
    /// Files that the configuration names and the user still has to choose.
    var missing: [String] { if case .openVPN(_, _, let document) = content { document.missing } else { [] } }
    var openVPN: OVDocument? { if case .openVPN(_, _, let document) = content { document } else { nil } }

    nonisolated static func read(_ url: URL) throws -> Self {
        let data = try OVFileReader.read(url)
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(120)), folder = url.deletingLastPathComponent()
        if OpenVPNImport.looksLikeWireGuard(data) {
            return .init(name: name, folder: folder, content: .wireGuard(try ManagedWireGuardInput.inspectConfiguration(data), data))
        }
        return .init(name: name, folder: folder, content: .openVPN(data, files: [:], try OpenVPNImport.read(data)))
    }
    nonisolated func adding(_ urls: [URL]) throws -> Self {
        guard case .openVPN(let data, var files, _) = content else { return self }
        for url in urls { files[url.lastPathComponent] = try OVFileReader.read(url) }
        return .init(name: name, folder: folder, content: .openVPN(data, files: files, try OpenVPNImport.read(data, files: files)))
    }

    /// What to save: the open part for the list of connections, and the file with its secrets.
    func connection(named name: String, username: String, password: String, keyPassword: String) throws -> (ProfileDraft, Data) {
        switch content {
        case .wireGuard(let metadata, let data):
            var draft = ProfileDraft(name: name)
            draft.wireGuard = metadata
            return (draft, data)
        case .openVPN(_, _, let document):
            guard let profile = document.profile else { throw OVImportError(.material) }
            let file = try ManagedOpenVPNFile(profile: profile, username: username, password: password, keyPassword: keyPassword)
            var draft = ProfileDraft(name: name, backend: .openVPN)
            draft.openVPN = profile.metadata
            return (draft, try file.encoded())
        }
    }

    /// The ways this connection can be used. Some files give access to a few addresses only.
    var modes: [SplitRuleMode] {
        let metadata: ManagedConnectionMetadata? = switch content {
        case .wireGuard(let value, _): .wireGuard(value)
        case .openVPN(_, _, let document): document.profile.map { .openVPN($0.metadata) }
        }
        return metadata?.modes ?? [.wireGuard]
    }

    /// What this app does differently from the file, in the words of the user.
    var notes: [String] {
        switch content {
        case .wireGuard(let metadata, _):
            guard let part = try? ManagedConfigurationPart(metadata) else { return [] }
            return (part.ignoresDNS ? ["只让选中的网站和 IP 走 VPN 时，文件里的 DNS 只用来查这些网站的地址。"] : []) +
                (part.ignoresIPv6 ? ["文件里的 MTU 小于 1280，IPv6 不能走 VPN。网站支持 IPv6 时，可能会直接连接。"] : []) +
                (part.ignoresPeers ? ["已跳过只提供 IPv6 地址的服务器。"] : [])
        case .openVPN(_, _, let document):
            return document.notes.map {
                switch $0 {
                case .scripts: "文件里附带的脚本不会运行。"
                case .routes: "哪些流量走 VPN，由你的清单决定，不按文件里的设置。"
                case .ipv6Servers: "已跳过只有 IPv6 地址的服务器。"
                }
            }
        }
    }

    static func message(_ error: any Error) -> String {
        (error as? OVImportError)?.message ?? (error as? ManagedWireGuardInputError)?.consumerMessage ?? (error as? WGImportError)?.message ??
            (error as? ManagedTransferError).map { _ in "没有保存。请确认这台 Mac 已解锁、磁盘空间足够，然后重试。" } ??
            "没有保存这个连接。请重试。"
    }
}

extension ManagedConnectionMetadata {
    var modes: [SplitRuleMode] {
        let every: [SplitRuleMode] = [.wireGuardApplications, .wireGuardBypass, .wireGuard]
        return every.filter { $0 == .wireGuard || (try? review(targets: "", scope: $0.scope)) != nil }
    }
}

/// From a file to a saved connection, in one sheet: choose, add what is missing, name it.
struct ConnectionImportSheet: View {
    @ObservedObject var connections: ConnectionSelection
    let locked: Bool
    /// A file that was dropped on the window.
    var dropped: URL?
    /// What the user chose before there was a connection that can do it.
    var wanted: SplitRuleMode?
    var takesOpenVPN = ManagedConnection.takesOpenVPN
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var item: ConnectionImport?
    @State private var name = ""
    @State private var mode = SplitRuleMode.wireGuardApplications
    @State private var account = ConnectionAccount()
    @State private var busy = false
    @State private var error: String?
    @State private var target = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SplitHeading(symbol: "plus.circle", title: "添加 VPN 连接")
            if let wanted, item == nil {
                SplitNotice(text: "「\(wanted.choice)」需要由 VPN Splitter 来连接，请先添加配置文件。连接时不能同时开着原来的 VPN 应用。")
            }
            if let item {
                if item.missing.isEmpty { details(item) } else { files(item) }
            } else { chooser }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                if item != nil { Button("换一个文件…") { choose() }.disabled(busy) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                if let item, item.missing.isEmpty {
                    Button("保存连接") { save(item) }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                        .disabled(busy || locked || title.isEmpty || title.count > 120 || !account.complete(item.openVPN?.profile?.metadata))
                }
            }
        }.padding(24).frame(width: 480)
            .task {
                if let wanted, item == nil { mode = wanted }
                if let dropped, item == nil { read(dropped) }
            }
    }
    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var chooser: some View {
        VStack(spacing: 12) {
            SplitIcon(symbol: "arrow.down.doc", size: 52)
            Text("把配置文件拖到这里").font(.headline)
            Text(takesOpenVPN ? "支持 OpenVPN（.ovpn）和 WireGuard（.conf）" : "支持 WireGuard（.conf）").foregroundStyle(SplitStyle.muted)
            Button("选择文件…") { choose() }.buttonStyle(SplitPrimaryStyle()).disabled(busy || locked)
            Text("文件由公司或 VPN 服务商提供。").font(.callout).foregroundStyle(SplitStyle.muted)
        }.padding(26).frame(maxWidth: .infinity)
            .background(target ? SplitStyle.tint.opacity(0.10) : SplitStyle.wash, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(target ? SplitStyle.tint : SplitStyle.separator, style: .init(lineWidth: 1.5, dash: [6, 5])))
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, !busy, !locked else { return false }
                read(url)
                return true
            } isTargeted: { target = $0 }
    }

    private func files(_ item: ConnectionImport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("这份配置还需要下面的文件。它们通常和配置文件放在同一个文件夹里，可以一次全选。").fixedSize(horizontal: false, vertical: true)
            SplitPanel {
                ForEach(item.missing, id: \.self) { file in
                    if file != item.missing.first { Divider() }
                    Label(file, systemImage: "doc").lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
            }
            Button("选择这些文件…") { chooseMissing(item) }.buttonStyle(SplitPrimaryStyle()).disabled(busy)
        }
    }

    @ViewBuilder private func details(_ item: ConnectionImport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("名称").fontWeight(.medium)
            TextField("例如 办公网络", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
        }
        if let metadata = item.openVPN?.profile?.metadata {
            ConnectionAccountFields(account: $account, needsAccount: metadata.needsAccount, lockedKey: metadata.lockedKey)
        } else {
            Text("密钥保存在这台 Mac 的钥匙串里。").font(.callout).foregroundStyle(SplitStyle.muted)
        }
        if item.modes.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                Text("哪些流量走 VPN").fontWeight(.medium)
                Picker("哪些流量走 VPN", selection: $mode) {
                    ForEach(item.modes, id: \.self) { Text($0.choice).tag($0) }
                }.pickerStyle(.radioGroup).labelsHidden()
                Text("以后可以随时更换。").font(.callout).foregroundStyle(SplitStyle.muted)
            }
        }
        if !item.notes.isEmpty { SplitNotice(text: item.notes.joined(separator: "\n")) }
    }

    // MARK: Actions

    private func choose() {
        guard let url = Self.panel("选择 VPN 配置文件", types: ["ovpn", "conf"]).first else { return }
        read(url)
    }
    private func read(_ url: URL) {
        work { try await Task.detached { try ConnectionImport.read(url) }.value }
    }
    private func chooseMissing(_ old: ConnectionImport) {
        let urls = Self.panel("选择：" + old.missing.joined(separator: "、"), folder: old.folder, many: true)
        guard !urls.isEmpty else { return }
        work {
            let new = try await Task.detached { try old.adding(urls) }.value
            // A chosen file with another name does not count, and that is worth a word.
            if new.missing == old.missing { throw OVImportError(.material, name: old.missing.joined(separator: "、")) }
            return new
        }
    }
    private func work(_ load: @escaping () async throws -> ConnectionImport) {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let new = try await load()
                guard new.kind == .wireGuard || takesOpenVPN else {
                    self.error = "这个版本不能连接 OpenVPN。请换用完整的安装包。"
                    return
                }
                if item?.name != new.name { name = new.name }
                item = new
                if !new.modes.contains(mode) { mode = .wireGuard }
                if let document = new.openVPN {
                    if account.username.isEmpty { account.username = document.username ?? "" }
                    if account.password.isEmpty { account.password = document.password ?? "" }
                }
            } catch { self.error = ConnectionImport.message(error) }
        }
    }
    private func save(_ item: ConnectionImport) {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                let (draft, file) = try item.connection(named: title, username: account.username, password: account.password, keyPassword: account.keyPassword)
                _ = try await connections.add(draft, file: file, mode: mode)
                added()
                dismiss()
            } catch { self.error = ConnectionImport.message(error) }
        }
    }
    static func panel(_ message: String, types: [String] = [], folder: URL? = nil, many: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        // Mail and browsers save these files under other names too, so any file can be chosen.
        panel.message = message
        panel.allowsMultipleSelection = many
        panel.resolvesAliases = false
        if let folder { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// What the user types for an OpenVPN connection.
struct ConnectionAccount: Equatable {
    var username = "", password = "", keyPassword = ""
    func complete(_ metadata: OVMetadata?) -> Bool {
        guard let metadata else { return true }
        func usable(_ text: String) -> Bool { OpenVPNImport.isCredential(text) }
        return (!metadata.needsAccount || usable(username) && usable(password)) && (!metadata.lockedKey || usable(keyPassword))
    }
}

struct ConnectionAccountFields: View {
    @Binding var account: ConnectionAccount
    let needsAccount: Bool
    let lockedKey: Bool

    var body: some View {
        if needsAccount || lockedKey {
            VStack(alignment: .leading, spacing: 10) {
                if needsAccount {
                    Text("账号").fontWeight(.medium)
                    TextField("VPN 账号", text: $account.username).textContentType(.username)
                    Text("密码").fontWeight(.medium)
                    SecureField("VPN 密码", text: $account.password)
                }
                if lockedKey {
                    Text("私钥密码").fontWeight(.medium)
                    SecureField("提供方随证书一起给你的密码", text: $account.keyPassword)
                }
            }.textFieldStyle(.roundedBorder).controlSize(.large)
        }
        Text(needsAccount || lockedKey ? "密码和配置保存在这台 Mac 上 VPN Splitter 自己的文件夹里，不使用钥匙串。你运行的其他程序也能读取这个文件夹。"
             : "配置和证书保存在这台 Mac 上 VPN Splitter 自己的文件夹里，不使用钥匙串。你运行的其他程序也能读取这个文件夹。")
            .font(.callout).foregroundStyle(SplitStyle.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// Changes the account of a saved OpenVPN connection.
struct ConnectionAccountSheet: View {
    @ObservedObject var connections: ConnectionSelection
    let draft: ProfileDraft
    /// Set after a refused password: saving goes on with the connection.
    let connect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var account = ConnectionAccount()
    @State private var file: ManagedOpenVPNFile?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SplitHeading(symbol: "person.badge.key", title: "账号和密码")
            Text(draft.name).foregroundStyle(SplitStyle.muted).lineLimit(1).truncationMode(.middle)
            if let metadata = draft.openVPN {
                ConnectionAccountFields(account: $account, needsAccount: metadata.needsAccount, lockedKey: metadata.lockedKey)
            }
            if let error { SplitNotice(text: error, warning: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(connect == nil ? "保存" : "保存并连接") { save() }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction)
                    .disabled(busy || file == nil || !account.complete(draft.openVPN))
            }
        }.padding(24).frame(width: 420).task { await load() }
    }
    private func load() async {
        do {
            let value = try await connections.openVPNFile(draft.id)
            file = value; account.username = value.username // Passwords are typed anew, never shown.
        } catch { self.error = "找不到这个连接保存的配置。请移除它，再重新导入 .ovpn 文件。" }
    }
    private func save() {
        guard let file else { return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            do {
                try await connections.save(.init(profile: file.profile, username: account.username, password: account.password,
                                                 keyPassword: account.keyPassword), for: draft.id)
                dismiss()
                connect?()
            } catch { self.error = ConnectionImport.message(error) }
        }
    }
}

/// All saved connections, for renaming none and removing some.
struct ConnectionManager: View {
    @ObservedObject var connections: ConnectionSelection
    let locked: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var saved: [ProfileDraft] = []
    @State private var rules = 0
    @State private var removal: ProfileDraft?
    @State private var editing: ProfileDraft?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SplitHeading(symbol: "shield", title: "管理 VPN 连接")
            if locked { SplitNotice(text: "关闭后才能更改连接。") }
            ScrollView {
                SplitPanel {
                    ForEach(saved) { draft in
                        if draft.id != saved.first?.id { Divider().padding(.leading, 62) }
                        row(draft)
                    }
                }.padding(1)
            }.frame(height: min(CGFloat(max(saved.count, 1)) * 62 + 4, 260))
            if let error { SplitNotice(text: error, warning: true) }
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 500).task { await load() }
            .sheet(item: $editing) { ConnectionAccountSheet(connections: connections, draft: $0, connect: nil) }
            .alert("移除「\(removal?.name ?? "")」？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { draft in
                Button("取消", role: .cancel) {}
                Button("移除", role: .destructive) { remove(draft) }
            } message: { draft in
                Text((rules > 0 ? "它的清单里有 \(rules) 项，会一起删除。" : "") + (draft.openVPN == nil ? "" : "保存的账号和密码会一起删除。") + "原来的配置文件不受影响。")
            }
    }
    private func row(_ draft: ProfileDraft) -> some View {
        HStack(spacing: 12) {
            SplitIcon(symbol: "shield", size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(detail(draft)).font(.system(size: 12.5)).foregroundStyle(SplitStyle.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if draft.openVPN.map({ $0.needsAccount || $0.lockedKey }) == true { Button("账号密码…") { editing = draft } }
            Button("移除…") {
                Task {
                    do { rules = try await connections.ruleCount(draft.id); removal = draft }
                    catch { self.error = "暂时读不到它的清单。请重试。" }
                }
            }
        }.padding(.horizontal, 15).frame(minHeight: 58).disabled(locked || busy)
    }
    private func detail(_ draft: ProfileDraft) -> String {
        let server = draft.openVPN?.servers.first?.host ?? draft.wireGuard?.peers.first?.endpoint?.host
        return [draft.openVPN == nil ? "WireGuard" : "OpenVPN", server].compactMap(\.self).joined(separator: " · ")
    }
    private func load() async {
        do { saved = try await connections.drafts.update() } catch { self.error = "读不到保存的连接。请重新打开 VPN Splitter 再试。" }
    }
    private func remove(_ draft: ProfileDraft) {
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { saved = try await connections.remove(draft.id) } catch { self.error = "没有移除完。请再试一次。" }
        }
    }
}
#endif
