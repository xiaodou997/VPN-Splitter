# SPDX-License-Identifier: MIT
"""The real run (session, planning, delivery) with doubles for the system, the network and the engine."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
sys.path.insert(0, str(Path(__file__).resolve().parent))
import runtime_modules  # noqa: E402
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
            swift, built, module = runtime_modules.build(work, run)
            flow = runtime_modules.FLOW
            module('WireGuardKit', [flow / 'WireGuardModels.swift', flow / 'upstream/TunnelConfiguration+WgQuickConfig.swift',
                flow / 'upstream/String+ArrayConversion.swift', ROOT / 'tools/wireguard/native/SplitterNativeConfiguration.swift',
                FIXTURES / 'NativeRuntimeEngine.swift'])
            native = ROOT / 'integrations/wireguard'
            run([*swift, '-parse-as-library', *['-l' + n for n in built],
                *[str(native / n) for n in ['ManagedTunnelSession.swift', 'ManagedPacketFlowSession.swift', 'ManagedWireGuardNativeInput.swift', 'ManagedServerNames.swift', 'ManagedSites.swift', 'ManagedNames.swift', 'ManagedTunnelPaths.swift']],
                *[str(FIXTURES / n) for n in ['NativeRuntimeDoubles.swift', 'SiteLookupDouble.swift', 'WildcardPackets.swift', 'NativeRuntimeHarness.swift']],
                '-Xlinker', '-rpath', '-Xlinker', str(work), '-o', str(work / 'harness')])
            result = run([str(work / 'harness')])
            self.assertIn('runtime-host=PASS scenarios=31', result)
            print(result.strip())

if __name__ == '__main__': unittest.main()
