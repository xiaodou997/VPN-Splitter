# SPDX-License-Identifier: MIT
import subprocess, unittest, platform, tempfile, plistlib, os, stat
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
UI = ROOT / 'Packages/ExternalCore/Sources/ExternalPreview'

class ApplicationPickerContracts(unittest.TestCase):
    def test_catalog_is_read_only_and_persists_no_path(self):
        source = (UI / 'ExternalApplicationCatalog.swift').read_text()
        for token in ['/Applications', '/System/Applications', '.applicationDirectory',
                      'SecStaticCodeCreateWithPath', 'SecStaticCodeCheckValidity',
                      'kSecCodeInfoIdentifier', 'signingIdentifier']:
            self.assertIn(token, source)
        for token in ['UserDefaults', 'write(to:', 'FileHandle', 'removeItem', 'copyItem', 'moveItem',
                      'NSWorkspace.shared.open', 'URLSession']:
            self.assertNotIn(token, source)
        self.assertNotIn('path:', source.split('struct ExternalInstalledApplication')[1].split('}')[0])

    @unittest.skipUnless(platform.system() == 'Darwin', 'native Foundation/Security test')
    def test_native_candidate_discovery_includes_app_links_without_following_other_links(self):
        source = (UI / 'ExternalApplicationCatalog.swift').read_text().split('@MainActor')[0]
        source = source.replace('#if os(macOS)', '').replace('import SwiftUI', '')
        source += r"""
func L(_ value: String.LocalizationValue) -> String { String(localized: value) }
@main struct CatalogHarness {
    static func main() {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let names = ExternalApplicationCatalog.candidateURLs(in: root).map { $0.lastPathComponent }.sorted()
        precondition(names == ["AppAlias.app", "Plain.app", "Tool.app"], "wrong discovery boundary")
        print("native_candidate_discovery=PASS")
    }
}
"""
        with tempfile.TemporaryDirectory(prefix='external-app-discovery-') as directory:
            root = Path(directory); apps = root / 'Applications'; apps.mkdir()
            for app in [apps / 'Plain.app', apps / 'Utilities/Tool.app', root / 'Elsewhere/Linked.app',
                        root / 'Outside/Hidden.app', apps / '.Hidden.app', apps / 'Plain.app/Contents/Nested.app']:
                (app / 'Contents').mkdir(parents=True, exist_ok=True)
                (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundlePackageType': 'APPL'}))
            (apps / 'AppAlias.app').symlink_to(root / 'Elsewhere/Linked.app', target_is_directory=True)
            os.chflags(apps / 'AppAlias.app', stat.UF_HIDDEN, follow_symlinks=False)
            (apps / '.HiddenAlias.app').symlink_to(root / 'Elsewhere/Linked.app', target_is_directory=True)
            (apps / 'FolderAlias').symlink_to(root / 'Outside', target_is_directory=True)
            swift = root / 'Harness.swift'; binary = root / 'catalog-test'; swift.write_text(source)
            built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-warnings-as-errors',
                '-parse-as-library', str(swift), '-o', str(binary)], capture_output=True, text=True, timeout=60)
            self.assertEqual(built.returncode, 0, built.stderr)
            ran = subprocess.run([str(binary), str(apps)], capture_output=True, text=True, timeout=10)
            self.assertEqual(ran.returncode, 0, ran.stderr)
            self.assertIn('native_candidate_discovery=PASS', ran.stdout)

    @unittest.skipUnless(platform.system() == 'Darwin' and platform.machine() == 'arm64', 'native app identities')
    def test_local_builds_and_unsigned_drafts_are_distinct_from_a_damaged_signature(self):
        source = (UI / 'ExternalApplicationCatalog.swift').read_text().split('@MainActor')[0]
        source = source.replace('#if os(macOS)', '').replace('import SwiftUI', '')
        source += r"""
func L(_ value: String.LocalizationValue) -> String { String(localized: value) }
@main struct LocalBuildHarness {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func read(_ name: String, _ id: String = "org.example.sample") async throws -> ExternalInstalledApplication {
            let item = ExternalInstalledApplication(displayName: "Sample", signingIdentifier: id, bundleIdentifier: id,
                location: root.appendingPathComponent(name + ".app"))
            return try await ExternalApplicationCatalog.shared.verify([item])[0]
        }
        for app in [try await read("Local"), try await read("Linker", "Sample")] {
            precondition(app.problem == nil && app.identity == .localBuild && app.verifiedCode?.count == 20)
            precondition(app.components.isEmpty && app.team == nil)
            precondition(app.nativeIdentity?.requirement.hasPrefix("cdhash ") == true)
        }
        let changed = try await read("Resources")
        precondition(changed.problem == nil && changed.identity == .changedResources && changed.verifiedCode?.count == 20)
        precondition(changed.components.isEmpty && changed.team == nil)
        let draft = try await read("Unsigned")
        precondition(draft.problem == nil && draft.identity == .unsigned && draft.verifiedCode == nil)
        for app in [try await read("Damaged"), try await read("Escaped"),
                    try await read("Own", "io.github.xiaodou997.VPNSplitter.Other")] {
            precondition(app.problem != nil && app.verifiedCode == nil && app.nativeIdentity == nil)
        }
        print("local_builds=PASS")
    }
}
"""
        with tempfile.TemporaryDirectory(prefix='local-app-test-') as directory:
            root = Path(directory)
            for name in ('Local', 'Linker', 'Unsigned', 'Damaged', 'Escaped', 'Own', 'Resources'):
                app = root / (name + '.app')
                exe = app / 'Contents/MacOS/Sample'
                exe.parent.mkdir(parents=True)
                identifier = 'io.github.xiaodou997.VPNSplitter.Other' if name == 'Own' else 'org.example.sample'
                resource = app / 'Contents/Resources/example.txt'
                resource.parent.mkdir()
                resource.write_text('Before')
                info = app / 'Contents/Info.plist'
                info.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier, CFBundleExecutable='Sample',
                                                     CFBundleName='Sample', CFBundlePackageType='APPL')))
                subprocess.run(['xcrun', 'clang', '-x', 'c', '-', '-o', str(exe)], check=True,
                               input=b'int main(void) {return 0;}\n', timeout=30)
                if name == 'Linker':
                    continue
                if name in ('Unsigned', 'Escaped'):
                    subprocess.run(['/usr/bin/codesign', '--remove-signature', str(exe)], check=True, timeout=10)
                    if name == 'Escaped':
                        exe.rename(root / 'outside')
                        exe.symlink_to(root / 'outside')
                else:
                    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', str(app)],
                                   check=True, capture_output=True, timeout=10)
                    if name == 'Resources':
                        resource.write_text('After')
                    if name == 'Damaged':
                        info.write_bytes(info.read_bytes() + b'\n')
            swift = root / 'Local.swift'
            swift.write_text(source)
            binary = root / 'local-test'
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-warnings-as-errors', '-parse-as-library',
                            str(swift), '-o', str(binary)], check=True, timeout=60)
            ran = subprocess.run([str(binary), str(root)], capture_output=True, text=True, timeout=10)
            self.assertEqual(ran.returncode, 0, ran.stderr)
            self.assertIn('local_builds=PASS', ran.stdout)

if __name__ == '__main__':
    unittest.main()
