// SPDX-License-Identifier: MIT
#if os(macOS)
import Foundation
import Security
import SwiftUI

struct ExternalInstalledApplication: Identifiable, Hashable, Sendable {
    enum Identity: String, Sendable {
        case developer, localBuild, changedResources, unsigned
        var needsPin: Bool { self == .localBuild || self == .changedResources }
    }
    var id: String { signingIdentifier }
    let displayName: String
    let signingIdentifier: String
    let bundleIdentifier: String?
    let location: URL
    var verifiedCode: Data? = nil
    var team: String? = nil
    var components: [ApplicationComponent] = []
    var version: String? = nil
    var command = false
    var auxiliary: Bool {
        let value = displayName.lowercased()
        return ["url handler", " launcher", " updater", " helper", "启动器", "更新器"].contains { value.hasSuffix($0) }
    }
    var problem: String? = nil
    var excluded = 0
    var executableName: String? = nil
    var nativeIdentity: NativeRuleIdentity? = nil
    var identity: Identity = .developer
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
        var found: [URL: ExternalInstalledApplication] = [:]
        for root in roots where manager.fileExists(atPath: root.path) {
            for item in Self.candidateURLs(in: root) {
                try Task.checkCancellation()
                guard let candidate = try Self.inspect(item, verifying: identities) else { continue }
                found[candidate.location.resolvingSymlinksInPath()] = candidate
            }
        }
        for tool in Self.commandTools() where identities?.contains(tool.id) != false {
            found[tool.location] = tool
        }
        for tool in try Self.developerTools(verifying: identities) {
            found[tool.location] = tool
        }
        return found.values.sorted { $0.location.path < $1.location.path }
    }

    // Only check visible choices. Saving and starting both enumerate the roots again.
    func verify(_ entries: [ExternalInstalledApplication]) throws -> [ExternalInstalledApplication] {
        var result: [ExternalInstalledApplication] = []
        for item in entries {
            try Task.checkCancellation()
            if item.command {
                if let spec = Tool.all.first(where: { $0.identifier == item.id }) {
                    result.append(Self.command(item.location, spec, verify: true))
                } else { result.append(item) }
            } else if let app = try Self.inspect(item.location, verifying: [item.id]) {
                result.append(app)
            } else { throw CocoaError(.fileReadUnknown) }
        }
        return result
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

        var staticCode: SecStaticCode?, information: CFDictionary?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        if status == errSecSuccess, let staticCode {
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        }
        let values = information as? [String: Any] ?? [:]
        guard let identifier = values[kSecCodeInfoIdentifier as String] as? String ?? bundle.bundleIdentifier,
              valid(identifier), identities?.contains(identifier) != false else { return nil }
        let team = values[kSecCodeInfoTeamIdentifier as String] as? String
        var app = ExternalInstalledApplication(displayName: name, signingIdentifier: identifier,
            bundleIdentifier: bundle.bundleIdentifier, location: url, team: team)
        app.version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if app.version?.utf8.count ?? 0 > 80 { app.version = nil }
        if identifier.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") {
            app.problem = L("不能选择 VPN Splitter 自身")
            return app
        }
        guard identities != nil else { return app }
        var requirement: SecRequirement?
        guard status == errSecSuccess, let staticCode,
              SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement else {
            app.problem = L("应用包未通过签名验证")
            return app
        }
        let validation = SecStaticCodeCheckValidity(staticCode, [], requirement)
        guard validation == errSecSuccess,
              values[kSecCodeInfoIdentifier as String] as? String == identifier,
              let signedCode = values[kSecCodeInfoUnique as String] as? Data, signedCode.count == 20 else {
            return localApplication(app, bundle: bundle, code: staticCode, fields: values, validation: validation)
        }
        app.verifiedCode = signedCode
        app.executableName = (values[kSecCodeInfoMainExecutable as String] as? URL)?.lastPathComponent
        app.nativeIdentity = .read(staticCode, fields: values, bundle: url)
        guard let team, !team.isEmpty else { return app }
        let candidates: [URL]
        do { candidates = try nestedBundles(in: url) }
        catch is CancellationError { throw CancellationError() }
        catch {
            app.verifiedCode = nil
            app.problem = L("无法完整读取应用组件")
            return app
        }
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

    /// A verified main executable can identify a single build, never the developer or its helpers.
    private static func localApplication(_ item: ExternalInstalledApplication, bundle: Bundle, code: SecStaticCode,
                                         fields: [String: Any], validation: OSStatus) -> ExternalInstalledApplication {
        var app = item
        app.problem = L("应用包未通过签名验证")
        let root = item.location.resolvingSymlinksInPath()
        guard (try? item.location.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let executable = bundle.executableURL,
              let name = bundle.infoDictionary?["CFBundleExecutable"] as? String,
              !name.isEmpty, name == executable.lastPathComponent, !name.contains("/"),
              executable.resolvingSymlinksInPath().path == root.appendingPathComponent("Contents/MacOS/" + name).path,
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path),
              bundle.bundleIdentifier?.lowercased().hasPrefix("io.github.xiaodou997.vpnsplitter") != true
        else { return app }
        app.executableName = name
        app.team = nil
        if validation == errSecCSUnsigned, fields[kSecCodeInfoUnique as String] == nil,
           bundle.bundleIdentifier == item.id {
            app.identity = .unsigned
            app.problem = nil
            return app
        }

        let resourceErrors = [errSecCSBadResource, errSecCSResourceDirectoryFailed]
        guard validation == errSecCSReqFailed || resourceErrors.contains(validation),
              fields[kSecCodeInfoIdentifier as String] as? String == item.id,
              let binary = fields[kSecCodeInfoMainExecutable as String] as? URL,
              binary.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path,
              let hash = fields[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else { return app }
        let exact = "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
        var pin: SecRequirement?
        guard SecRequirementCreateWithString(exact as CFString, [], &pin) == errSecSuccess, let pin else { return app }
        let result = SecStaticCodeCheckValidity(code, [], pin)
        if result == errSecSuccess, validation == errSecCSReqFailed {
            app.identity = .localBuild
        } else {
            // The linker's implicit signature only covers the executable. Changed sealed
            // resources require a distinct warning and cannot inherit an earlier approval.
            let flags = (fields[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
            let implicit = result == errSecCSResourcesNotFound && validation == errSecCSReqFailed &&
                SecCodeSignatureFlags(rawValue: flags).contains([.adhoc, .linkerSigned])
            guard implicit || resourceErrors.contains(result),
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), pin) == errSecSuccess
            else { return app }
            app.identity = implicit ? .localBuild : .changedResources
        }
        app.verifiedCode = hash
        app.nativeIdentity = .init(executable: executable.resolvingSymlinksInPath().path, requirement: exact)
        app.problem = nil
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
                         verifiedCode: hash, command: true, executableName: tool, nativeIdentity: .init(executable: path, requirement: rule))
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

    struct Tool: Sendable {
        let name, title, identifier, team: String
        static let all = [
            Tool(name: "claude", title: "Claude Code（命令行）", identifier: "com.anthropic.claude-code", team: "Q6L2SF6YDW"),
            Tool(name: "codex", title: "Codex CLI", identifier: "codex", team: "2DC432GLL2")
        ]
    }

    // Only known entry points. Resolve the active Homebrew or native install, never
    // enumerate old releases. A script, redirect to another tool or ad-hoc build fails.
    private static func developerTools(verifying ids: Set<String>?) throws -> [ExternalInstalledApplication] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [home.appendingPathComponent(".local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
                     URL(fileURLWithPath: "/usr/local/bin")]
        var entries: [ExternalInstalledApplication] = []
        for spec in Tool.all where ids?.contains(spec.identifier) != false {
            var seen = Set<URL>()
            for root in roots {
                try Task.checkCancellation()
                let target = root.appendingPathComponent(spec.name).resolvingSymlinksInPath()
                guard seen.insert(target).inserted, FileManager.default.isExecutableFile(atPath: target.path),
                      (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                entries.append(command(target, spec, verify: ids != nil))
            }
        }
        return entries
    }

    private static func command(_ url: URL, _ spec: Tool, verify: Bool) -> ExternalInstalledApplication {
        var item = ExternalInstalledApplication(displayName: spec.title, signingIdentifier: spec.identifier,
            bundleIdentifier: nil, location: url, team: spec.team, command: true, executableName: spec.name)
        guard verify else { return item }
        let rule = "anchor apple generic and identifier \"\(spec.identifier)\" and certificate leaf[subject.OU] = \"\(spec.team)\""
        var code: SecStaticCode?, requirement: SecRequirement?, info: CFDictionary?
        guard url.resolvingSymlinksInPath().path == url.path,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any], fields[kSecCodeInfoIdentifier as String] as? String == spec.identifier,
              fields[kSecCodeInfoTeamIdentifier as String] as? String == spec.team,
              let binary = fields[kSecCodeInfoMainExecutable as String] as? URL,
              binary.resolvingSymlinksInPath().path == url.path,
              let hash = fields[kSecCodeInfoUnique as String] as? Data, hash.count == 20 else {
            item.problem = L("未找到可核验的官方命令行程序")
            return item
        }
        item.verifiedCode = hash
        item.nativeIdentity = .init(executable: url.path, requirement: rule)
        return item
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
    enum Filter: String, CaseIterable { case all = "全部", desktop = "桌面应用", command = "命令行工具" }
    @Published var filter = Filter.all
    @Published var query = ""
    @Published private(set) var checked: [String: ApplicationFamily] = [:]
    private var candidates: [String: [ExternalInstalledApplication]] = [:]

    func check(_ app: ExternalInstalledApplication) async {
        guard checked[app.id] == nil, let group = candidates[app.id] else { return }
        let current = attempt
        do {
            let verified = try await ExternalApplicationCatalog.picker.verify(group)
            guard !Task.isCancelled, current == attempt, checked[app.id] == nil else { return }
            checked[app.id] = ApplicationFamily(verified)
        } catch {
            guard !Task.isCancelled, current == attempt, checked[app.id] == nil else { return }
            var invalid = app
            invalid.problem = L("读取失败，请重新查找")
            checked[app.id] = ApplicationFamily([invalid])
        }
    }

    func detail(_ app: ExternalInstalledApplication) -> String {
        guard let family = checked[app.id] else { return L("正在核验…") }
        if let issue = family.problem { return issue }
        switch family.first.identity {
        case .localBuild: return L("本地构建 · 需确认")
        case .changedResources: return L("资源异常 · 需确认")
        case .unsigned: return L("无签名 · 规则将停用")
        case .developer: break
        }
        let summary = family.multiple ? L("可用 · \(family.builds.count) 个版本") : L("可用")
        if ambiguousNames.contains(app.displayName) { return summary + " · " + app.id }
        return summary
    }

    @Published private(set) var applications: [ExternalInstalledApplication] = []
    private(set) var ambiguousNames = Set<String>()
    @Published private(set) var state: State = .loading
    @Published private(set) var attempt = UUID()

    var results: [ExternalInstalledApplication] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return applications.filter { app in
            guard filter == .all || app.command == (filter == .command) else { return false }
            if needle.isEmpty { return app.command || !app.auxiliary }
            return candidates[app.id]?.contains {
                $0.displayName.localizedCaseInsensitiveContains(needle) ||
                $0.id.localizedCaseInsensitiveContains(needle) ||
                ($0.bundleIdentifier?.localizedCaseInsensitiveContains(needle) ?? false)
            } == true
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
        checked = [:]
        candidates = Dictionary(grouping: apps, by: \.id)
        applications = candidates.values.compactMap { ApplicationFamily.candidates($0).first }.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        ambiguousNames = Set(Dictionary(grouping: applications, by: \.displayName).filter { $0.value.count > 1 }.keys)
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

#endif
