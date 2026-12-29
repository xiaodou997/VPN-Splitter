# SPDX-License-Identifier: MIT
"""Exercise the actual Swift 6 proxy error block on Foundation's XPC queue."""
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CLIENT = ROOT / 'Packages/ExternalControl/Sources/ExternalControl/RouteService.swift'
HARNESS = Path(__file__).parent / 'fixtures/RouteServiceXPCHarness.swift'


@unittest.skipUnless(sys.platform == 'darwin', 'requires macOS NSXPCConnection')
class RouteServiceXPCTests(unittest.TestCase):
    def test_normal_and_signature_rejected_replies(self):
        with tempfile.TemporaryDirectory(prefix='route-xpc-') as directory:
            source = Path(directory) / 'Probe.swift'
            # Same-file extension keeps exchange private and avoids a production test hook.
            source.write_text(CLIENT.read_text() + '\n' + HARNESS.read_text())
            binary = Path(directory) / 'probe'
            for optimization in ['-Onone', '-O']:
                with self.subTest(optimization=optimization):
                    build = subprocess.run([
                        'swiftc', '-swift-version', '6', '-warnings-as-errors', '-parse-as-library',
                        '-target', platform.machine() + '-apple-macos26.0', optimization, source, '-o', binary,
                    ], capture_output=True, text=True, timeout=60)
                    self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
                    run = subprocess.run([binary], capture_output=True, text=True, timeout=15)
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
