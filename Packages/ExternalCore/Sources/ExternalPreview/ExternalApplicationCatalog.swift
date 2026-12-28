// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Security
import SwiftUI

struct ExternalInstalledApplication: Identifiable, Hashable, Sendable {
    var id: String { signingIdentifier }
    let displayName: String
    let signingIdentifier: String
    let bundleIdentifier: String?
    let location: URL
    var verifiedCode: Data? = nil
    var team: String? = nil
    var components: [ApplicationComponent] = []
    var excluded = 0
    var executableName: String? = nil
    var nativeIdentity: NativeRuleIdentity? = nil
}

/// Ephemeral comparison material for macOS app rules. Excluded from preference
/// keys and the provider wire format. Never interpolate it into diagnostics.
struct NativeRuleIdentity: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    let executable: String
    let requirement: String
    var description: String { "NativeRuleIdentity(<redacted>)" }
    var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }

    static func read(_ code: SecStaticCode, fields: [String: Any], bundle: URL) -> Self? {
        var designated: SecRequirement?
        var text: CFString?
        guard let executable = fields[kSecCodeInfoMainExecutable as String] as? URL,
              executable.isFileURL, !executable.lastPathComponent.isEmpty,
              executable.resolvingSymlinksInPath().path == bundle.resolvingSymlinksInPath()
                .appendingPathComponent("Contents/MacOS/" + executable.lastPathComponent).path,
              SecCodeCopyDesignatedRequirement(code, [], &designated) == errSecSuccess, let designated,
              SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text,
              (1...8192).contains((text as String).utf8.count) else { return nil }
        return Self(executable: executable.resolvingSymlinksInPath().path, requirement: text as String)
    }
}

struct ApplicationComponent: Hashable, Sendable {
    let name: String
    let identifier: String
    let code: Data
    let kind: String
    var nativeIdentity: NativeRuleIdentity? = nil

    // A suggestion for manual review, never a runtime authorization criterion.
    var suggested: Bool {
        if kind == "main" { return true }
        guard kind == "app" else { return false }
        let label = (name + " " + identifier).lowercased()
        return !["update", "install", "loginitem", "crash", "agent", "daemon", "launcher",
                 "renderer", "gpu", "plugin", "alert", "terminal", "commandline"]
            .contains { label.contains($0) }
    }

    func matches(_ term: String) -> Bool {
        term.isEmpty || name.localizedCaseInsensitiveContains(term) ||
            identifier.localizedCaseInsensitiveContains(term)
    }
}

