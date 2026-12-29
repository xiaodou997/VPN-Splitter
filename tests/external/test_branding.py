# SPDX-License-Identifier: MIT
"""App and preview must ship complete, distinguishable macOS icon sets."""
import json
from pathlib import Path
import struct
import unittest

ROOT = Path(__file__).resolve().parents[2]


class IconTests(unittest.TestCase):
    def dimensions(self, path):
        with path.open('rb') as stream:
            header = stream.read(24)
        self.assertEqual(header[:16], b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR', path)
        return struct.unpack('>II', header[16:24])

    def test_complete_icon_sets_and_distinct_development_badge(self):
        width, height = self.dimensions(ROOT / 'assets/branding/fork-owl.png')
        self.assertEqual(width, height)
        self.assertGreaterEqual(width, 1024)
        paths = {}
        for target in ('App', 'LocalDev'):
            folder = ROOT / 'apps/macos' / target / 'Assets.xcassets/AppIcon.appiconset'
            images = json.loads((folder / 'Contents.json').read_text())['images']
            self.assertEqual(len(images), 10)
            for size in (16, 32, 128, 256, 512):
                for scale in (1, 2):
                    with self.subTest(target=target, size=size, scale=scale):
                        name = f'icon_{size}x{size}' + ('@2x' if scale == 2 else '') + '.png'
                        self.assertIn(dict(idiom='mac', size=f'{size}x{size}', scale=f'{scale}x',
                                           filename=name), images)
                        file = folder / name
                        self.assertEqual(self.dimensions(file), (size * scale, size * scale))
                        if target == 'App':
                            paths[name] = file
                        else:
                            self.assertTrue(file.read_bytes() != paths[name].read_bytes(), name)
