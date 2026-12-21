# SPDX-License-Identifier: MIT
"""Generated build graph and product-only controls. No signing or system access."""
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / 'tools/provider'
spec = importlib.util.spec_from_file_location('runtime_project', TOOLS / 'runtime_project.py')
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)


class UnifiedProjectTests(unittest.TestCase):
    def test_both_variants_embed_only_the_shared_window_and_matching_daemon(self):
        generator = runtime.load_generator(ROOT)
        for trial in [False, True]:
            with self.subTest(trial=trial), tempfile.TemporaryDirectory(prefix='single host ') as directory:
                run = Path(directory)
                (run / 'VPNExternalHelper').write_bytes(b'synthetic')
                (run / 'io.github.xiaodou997.VPNSplitter.ExternalHelper.v2.plist').write_bytes(b'synthetic')
                project = runtime.generate(ROOT, run, generator, unified=True, trial=trial)
                objects = json.loads((project.parent / 'project-objects.json').read_text())['objects']
                get = lambda label: objects[generator.ident(label)]
                app = get('app.target')
                files = {Path(objects[objects[key]['fileRef']]['path']).name for key in get('app.sources')['files']}
                self.assertEqual(files, {p.name for p in (ROOT / 'Packages/ExternalCore/Sources/ExternalPreview').glob('*.swift')})
                self.assertTrue({'ExternalPreviewApp.swift', 'UnifiedTunnel.swift', 'UnifiedTunnelPanel.swift'} <= files)
                self.assertFalse({'SpikeController.swift', 'VPNSplitterApp.swift', 'ManagedConfigurationView.swift'} & files)
                phases = [objects[k] for k in app['buildPhases']]
                destinations = {p.get('dstPath', '').split('/')[-1] for p in phases}
                self.assertTrue({'LaunchServices', 'LaunchDaemons', 'SystemExtensions'} <= destinations)
                self.assertFalse(any(p['isa'] == 'PBXShellScriptBuildPhase' for p in phases))
                for role in ('app', 'tunnel'):
                    settings = get(role+'.Release')['buildSettings']
                    info = plistlib.loads(Path(settings['INFOPLIST_FILE']).read_bytes())
                    self.assertEqual(info['VPNUnifiedHost'], 'P2Trial' if trial else 'P2Review')
                    self.assertIs(info['VPNUnifiedTrial'], trial)
                    self.assertTrue(info['VPNPacketFlowRuntime'])
                    self.assertEqual(settings['CURRENT_PROJECT_VERSION'], '5')
                self.assertIn('VPN_UNIFIED_HOST', get('app.Release')['buildSettings']['SWIFT_ACTIVE_COMPILATION_CONDITIONS'])

    def test_unsigned_or_standalone_trial_is_refused_before_compilation(self):
        for flags in (['--unified'], ['--sign'], []):
            p = subprocess.run([sys.executable, '-B', str(TOOLS/'build-runtime.py'), *flags, '--route-trial'],
                               capture_output=True, text=True, timeout=20)
            self.assertEqual(p.returncode, 2)
            self.assertIn('--route-trial requires --unified --sign', p.stderr)

    def test_no_installation_and_no_network_actions_in_product_builder(self):
        source = (TOOLS/'unified.py').read_text()
        for forbidden in ['systemextensionsctl', 'startVPNTunnel', '/usr/bin/open', 'sudo ', 'launchctl', 'register()']:
            self.assertNotIn(forbidden, source)
        self.assertIn('VPN_UNIFIED_HELPER', source)
        self.assertIn('info[VPNUnifiedHost]', source)
        self.assertIn('NEMachServiceName', source)
        self.assertIn('verify-bundle.py', source)

    def test_daemon_requirements_pin_the_matching_app_generation(self):
        directory = ROOT / 'Packages/ExternalControl/Sources/ExternalControl'
        with tempfile.TemporaryDirectory(prefix='unified-id-') as temp:
            harness = Path(temp) / 'Peer.swift'
            harness.write_text('''
import Foundation
@main struct Peer {
    static func main() throws {
        let app = try ExternalControlIdentity.requirement(team: "TEST012345", helper: false)
        let daemon = try ExternalControlIdentity.requirement(team: "TEST012345", helper: true)
        #if os(macOS)
        _ = try ExternalControlIdentity.compiledRequirement(app)
        _ = try ExternalControlIdentity.compiledRequirement(daemon)
        #endif
        print(app)
        print(daemon)
    }
}
''')
            for trial in [True, False]:
                binary = Path(temp) / 'peer'
                args = ['swiftc', '-parse-as-library', '-swift-version', '6', '-warnings-as-errors',
                        '-DVPN_UNIFIED_HELPER', str(directory/'ExternalControlIdentity.swift'),
                        str(directory/'ExternalControlWire.swift'), str(harness), '-o', str(binary)]
                if sys.platform == 'darwin':
                    import platform
                    args += ['-target', platform.machine() + '-apple-macos26.0']
                if trial:
                    args.append('-DEXTERNAL_HELPER_ROUTE_TRIAL')
                subprocess.run(args, check=True, timeout=90)
                app, daemon = subprocess.check_output([str(binary)], text=True, timeout=10).splitlines()
                self.assertIn('identifier "io.github.xiaodou997.VPNSplitter"', app)
                self.assertIn('info[VPNUnifiedHost] = "' + ('P2Trial' if trial else 'P2Review') + '"', app)
                self.assertNotIn('ExternalControl', app)
                self.assertIn('identifier "io.github.xiaodou997.VPNSplitter.UnifiedHelper"', daemon)
                self.assertIn('get-task-allow', app)
                self.assertIn('TEST012345', daemon)