/// Read-only app discovery for rule authoring. It scans only standard Applications
/// roots, never app containers/data, and returns no filesystem path to the rule store.
actor ExternalApplicationCatalog {
    static let shared = ExternalApplicationCatalog()
    static let picker = ExternalApplicationCatalog()

    func scan(verifying identities: Set<String>? = nil) throws -> [ExternalInstalledApplication] {
        try Task.checkCancellation()
        let manager = FileManager.default
        var roots = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                     URL(fileURLWithPath: "/System/Applications", isDirectory: true)]
        if let home = manager.urls(for: .applicationDirectory, in: .userDomainMask).first {
            roots.append(home)
        }
        var verified: [URL: ExternalInstalledApplication] = [:]
        var bySigningID: [String: ExternalInstalledApplication] = [:]
        for root in roots where manager.fileExists(atPath: root.path) {
            for item in Self.candidateURLs(in: root) {
                try Task.checkCancellation()
                guard let candidate = try Self.inspect(item, verifying: identities) else { continue }
                if let identities {
                    guard identities.contains(candidate.signingIdentifier) else { continue }
                    let key = candidate.location.resolvingSymlinksInPath()
                    verified[key] = candidate
                    continue
                }
                let old = bySigningID[candidate.signingIdentifier]
                if old == nil || candidate.displayName.localizedStandardCompare(old!.displayName) == .orderedAscending {
                    bySigningID[candidate.signingIdentifier] = candidate
                }
            }
        }
        try Task.checkCancellation()
        for tool in Self.commandTools() where identities?.contains(tool.id) != false {
            if identities != nil { verified[tool.location] = tool }
            else { bySigningID[tool.id] = tool }
        }
        if identities != nil { return Array(verified.values) }
        return bySigningID.values.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.signingIdentifier < $1.signingIdentifier : order == .orderedAscending
        }
    }

    /// An application the user dropped on the window. Only from the folders that are scanned
    /// again at every start; anywhere else it could not be found then.
    nonisolated static func dropped(_ url: URL) -> ExternalInstalledApplication? {
        let place = url.resolvingSymlinksInPath().path
        let own = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).map(\.path)
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              (["/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications"] + own).contains(where: { place.hasPrefix($0 + "/") }) else { return nil }
        return try? inspect(url, verifying: nil)
    }

    /// Foundation's recursive enumerator omits some directory symlinks, including
    /// Safari on macOS 26. Include only immediate .app links, without traversing
    /// arbitrary linked directories or package contents. Every candidate is still
    /// checked by Security.framework before exposing an identity.
    static func candidateURLs(in root: URL) -> Set<URL> {
        let manager = FileManager.default
        var candidates: Set<URL> = []
        if let entries = try? manager.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) {
            // Safari's system link also carries UF_HIDDEN. Do not exclude that
            // metadata flag, but retain the exclusion of explicitly dot-hidden names.
            for item in entries where !item.lastPathComponent.hasPrefix(".") &&
                item.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    candidates.insert(item)
                }
            }
        }
        if let enumerator = manager.enumerator(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            while let item = enumerator.nextObject() as? URL {
                if Task.isCancelled { break }
                if item.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                    candidates.insert(item)
                    enumerator.skipDescendants()
                }
            }
        }
        return candidates
    }

    private static func inspect(_ url: URL, verifying identities: Set<String>?) throws -> ExternalInstalledApplication? {
        guard let bundle = Bundle(url: url) else { return nil }
        let display = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ??
            (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ??
            url.deletingPathExtension().lastPathComponent
        let name = display.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 128 else { return nil }

        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              valid(identifier), identities?.contains(identifier) != false else { return nil }
        guard let signedCode = values[kSecCodeInfoUnique as String] as? Data, !signedCode.isEmpty else { return nil }
        // The picker needs only identity metadata. Hashing every app's sealed
        // resources delays the list and is still required when authorizing or starting.
        guard identities != nil else {
            return .init(displayName: name, signingIdentifier: identifier,
                         bundleIdentifier: bundle.bundleIdentifier, location: url)
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess else { return nil }
        let team = values[kSecCodeInfoTeamIdentifier as String] as? String
        var app = ExternalInstalledApplication(displayName: name, signingIdentifier: identifier,
            bundleIdentifier: bundle.bundleIdentifier, location: url, verifiedCode: signedCode, team: team)
        app.executableName = (values[kSecCodeInfoMainExecutable as String] as? URL)?.lastPathComponent
        app.nativeIdentity = .read(staticCode, fields: values, bundle: url)
        guard let team, !team.isEmpty else { return app }
        let candidates = try nestedBundles(in: url)
        for child in candidates {
            try Task.checkCancellation()
            guard let component = component(at: child, team: team, requirement: requirement) else {
                app.excluded += 1
                continue
            }
            if !app.components.contains(where: { $0.identifier == component.identifier && $0.code == component.code }) {
                app.components.append(component)
            }
        }
        return app
    }

    /// Traverse only standard nested-code locations. Follow the single current
    /// framework version, never aliases into another app or stale version trees.
    static func nestedBundles(in url: URL) throws -> [URL] {
        let manager = FileManager.default
        let root = url.resolvingSymlinksInPath()
        var queue = [root.appendingPathComponent("Contents")]
        var result: [URL] = []
        var visited = Set<String>()
        var count = 0
        while let base = queue.popLast() {
            try Task.checkCancellation()
            guard visited.insert(base.path).inserted else { continue }
            guard visited.count <= 256 else { throw CocoaError(.fileReadTooLarge) }
            var directories = ["MacOS", "Frameworks", "Helpers", "XPCServices", "PlugIns",
                               "Library/LoginItems", "SharedSupport", "Resources"].map { base.appendingPathComponent($0) }
            while let directory = directories.popLast() {
                guard directory.resolvingSymlinksInPath().path == directory.path,
                      manager.fileExists(atPath: directory.path) else { continue }
                let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                              options: [.skipsHiddenFiles])
                count += entries.count
                guard count <= 16384 else { throw CocoaError(.fileReadTooLarge) }
                for entry in entries {
                    try Task.checkCancellation()
                    // Foundation can return /private/var children for a /var root.
                    // Compare using the parent's spelling without accepting aliases.
                    let child = directory.appendingPathComponent(entry.lastPathComponent)
                    let kind = child.pathExtension.lowercased()
                    // A resource directory may group a bundled tool one level down.
                    let group = directory.lastPathComponent == "Resources" &&
                        directory.deletingLastPathComponent().path == base.path && kind.isEmpty
                    guard group || ["app", "xpc", "appex", "framework"].contains(kind) else { continue }
                    let flags = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard flags.isDirectory == true, flags.isSymbolicLink != true,
                          child.resolvingSymlinksInPath().path == child.path else { continue }
                    if group {
                        directories.append(child)
                    } else if kind == "framework" {
                        let versions = child.appendingPathComponent("Versions")
                        if manager.fileExists(atPath: versions.path) {
                            let current = versions.appendingPathComponent("Current").resolvingSymlinksInPath()
                            guard current.deletingLastPathComponent().path == versions.path,
                                  manager.fileExists(atPath: current.path) else { continue }
                            queue.append(current)
                        } else { queue.append(child) }
                    } else {
                        guard result.count < 128 else { throw CocoaError(.fileReadTooLarge) }
                        result.append(child)
                        queue.append(child.appendingPathComponent("Contents"))
                    }
                }
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    private static func component(at url: URL, team: String, requirement: SecRequirement) -> ApplicationComponent? {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any],
              fields[kSecCodeInfoTeamIdentifier as String] as? String == team,
              let id = fields[kSecCodeInfoIdentifier as String] as? String, valid(id),
              !id.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter"),
              let plist = fields[kSecCodeInfoPList as String] as? [String: Any],
              let executable = fields[kSecCodeInfoMainExecutable as String] as? URL,
              plist["CFBundleExecutable"] == nil || plist["CFBundleExecutable"] as? String == executable.lastPathComponent
        else { return nil }
        let name = executable.lastPathComponent
        guard !name.isEmpty, name.utf8.count <= 255, !name.contains("/"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              url.resolvingSymlinksInPath().path == url.path,
              executable.resolvingSymlinksInPath().path == url.appendingPathComponent("Contents/MacOS/" + name).path,
              let hash = fields[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return nil }
        let kind = if url.pathComponents.contains("LoginItems") { "login" }
                   else if url.pathComponents.contains("Resources") || url.pathComponents.contains("SharedSupport") { "tool" }
                   else { url.pathExtension.lowercased() }
        return .init(name: name, identifier: id, code: hash, kind: kind,
                     nativeIdentity: .read(code, fields: fields, bundle: url))
    }

    /// A bounded inventory, never a PATH search. In particular /usr/bin/git
    /// is a shared xcode-select shim and has no authority to represent Git.
    static func commandTools() -> [ExternalInstalledApplication] {
        func inspect(_ path: String, _ tool: String, _ label: String) -> ExternalInstalledApplication? {
            let url = URL(fileURLWithPath: path)
            let identifier = "com.apple." + tool
            let rule = "identifier \"" + identifier + "\" and anchor apple"
            var code: SecStaticCode?, requirement: SecRequirement?, info: CFDictionary?
            guard url.resolvingSymlinksInPath().path == path,
                  SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == identifier,
                  let hash = fields[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return nil }
            return .init(displayName: label, signingIdentifier: identifier, bundleIdentifier: nil, location: url,
                         verifiedCode: hash, executableName: tool, nativeIdentity: .init(executable: path, requirement: rule))
        }
        var result = ["curl", "ssh", "rsync", "scp"].compactMap { inspect("/usr/bin/" + $0, $0, $0 + "（命令行）") }
        var git: ExternalInstalledApplication?
        var builds = Set<Data>()
        for (folder, source) in [("/Applications/Xcode.app/Contents/Developer/usr", "Xcode"),
                                 ("/Library/Developer/CommandLineTools/usr", "命令行工具")] {
            guard let executable = inspect(folder + "/bin/git", "git", "Git（命令行）") else { continue }
            for item in [executable, inspect(folder + "/libexec/git-core/git-remote-http", "git-remote-http", "Git HTTPS")].compactMap({ $0 }) {
                guard let hash = item.verifiedCode, builds.insert(hash).inserted else { continue }
                if git == nil { git = item; continue }
                git?.components.append(.init(name: item.displayName + " · " + source, identifier: item.id,
                                            code: hash, kind: "app", nativeIdentity: item.nativeIdentity))
            }
        }
        if let git { result.append(git) }
        return result
    }

    private static func valid(_ value: String) -> Bool {
        (1...255).contains(value.utf8.count) && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                byte == 45 || byte == 46 || byte == 95
        }
    }
}

@MainActor
final class ExternalApplicationSearchModel: ObservableObject {
    enum State { case loading, loaded, timedOut }
    @Published var query = ""
    @Published private(set) var applications: [ExternalInstalledApplication] = []
    private(set) var ambiguousNames = Set<String>()
    @Published private(set) var state: State = .loading
    @Published private(set) var attempt = UUID()

    var results: [ExternalInstalledApplication] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return applications }
        return applications.filter {
            $0.displayName.localizedCaseInsensitiveContains(needle) ||
            $0.signingIdentifier.localizedCaseInsensitiveContains(needle) ||
            ($0.bundleIdentifier?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    func retry() {
        state = .loading
        attempt = UUID()
    }

    func load() async {
        guard state == .loading else { return }
        let current = attempt
        let scan = Task { try await ExternalApplicationCatalog.picker.scan() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(8))
            guard attempt == current, state == .loading else { return }
            state = .timedOut
            scan.cancel()
        }
        defer { deadline.cancel() }
        let result = await withTaskCancellationHandler {
            await scan.result
        } onCancel: {
            scan.cancel()
            deadline.cancel()
        }
        guard !Task.isCancelled, attempt == current, state == .loading else { return }
        guard case .success(let apps) = result else {
            state = .timedOut
            return
        }
        ambiguousNames = Set(Dictionary(grouping: apps, by: \.displayName).filter { $0.value.count > 1 }.keys)
        applications = apps
        state = .loaded
    }
}

struct ExternalAppIcon: View {
    let identifier: String?
    var size: CGFloat = 38
    var body: some View {
        if let identifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: size, height: size)
        } else { SplitIcon(symbol: "app", size: size) }
    }
}

