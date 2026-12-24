# SPDX-License-Identifier: MIT
"""Offline source/entry tests. Native observation and SwiftUI are NOT executed."""
import ast
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = ROOT / 'Packages/ExternalCore'

class ExternalContracts(unittest.TestCase):
    def test_package_uses_existing_policycore_without_remote_dependencies(self):
        package = json.loads(subprocess.check_output(['swift', 'package', '--package-path', str(PACKAGE), 'dump-package'], text=True, timeout=30))
        dependencies = {Path(d['fileSystem'][0]['path']).resolve() for d in package['dependencies']}
        self.assertEqual(dependencies, {(ROOT / 'Packages/PolicyCore').resolve(), (ROOT / 'Packages/ExternalControl').resolve(),
                                        (ROOT / 'Packages/ExternalFlowWire').resolve(), (ROOT / 'Packages/AppCore').resolve(),
                                        (ROOT / 'Packages/ProviderConfiguration').resolve()})
        core = next(t for t in package['targets'] if t['name'] == 'ExternalCore')
        self.assertEqual(core['dependencies'], [{'byName': ['PolicyCore', None]}])
        self.assertEqual({t['name'] for t in package['targets']}, {'ExternalCore', 'ExternalPreview', 'ExternalCoreTests', 'ExternalPreviewTests'})
        source = (PACKAGE / 'Sources/ExternalCore/ExternalPreview.swift').read_text()
        self.assertIn('IPv4PolicyCompiler.compile(', source)
        self.assertIn('defaultAction: .vpn', source)
        self.assertIn('public var canApply: Bool { false }', source)

    def test_native_reader_has_only_fixed_read_only_network_command(self):
        source = (PACKAGE / 'Sources/ExternalCore/ExternalSystemSnapshot.swift').read_text()
        wrapper = (PACKAGE / 'Sources/ExternalPreview/ExternalSystemReader.swift').read_text()
        self.assertIn('ExternalSystemSnapshotReader().capture()', wrapper)
        self.assertNotIn('ExternalExecution', wrapper)
        self.assertEqual(source.count('process.executableURL ='), 1)
        self.assertIn('"/usr/sbin/netstat"', source)
        self.assertIn('process.arguments = ["-rn", "-f", "inet"]', source)
        for token in ['SCDynamicStoreCopyMultiple(', 'SCNetworkInterfaceCopyAll()', 'getifaddrs(', 'O_NONBLOCK', 'changedDuringRead']:
            self.assertIn(token, source)
        for token in ['SCDynamicStoreSet', 'SCPreferencesCommit', 'SecItem', 'startVPNTunnel', 'NETunnelProviderManager', 'URLSession', 'NWConnection', '/sbin/route', '/bin/sh', 'sudo', 'write(to:', 'UserDefaults']:
            self.assertNotIn(token, source)
        # Every window is confirmed by a second read of the same source.
        self.assertEqual(source.count('source.open(now:'), 1)
        self.assertEqual(source.count('source.confirm(table,'), 1)
        native = (PACKAGE / 'Sources/ExternalCore/ExternalNativeRouteTable.swift').read_text()
        self.assertIn('[CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP2, 0]', native)
        for token in ['socket(', 'RTM_ADD', 'RTM_DELETE', 'print(', 'write(to:', 'Logger(']:
            self.assertNotIn(token, native)
        # The log says which reader is in use and nothing about the network.
        self.assertEqual(source.count('Logger('), 1)
        self.assertIn('native_route_table=\\(event.rawValue', source)

    def test_change_subscription_only_listens_and_keeps_a_timer_behind_it(self):
        source = (PACKAGE / 'Sources/ExternalCore/ExternalNetworkChanges.swift').read_text()
        reader = (PACKAGE / 'Sources/ExternalCore/ExternalSystemSnapshot.swift').read_text()
        for token in ['SCDynamicStoreSetNotificationKeys', 'socket(PF_ROUTE, SOCK_RAW, 0)', 'ENOBUFS', 'tally.fail()']:
            self.assertIn(token, source)
        for token in ['write(', 'send(', 'sendto(', 'SCDynamicStoreSetValue', 'SCDynamicStoreRemove', 'SCPreferences',
                      'Process()', 'Logger(', 'print(']:
            self.assertNotIn(token, source)
        # Everything a snapshot takes from the dynamic store must also be watched.
        for key in ['"State:/Network/Global/IPv4"', '"State:/Network/Global/DNS"',
                    '"State:/Network/Service/[^/]+/IPv4"', '"State:/Network/Service/[^/]+/DNS"']:
            self.assertIn(key, reader)
            self.assertIn(key, source)
        for file in [PACKAGE / 'Sources/ExternalPreview/ApplicationSplit.swift',
                     ROOT / 'Packages/ExternalExecution/Sources/RouteService/RouteServiceMain.swift']:
            text = file.read_text()
            self.assertIn('ExternalReviewSchedule(interval:', text)
            self.assertIn('reviews.due(at: now, count:', text)

    def test_manual_preview_event_driven_control_and_stale_ui_is_cleared(self):
        app = (PACKAGE / 'Sources/ExternalPreview/ExternalPreviewApp.swift').read_text()
        navigation = (PACKAGE / 'Sources/ExternalPreview/ExternalNavigationView.swift').read_text()
        # Only the signed app can read extension approval at startup. No
        # watchdog, preview, registration or network change is implied.
        approval = '.task { if ApplicationSplit.available { await split.refreshExtensionStatus() } }'
        self.assertEqual(navigation.count(approval), 1)
        source = app + navigation.replace(approval, '')
        split = (PACKAGE / 'Sources/ExternalPreview/ApplicationSplit.swift').read_text()
        status = split.split('func refreshExtensionStatus() async {')[1].split('var status: String')[0]
        self.assertIn('port.extensionStatus()', status)
        for token in ['register()', 'activate(', 'start(', 'handshake(', 'path()', 'scope.send(']:
            self.assertNotIn(token, status)
        for token in ['.onAppear', '.task {', 'UserDefaults', '@AppStorage', 'write(to:', 'NSPasteboard']:
            self.assertNotIn(token, source)
        for token in ['guard token == id, !Task.isCancelled', 'preview = nil; observation = nil',
                      'guard token == id, observation != nil', 'self.preview = nil; self.observation = nil', 'didSet']:
            self.assertIn(token, app)
        self.assertIn('model.detect(previewRules: true)', navigation)
        self.assertIn('model.detect(previewRules: false)', navigation)
        self.assertIn('ExternalProfilesPanel(profiles: profiles, locked: helper.locksRules || split.locked, applications: ApplicationSplit.available)', navigation)
        self.assertIn('ExternalDetection(model: model, helper: helper, externalSelected: connections.externalSelected)', navigation)
        detector = (PACKAGE / 'Sources/ExternalPreview/ExternalDetection.swift').read_text()
        for token in ['ExternalControl" && hasEmbeddedHelper', 'automaticVPNDetection', 'SCDynamicStoreSetNotificationKeys',
                      'guard automatic && !asleep', 'pending?.cancel()', 'model?.detect(previewRules: false)']:
            self.assertIn(token, detector)
        for token in ['Timer(', 'while ', 'helper.prepare(', 'helper.apply(', 'helper.register(', 'URLSession']:
            self.assertNotIn(token, detector)
        app_target = next(t for t in json.loads(subprocess.check_output(['swift', 'package', '--package-path', str(PACKAGE), 'dump-package'], text=True))['targets'] if t['name']=='ExternalPreview')
        self.assertIn({'byName':['AppCore', None]}, app_target['dependencies'])
        self.assertIn({'byName':['ProviderConfiguration', None]}, app_target['dependencies'])
        connections = (PACKAGE / 'Sources/ExternalPreview/ExternalConnections.swift').read_text()
        self.assertIn('ManagedWireGuardInput.reviewDraft(', connections)
        for token in ['ManagedAppWorkflow', 'readCredentials(', 'startVPNTunnel', 'SecItem', 'saveToPreferences']:
            self.assertNotIn(token, connections)
        self.assertIn('Settings {', app)
        self.assertIn('ExternalFlowBridgeModel', app)
        self.assertIn('flowBridge.reload()', navigation)

    def test_shortcuts_target_only_the_current_document(self):
        ui = PACKAGE / 'Sources/ExternalPreview'
        app = (ui / 'ExternalPreviewApp.swift').read_text()
        for token in ['connections.selected?.rules ?? profiles', 'current.newProfile()', 'current.save()',
                      'current.reload()', 'connections.review()', 'connections.canReview']:
            self.assertIn(token, app)
        navigation = (ui / 'ExternalNavigationView.swift').read_text()
        primary = navigation.split('private func primary()')[1].split('private func preview()')[0]
        self.assertLess(primary.index('connections.review()'), primary.index('helper.prepare(profiles)'))
        self.assertIn('ExternalProfilesPanel(profiles: chosen.rules', navigation)
        detector = (ui / 'ExternalDetection.swift').read_text()
        self.assertIn('guard automatic && !asleep && externalSelected else', detector)

    def test_all_native_sources_parse_for_mac(self):
        sources = sorted((PACKAGE / 'Sources/ExternalPreview').glob('*.swift'))
        sources += [PACKAGE / 'Sources/ExternalCore' / name for name in ['ExternalSystemSnapshot.swift', 'ExternalNativeRouteTable.swift', 'ExternalNetworkChanges.swift']]
        result = subprocess.run(['swiftc', '-frontend', '-parse', '-target', 'arm64-apple-macos26.0', *map(str, sources)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_build_plan_is_separate_local_preview(self):
        path = ROOT / 'tools/external/build.py'
        ast.parse(path.read_text())
        spec = importlib.util.spec_from_file_location('external_build', path)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        args = module.swift_arguments(Path('/tmp/repo with spaces'), Path('/tmp/new run'), '/synthetic sdk')
        self.assertEqual(args[args.index('--product') + 1], 'VPNExternalPreview')
        self.assertIn('/tmp/repo with spaces/Packages/ExternalCore', args)
        self.assertNotIn('run', args)
        for token in ['systemextensionsctl', 'provision', 'entitlements', 'startVPNTunnel', 'security find-identity', 'sudo ']:
            self.assertNotIn(token, path.read_text())
        if sys.platform != 'darwin':
            p = subprocess.run([sys.executable, str(path), 'build'], capture_output=True, timeout=10)
            self.assertEqual(p.returncode, 69)

    def test_dispatch_rejects_extra_arguments_and_preserves_existing_modes(self):
        with tempfile.TemporaryDirectory(prefix='external-dispatch-') as directory:
            root = Path(directory); shutil.copyfile(ROOT / 'dev.sh', root / 'dev.sh')
            folder = root / 'tools/external'; folder.mkdir(parents=True)
            (folder / 'build.py').write_text('import sys\nprint("external " + " ".join(sys.argv[1:]))\n')
            (folder / 'test.sh').write_text('echo external-test\n')
            for relative in ['localdev/build.sh', 'provider/build-runtime.py']:
                p = root / 'tools' / relative; p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text('print("provider")\n' if relative.endswith('.py') else 'echo localdev\n')
            for mode, expected in [('external-run', 'external run'), ('external-build', 'external build'), ('external-test', 'external-test'), ('run', 'localdev'), ('provider-build', 'provider')]:
                p = subprocess.run(['/bin/bash', str(root / 'dev.sh'), mode], capture_output=True, text=True, timeout=10)
                self.assertEqual(p.returncode, 0, p.stderr); self.assertEqual(p.stdout.strip(), expected)
            for mode in ['external-run', 'external-build', 'external-test']:
                p = subprocess.run(['/bin/bash', str(root / 'dev.sh'), mode, '--sign'], capture_output=True, text=True, timeout=10)
                self.assertEqual(p.returncode, 2); self.assertEqual(p.stdout, '')

if __name__ == '__main__': unittest.main()
