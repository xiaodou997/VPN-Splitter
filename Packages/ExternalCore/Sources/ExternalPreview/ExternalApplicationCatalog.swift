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
    var chromeHelperCode: Data? = nil
}

enum ExternalApplicationCatalogError: Error {
    case scanFailed
}

/// Read-only app discovery for rule authoring. It scans only standard Applications
/// roots, never app containers/data, and returns no filesystem path to the rule store.
actor ExternalApplicationCatalog {
    static let shared = ExternalApplicationCatalog()

    func scan(verifying identities: Set<String>? = nil) throws -> [ExternalInstalledApplication] {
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
                if item.pathExtension.caseInsensitiveCompare("app") == .orderedSame { candidates.insert(item) }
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
        let signedCode = values[kSecCodeInfoUnique as String] as? Data
        var requirement: SecRequirement?
        if identities != nil {
            guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
                  requirement != nil else { return nil }
        }
        guard SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess else { return nil }
        let signed = requirement != nil
        var companion: Data?
        if signed && identifier == "com.google.Chrome" {
            companion = chromeCode(in: url, bundle: bundle, parent: values)
        }
        return .init(displayName: name, signingIdentifier: identifier, bundleIdentifier: bundle.bundleIdentifier,
                     location: url, verifiedCode: signed ? signedCode : nil, chromeHelperCode: companion)
    }

    private static func chromeCode(in url: URL, bundle: Bundle, parent: [String: Any]) -> Data? {
        guard bundle.bundleIdentifier == "com.google.Chrome",
              let team = parent[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              version.split(separator: ".", omittingEmptySubsequences: false).count == 4,
              version.split(separator: ".").count == 4, version.utf8.count < 64,
              version.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) else { return nil }
        let root = url.resolvingSymlinksInPath()
        let framework = root.appendingPathComponent("Contents/Frameworks/Google Chrome Framework.framework")
        let relative = "Helpers/Google Chrome Helper.app"
        let expected = framework.appendingPathComponent("Versions/" + version + "/" + relative)
        let active = framework.appendingPathComponent(relative).resolvingSymlinksInPath()
        guard active.path == expected.path, let helper = Bundle(url: active),
              helper.bundleIdentifier == "com.google.Chrome.helper",
              helper.infoDictionary?["CFBundleShortVersionString"] as? String == version else { return nil }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var information: CFDictionary?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCreateWithPath(active as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let fields = information as? [String: Any],
              fields[kSecCodeInfoTeamIdentifier as String] as? String == team,
              fields[kSecCodeInfoIdentifier as String] as? String == "com.google.Chrome.helper" else { return nil }
        return fields[kSecCodeInfoUnique as String] as? Data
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
    @Published var query = ""
    @Published private(set) var applications: [ExternalInstalledApplication] = []
    private(set) var ambiguousNames = Set<String>()
    @Published private(set) var loading = false
    @Published private(set) var message = "正在读取本机应用列表…"

    var results: [ExternalInstalledApplication] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Array(applications.prefix(80)) }
        return Array(applications.filter {
            $0.displayName.localizedCaseInsensitiveContains(needle) ||
            $0.signingIdentifier.localizedCaseInsensitiveContains(needle) ||
            ($0.bundleIdentifier?.localizedCaseInsensitiveContains(needle) ?? false)
        }.prefix(80))
    }

    func load() {
        guard !loading, applications.isEmpty else { return }
        loading = true
        Task { @MainActor [self] in
            defer { loading = false }
            do {
                applications = try await ExternalApplicationCatalog.shared.scan()
                ambiguousNames = Set(Dictionary(grouping: applications, by: \.displayName).filter { $0.value.count > 1 }.keys)
                message = applications.isEmpty ? "没有找到可用的已签名应用。" : "找到 \(applications.count) 个可选择应用。"
            } catch {
                message = "无法读取应用列表；没有修改规则或网络。"
            }
        }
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
    var applicationTrial = false
    let selected: ([ExternalInstalledApplication]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SplitHeading(symbol: "square.grid.2x2", title: "选择应用")
            TextField("搜索应用名称", text: $search.query).textFieldStyle(.roundedBorder).controlSize(.large)
            if search.loading { ProgressView(search.message) }
            else if search.results.isEmpty {
                ContentUnavailableView(search.applications.isEmpty ? search.message : "没有找到匹配的应用",
                                       systemImage: "magnifyingglass")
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
                }.listStyle(.inset).clipShape(.rect(cornerRadius: 12))
            }
            SplitNotice(text: failure ?? (applicationTrial ? "保存后，请打开要直连的应用开关，再核对本次选择。" : "保存后可在“应用”中查看。目前还不能按应用分流。"), warning: failure != nil)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存选择（\(choices.values.count)）") {
                    do { try selected(choices.values); dismiss() }
                    catch { failure = (error as? RuleInputError)?.message ?? (error as? ExternalProfileError)?.message ?? "无法保存，请重新选择应用。" }
                }.buttonStyle(SplitPrimaryStyle()).disabled(choices.values.isEmpty)
            }
        }
        .padding(24).frame(width: 470, height: 520)
        .task { search.load() }
    }
}
#endif