/// Keep selection across searches. Commit the entire set or none of it.
struct ApplicationChoices {
    let saved: Set<String>
    let single: Bool
    private(set) var values: [ExternalInstalledApplication] = []

    mutating func toggle(_ app: ExternalInstalledApplication) {
        guard !saved.contains(app.id) else { return }
        if values.contains(where: { $0.id == app.id }) {
            values.removeAll { $0.id == app.id }
        } else {
            if single { values.removeAll() }
            values.append(app)
        }
    }
}

struct ExternalApplicationPicker: View {
    @StateObject private var search = ExternalApplicationSearchModel()
    @State var choices: ApplicationChoices
    let selected: ([ExternalInstalledApplication]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: "选择应用")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索应用名称或标识", text: $search.query)
                    .textFieldStyle(.plain)
                if !search.query.isEmpty {
                    Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                }
            }
            .padding(10)
            .background(SplitStyle.background, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SplitStyle.separator))
            applicationList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SplitStyle.background, in: .rect(cornerRadius: 10))
            if let failure { SplitNotice(text: failure, warning: true) }
            HStack {
                if !choices.values.isEmpty { Text("已选 \(choices.values.count) 个").foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(choices.single ? "选用" : "添加") {
                    do { try selected(choices.values); dismiss() }
                    catch { failure = RuleListEditor.message(error) }
                }.buttonStyle(SplitPrimaryStyle()).keyboardShortcut(.defaultAction).disabled(choices.values.isEmpty)
            }
        }
        .padding(22).frame(width: 470, height: 460)
        .background(SplitStyle.paper)
        .task(id: search.attempt) { await search.load() }
    }

    @ViewBuilder private var applicationList: some View {
        switch search.state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在查找本机应用…").foregroundStyle(.secondary)
            }
        case .timedOut:
            ContentUnavailableView {
                Label("读取应用列表超时", systemImage: "clock")
            } actions: {
                Button("重试") { search.retry() }
            }
        case .loaded:
            if search.applications.isEmpty {
                ContentUnavailableView {
                    Label("没有找到可选应用", systemImage: "app")
                } actions: {
                    Button("重新查找") { search.retry() }
                }
            } else if search.results.isEmpty {
                ContentUnavailableView("没有匹配的应用", systemImage: "magnifyingglass")
            } else {
                List(search.results) { app in
                    let saved = choices.saved.contains(app.id)
                    let checked = choices.values.contains { $0.id == app.id }
                    Button {
                        choices.toggle(app); failure = nil
                    } label: {
                        HStack(spacing: 11) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.location.path))
                                .resizable().frame(width: 34, height: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                if search.ambiguousNames.contains(app.displayName) {
                                    Text(app.signingIdentifier).font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                            }
                            Spacer()
                            if saved { Text("已在清单里").foregroundStyle(.secondary) }
                            else {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .font(.title2).foregroundStyle(checked ? SplitStyle.tint : .secondary)
                            }
                        }.contentShape(.rect).padding(.vertical, 4)
                    }.buttonStyle(.plain).disabled(saved).help(app.signingIdentifier)
                        .accessibilityValue(saved ? "已在清单里" : checked ? "已选" : "未选")
                }.listStyle(.plain).scrollContentBackground(.hidden).clipShape(.rect(cornerRadius: 10))
            }
        }
    }
}
#endif
