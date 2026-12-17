# SPDX-License-Identifier: MIT
"""Pack the existing PNG renditions into the macOS icon container without resampling."""
from pathlib import Path
import shutil
import struct

ROOT = Path(__file__).resolve().parents[2]


def install_brand(app: Path, development: bool) -> str:
    catalog = ROOT / "apps/macos" / ("LocalDev" if development else "App") / "Assets.xcassets/AppIcon.appiconset"
    resources = app / "Contents/Resources"
    resources.mkdir(mode=0o700)
    entries = []
    for kind, size in [(b"icp4", "16x16"), (b"icp5", "32x32"), (b"ic07", "128x128"),
                       (b"ic08", "256x256"), (b"ic09", "512x512"), (b"ic10", "512x512@2x"),
                       (b"ic11", "16x16@2x"), (b"ic12", "32x32@2x"), (b"ic13", "128x128@2x"),
                       (b"ic14", "256x256@2x")]:
        png = (catalog / f"icon_{size}.png").read_bytes()
        if not png.startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError("icon format")
        entries.append(struct.pack(">4sI", kind, 8 + len(png)) + png)
    data = b"".join(entries)
    filename = "AppIcon.icns"
    (resources / filename).write_bytes(struct.pack(">4sI", b"icns", 8 + len(data)) + data)
    shutil.copyfile(ROOT / "assets/branding/mascot-owl.webp", resources / "mascot-owl.webp")
    return filename
