# SPDX-License-Identifier: MIT
"""Offline source/entry tests. Native observation and SwiftUI are NOT executed."""
import ast
import importlib.util
import json
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
PACKAGE = ROOT / 'Packages/ExternalCore'

class ExternalContracts(unittest.TestCase):
    def test_ipv6_site_diagnosis_is_read_only(self):
        probe = (PACKAGE / 'Sources/ExternalCore/ExternalIPv6PathProbe.swift').read_text()
        preview = PACKAGE / 'Sources/ExternalPreview'
        query = (preview / 'SiteQuery.swift').read_text() + (preview / 'SiteDiagnosis.swift').read_text()
        for token in ['socket(AF_INET6, SOCK_DGRAM, 0)', 'getsockname(', 'getifaddrs(', 'IPV6_BOUND_IF']:
            self.assertIn(token, probe)
        for token in ['SOCK_STREAM', 'send(', 'sendto(', 'sendmsg(', 'write(', 'PF_ROUTE',
                      'RTM_ADD', 'RTM_DELETE', 'connect443(', 'URLSession', 'Process()', 'NWConnection(',
                      'UserDefaults', 'write(to:', 'Logger(', 'print(', 'setTunnelNetworkSettings(']:
            self.assertNotIn(token, probe + query)
        self.assertIn('ExternalSystemResolver.siteIPv6', query)
        self.assertIn('case .v6: nil', query)
        self.assertIn('State:/Network/Global/IPv6', (preview / 'NetworkEvents.swift').read_text())

    def test_package_uses_existing_policycore_without_remote_dependencies(self):
        package = json.loads(subprocess.check_output(['swift', 'package', '--package-path', str(PACKAGE), 'dump-package'], text=True, timeout=30))
        dependencies = {Path(d['fileSystem'][0]['path']).resolve() for d in package['dependencies']}
        self.assertEqual(dependencies, {(ROOT / 'Packages/PolicyCore').resolve(), (ROOT / 'Packages/ExternalControl').resolve(),
                                        (ROOT / 'Packages/ExternalFlowWire').resolve(), (ROOT / 'Packages/AppCore').resolve(),
                                        (ROOT / 'Packages/ProviderConfiguration').resolve()})
        core = next(t for t in package['targets'] if t['name'] == 'ExternalCore')
        self.assertEqual(core['dependencies'], [{'byName': ['PolicyCore', None]}])
        self.assertEqual({t['name'] for t in package['targets']}, {'ExternalCore', 'ExternalPreview', 'ExternalCoreTests', 'ExternalPreviewTests',
                                                                          'GuardPrototype', 'GuardPrototypeTests'})
        for item in package['products']:
            if item['name'] != 'GuardPrototype':
                self.assertNotIn('GuardPrototype', item['targets'])
        for target in package['targets']:
            if target['name'] != 'GuardPrototypeTests':
                self.assertNotIn('GuardPrototype', json.dumps(target['dependencies']))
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
        self.assertIn('native_route_table=\\(event.word', source)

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

    def test_opening_the_window_changes_nothing(self):
        # ADR-EX-UI-05. Views only show and pass on; what a press does is decided in SplitProduct.
        ui = PACKAGE / 'Sources/ExternalPreview'
        status = (ui / 'ApplicationSplit.swift').read_text().split('func refreshExtensionStatus() async {')[1].split('var status: String')[0]
        self.assertIn('port.extensionStatus()', status)
        for token in ['register()', 'activate(', 'start(', 'path()', 'scope.send(']:
            self.assertNotIn(token, status)
        home = (ui / 'SplitHome.swift').read_text()
        self.assertEqual(re.findall(r'\.task \{([^}]*)\}', home), [' await product.split.refreshExtensionStatus() '])
        for name in ['SplitHome.swift', 'SplitHero.swift', 'SplitProductApp.swift', 'SplitFork.swift', 'RuleInteraction.swift', 'SplitSummary.swift',
                     'RulePlanManager.swift', 'RuleSimulation.swift', 'OrderedRuleViews.swift']:
            text = (ui / name).read_text()
            for token in ['turnOn(', '.connect(run', 'startVPNTunnel', 'saveToPreferences', 'SecItem', 'URLSession', 'Process()', 'register()']:
                self.assertNotIn(token, text, name)
        # Nothing starts with the app but what the user left on for the next login.
        app = (ui / 'SplitProductApp.swift').read_text()
        self.assertEqual(app.count('product.resume()'), 1)
        # The two entries stay inside explicit menu actions. Starting also checks
        # for a different managed connection before requesting the switch.
        self.assertEqual(app.count('product.turn('), 1)
        self.assertEqual(app.count('product.startFromControl()'), 1)
        self.assertIn('Button(L("开启")) { product.startFromControl() }', app)
        self.assertIn('Button(L("关闭")) { product.turn(.off) }', app)
        self.assertNotIn('product.startFromControl()', home)
        self.assertNotIn('product.turnOff()', home)
        self.assertIn('if value { product.startFromControl() } else { product.turn(.off) }', (ui / 'SplitHero.swift').read_text())
        self.assertEqual(len(re.findall(r'^@main$', '\n'.join(p.read_text() for p in ui.glob('*.swift')), re.M)), 2) # One for each platform.

    def test_a_preview_keeps_away_from_the_data_of_the_product(self):
        ui = PACKAGE / 'Sources/ExternalPreview'
        places = [p.name for p in ui.glob('*.swift') if 'applicationSupportDirectory' in p.read_text()]
        self.assertEqual(places, ['SplitRemoval.swift'])
        self.assertIn('(product ? "" : "Preview.")', (ui / 'SplitRemoval.swift').read_text())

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
