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
    var helperCodes: [Data] = []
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
                guard let candidate = Self.inspect(item, verifying: identities) else { continue }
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
        if identities != nil { return Array(verified.values) }
        return bySigningID.values.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.signingIdentifier < $1.signingIdentifier : order == .orderedAscending
        }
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

    private static func inspect(_ url: URL, verifying identities: Set<String>?) -> ExternalInstalledApplication? {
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
        let helpers = identifier == "com.google.Chrome" ?
            chromeCodes(in: url, parent: values, requirement: requirement) : []
        return .init(displayName: name, signingIdentifier: identifier, bundleIdentifier: bundle.bundleIdentifier,
                     location: url, verifiedCode: signedCode, helperCodes: helpers)
    }

    /// Read signed metadata from the current SecStaticCode instead of a Bundle
    /// cached before a browser update. An empty result blocks the whole selection.
    private static func chromeCodes(in url: URL, parent: [String: Any], requirement: SecRequirement) -> [Data] {
        guard let team = parent[kSecCodeInfoTeamIdentifier as String] as? String, team == "EQHXZ8M8AV",
              let info = parent[kSecCodeInfoPList as String] as? [String: Any],
              info["CFBundleIdentifier"] as? String == "com.google.Chrome",
              let version = info["CFBundleShortVersionString"] as? String else { return [] }
        return chromeHelpers(in: url, version: version) { helper, name in
            var code: SecStaticCode?
            var information: CFDictionary?
            guard SecStaticCodeCreateWithPath(helper as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
                  let fields = information as? [String: Any],
                  fields[kSecCodeInfoTeamIdentifier as String] as? String == team,
                  fields[kSecCodeInfoIdentifier as String] as? String == "com.google.Chrome.helper",
                  let plist = fields[kSecCodeInfoPList as String] as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == "com.google.Chrome.helper",
                  plist["CFBundleShortVersionString"] as? String == version,
                  plist["CFBundleExecutable"] as? String == name,
                  let executable = fields[kSecCodeInfoMainExecutable as String] as? URL,
                  executable.resolvingSymlinksInPath().path == helper.appendingPathComponent("Contents/MacOS/" + name).path
            else { return nil }
            return fields[kSecCodeInfoUnique as String] as? Data
        }
    }

    static func chromeHelpers(in url: URL, version: String, verify: (URL, String) -> Data?) -> [Data] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard version.utf8.count < 64, parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return [] }
        let framework = url.resolvingSymlinksInPath().appendingPathComponent("Contents/Frameworks/Google Chrome Framework.framework")
        let expected = framework.appendingPathComponent("Versions/" + version + "/Helpers")
        let active = framework.appendingPathComponent("Helpers").resolvingSymlinksInPath()
        guard active.path == expected.path,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: active.path) else { return [] }
        var codes: [Data] = []
        for name in ["Google Chrome Helper", "Google Chrome Helper (Aperitif)"] {
            let file = name + ".app"
            guard entries.contains(file) else { continue }
            let helper = active.appendingPathComponent(file)
            guard helper.resolvingSymlinksInPath().path == helper.path,
                  let code = verify(helper, name) else { return [] }
            codes.append(code)
        }
        return codes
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
    var body: some View {
        if let identifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 34, height: 34)
        } else { SplitIcon(symbol: "app") }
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

import ExternalCore

extension ApplicationChoices {
    static func additions(_ selection: [ExternalInstalledApplication], existing: [ExternalSavedRule]) throws -> [ExternalSavedRule] {
        guard !selection.isEmpty else { throw RuleInputError.empty }
        guard selection.count + existing.count <= 64 else { throw RuleInputError.tooMany }
        var known = Set(existing.compactMap(\.applicationIdentifier))
        return try selection.map { app in
            guard known.insert(app.signingIdentifier).inserted else { throw RuleInputError.duplicate }
            return try ExternalSavedRule(kind: .application, target: app.displayName,
                                         applicationIdentifier: app.signingIdentifier, enabled: false).validated()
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
                Button("保存选择") {
                    do { try selected(choices.values); dismiss() }
                    catch { failure = (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "无法保存，请重新选择应用。" }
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
                            if saved { Text("已保存").foregroundStyle(.secondary) }
                            else {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                                    .font(.title2).foregroundStyle(checked ? SplitStyle.tint : .secondary)
                            }
                        }.contentShape(.rect).padding(.vertical, 4)
                    }.buttonStyle(.plain).disabled(saved).help(app.signingIdentifier)
                        .accessibilityValue(saved ? "已保存" : checked ? "已选" : "未选")
                }.listStyle(.plain).scrollContentBackground(.hidden).clipShape(.rect(cornerRadius: 10))
            }
        }
    }
}
#endif
