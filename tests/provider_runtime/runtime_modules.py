# SPDX-License-Identifier: MIT
"""The packages a run is made of, built once with a double in place of NetworkExtension."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).with_name('fixtures')
FLOW = ROOT / 'tests/packet_flow/fixtures'


def build(work, run):
    """Returns the compiler call, the names of the modules made so far, and a function that adds one."""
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
    module('Network', [FLOW / 'Network.swift'])
    module('NetworkExtension', [FIXTURES / 'NativeRuntimeSystem.swift'])
    module('ManagedSettingsApple', package('ManagedSettings', 'ManagedSettingsApple'))
    return swift, built, module
