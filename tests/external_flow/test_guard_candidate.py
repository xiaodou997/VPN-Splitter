# SPDX-License-Identifier: MIT
"""Offline build metadata only. No providers, profiles or activation."""
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools/external'))
import flow_project


class GuardCandidateTests(unittest.TestCase):
    def test_candidate_only_and_complete_provider_pair(self):
        for guard in (False, True):
            with tempfile.TemporaryDirectory() as directory:
                project = flow_project.generate(ROOT, Path(directory), applications=True, wireguard=True, guard=guard)
                folder = project.parent
                for side in ('app', 'extension'):
                    info = plistlib.loads((folder / (side + '-Info.plist')).read_bytes())
                    rights = plistlib.loads((folder / (side + '.entitlements')).read_bytes())
                    self.assertEqual(bool(info.get('VPNGuardCandidate')), guard)
                    self.assertEqual('content-filter-provider-systemextension' in
                                     rights['com.apple.developer.networking.networkextension'], guard)
                providers = info['NetworkExtension']['NEProviderClasses']
                for kind, name in [('data', 'GuardDataProvider'), ('packet', 'GuardPacketProvider')]:
                    self.assertEqual(providers.get('com.apple.networkextension.filter-' + kind),
                                     'GuardPrototype.' + name if guard else None)
                self.assertEqual('VPN_GUARD_CANDIDATE' in (project / 'project.pbxproj').read_text(), guard)

    def test_guard_requires_authenticated_extension_channel(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaisesRegex(ValueError, 'E_GUARD_NEEDS_MANAGED_XPC'):
                flow_project.generate(ROOT, Path(directory), applications=True, guard=True)
