#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Package only the signed product. No submission, installation, registration or activation."""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

import licenses
import regions
from flow_project import ROUTE_SERVICE, service_plist


def checked(*args):
    subprocess.run(list(map(str, args)), check=True, timeout=180)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--identity', required=True)
    args = parser.parse_args()
    app = args.app.absolute()
    if os.geteuid() == 0 or app.is_symlink() or app.name != 'VPN Splitter.app':
        parser.error('Use the signed application as an ordinary user')
    checked('/usr/bin/codesign', '--verify', '--strict', '--deep', app)
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    daemon = app / 'Contents/Library/LaunchDaemons' / (ROUTE_SERVICE + '.plist')
    if (info.get('VPNApplicationSplit') != 'Product1' or
            plistlib.loads(daemon.read_bytes()) != service_plist() or
            not (app / 'Contents/Library/LaunchServices/VPNRouteService').is_file()):
        parser.error('Missing application or service identity')
    try:
        licenses.check(app)
    except (ValueError, KeyError, TypeError):
        parser.error('Missing open source licenses')
    try:
        regions.check(app)
    except (ValueError, KeyError, OSError):
        parser.error('Missing the data of the regions')
    target = app.parent / 'VPN Splitter.dmg'
    if target.exists() or target.is_symlink():
        parser.error('Refusing to replace an existing disk image')
    with tempfile.TemporaryDirectory(dir=app.parent) as temp:
        stage = Path(temp)
        copy = stage / app.name
        checked('/usr/bin/ditto', '--noextattr', '--norsrc', app, copy)
        for item in [copy, *copy.rglob('*')]:
            if item.is_symlink() or not (item.is_dir() or item.is_file()):
                parser.error('Unexpected bundle entry')
            item.chmod(0o755 if item.is_dir() or item.stat().st_mode & 0o111 else 0o644)
        checked('/usr/bin/codesign', '--verify', '--strict', '--deep', copy)
        (stage / 'Applications').symlink_to('/Applications')
        checked('/usr/bin/hdiutil', 'create', '-quiet', '-format', 'UDZO', '-fs', 'HFS+',
                '-volname', 'VPN Splitter', '-srcfolder', stage, target)
    checked('/usr/bin/codesign', '--sign', args.identity, '--timestamp',
            '--identifier', 'io.github.xiaodou997.VPNSplitter.DiskImage', target)
    checked('/usr/bin/codesign', '--verify', '--strict', target)
    checked('/usr/bin/hdiutil', 'verify', '-quiet', target)
    print(target)


if __name__ == '__main__':
    main()
