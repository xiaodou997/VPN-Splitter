#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Export the full-bleed owl for macOS. No downloads or third-party packages."""
import argparse
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
BRANDING = ROOT / "assets/branding"


def export(catalog, name, original, entries, *, development=False):
    folder = ROOT / "apps/macos" / catalog / "Assets.xcassets"
    target = folder / name
    target.mkdir(parents=True, exist_ok=True)
    contents = {"images": entries, "info": {"version": 1, "author": "xcode"}}
    command = ["xcrun", "swift", str(Path(__file__).with_name("export.swift")),
               str(BRANDING / original), "dev" if development else "main"]
    for entry in entries:
        points = int(entry.get("size", "128x128").split("x")[0])
        pixels = points * int(entry["scale"][:-1])
        command.extend([str(pixels), str(target / entry["filename"])])
    subprocess.run(command, check=True)
    (target / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
    print(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--include-mascot", action="store_true", help="Also export the independent in-app illustration")
    args = parser.parse_args()
    entries = []
    for points in (16, 32, 128, 256, 512):
        size = f"{points}x{points}"
        for scale, suffix in [("1x", ""), ("2x", "@2x")]:
            entries.append({"size": size, "idiom": "mac", "filename": f"icon_{size}{suffix}.png", "scale": scale})
    for catalog in ("App", "LocalDev"):
        export(catalog, "AppIcon.appiconset", "fork-owl.png", entries, development=catalog == "LocalDev")
    if args.include_mascot:
        export("App", "BrandMascot.imageset", "mascot-owl.webp", [
            {"idiom": "universal", "filename": f"mascot-owl-{128 * scale}.png", "scale": f"{scale}x"}
            for scale in (1, 2, 3)
        ])


if __name__ == "__main__":
    main()
