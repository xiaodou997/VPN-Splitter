# SPDX-License-Identifier: MIT
"""Offline lifecycle tests for the route listener, without starting a service."""
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SERVICE = Path('Packages/ExternalExecution/Sources/RouteService/RouteServiceMain.swift')
HARNESS = Path(__file__).parent / 'fixtures/RouteListenerHarness.swift'


def listener_fixture(source):
    peer = source[source.index('private struct RoutePeer:'):source.index('private final class RouteEndpoint:')]
    listener = source[source.index('private final class RouteListener:'):source.index('@main struct RouteServiceMain')]
    return HARNESS.read_text() + '\n' + peer + listener


@unittest.skipUnless(sys.platform == 'darwin', 'requires macOS Swift toolchain')
class RouteListenerTests(unittest.TestCase):
    def test_only_the_current_connection_is_watched(self):
        service = (ROOT / SERVICE).read_text()
        self.assertNotIn('Task.sleep', service.split('@main struct RouteServiceMain')[1])
        with tempfile.TemporaryDirectory(prefix='route-listener-') as directory:
            swift = Path(directory) / 'Listener.swift'
            swift.write_text(listener_fixture(service))
            binary = swift.with_suffix('')
            subprocess.run(['swiftc', '-swift-version', '6', '-O', '-warnings-as-errors',
                            '-target', platform.machine() + '-apple-macos26.0', '-parse-as-library',
                            str(swift), '-o', str(binary)], check=True, timeout=60)
            subprocess.run([binary], check=True, timeout=15)
