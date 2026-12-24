# SPDX-License-Identifier: MIT
"""The real run (session, planning, delivery) with doubles for the system, the network and the engine."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).with_name('fixtures')

class RuntimeHostTests(unittest.TestCase):
    def test_actual_host_and_actual_controller(self):
        with tempfile.TemporaryDirectory(prefix='vpnsplitter-runtime-') as temp:
            work = Path(temp)
            def run(args):
                p = subprocess.run(args, capture_output=True, text=True, cwd=work, timeout=120)
                self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
                return p.stdout
            suffix = 'dylib' if sys.platform == 'darwin' else 'so'
            swift = ['swiftc', '-swift-version', '6', '-warnings-as-errors', '-enable-testing', '-I', str(work), '-L', str(work)]
            built = []
            def module(name, files):
                run([*swift, '-D', 'SWIFT_PACKAGE', '-emit-library', '-emit-module', '-module-name', name, *['-l' + n for n in built],
                    *map(str, files), '-o', str(work / ('lib' + name + '.' + suffix))])
                built.append(name)
            def package(name, target=None):
                return sorted((ROOT / 'Packages' / name / 'Sources' / (target or name)).glob('*.swift'))
            for name in ['PolicyCore', 'AppCore', 'ProviderConfiguration', 'ProviderSession', 'ManagedSettings']:
                module(name, package(name))
            flow = ROOT / 'tests/packet_flow/fixtures'
            module('Network', [flow / 'Network.swift'])
            module('NetworkExtension', [FIXTURES / 'NativeRuntimeSystem.swift'])
            module('ManagedSettingsApple', package('ManagedSettings', 'ManagedSettingsApple'))
            module('WireGuardKit', [flow / 'WireGuardModels.swift', flow / 'upstream/TunnelConfiguration+WgQuickConfig.swift',
                flow / 'upstream/String+ArrayConversion.swift', ROOT / 'tools/wireguard/native/SplitterNativeConfiguration.swift',
                FIXTURES / 'NativeRuntimeEngine.swift'])
            native = ROOT / 'integrations/wireguard'
            run([*swift, '-parse-as-library', *['-l' + n for n in built],
                *[str(native / n) for n in ['ManagedPacketFlowSession.swift', 'ManagedWireGuardNativeInput.swift', 'ManagedServerNames.swift']],
                *[str(FIXTURES / n) for n in ['NativeRuntimeDoubles.swift', 'NativeRuntimeHarness.swift']],
                '-Xlinker', '-rpath', '-Xlinker', str(work), '-o', str(work / 'harness')])
            result = run([str(work / 'harness')])
            self.assertIn('runtime-host=PASS scenarios=11', result)
            print(result.strip())

if __name__ == '__main__': unittest.main()
