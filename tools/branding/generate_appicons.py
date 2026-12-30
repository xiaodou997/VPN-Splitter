#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Render the macOS app icons from the same SwiftUI drawing as the home window."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
UI = ROOT / "Packages/ExternalCore/Sources/ExternalPreview"
TOOLS = ROOT / "tools/branding"


def export(renderer, catalog, *, mascot=False):
    target = ROOT / "apps/macos" / catalog / "Assets.xcassets" / (
        "BrandMascot.imageset" if mascot else "AppIcon.appiconset")
    # The asset catalog declares the supported sizes and filenames for Xcode.
    entries = json.loads((target / "Contents.json").read_text())["images"]
    source = ROOT / "assets/branding/mascot-owl.webp" if mascot else "-"
    command = [renderer, "dev" if catalog == "LocalDev" else "main", source]
    for entry in entries:
        points = 128 if mascot else int(entry["size"].split("x")[0])
        pixels = points * int(entry["scale"][:-1])
        command.extend([str(pixels), target / entry["filename"]])
    subprocess.run(command, check=True)
    print(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--include-mascot", action="store_true", help="Also export the independent in-app illustration")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="owl-icon-") as folder:
        renderer = Path(folder) / "render"
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                        UI / "ExternalDesign.swift", UI / "PerchedOwl.swift", TOOLS / "OwlIcon.swift",
                        TOOLS / "export.swift", "-o", renderer], check=True)
        for catalog in ("App", "LocalDev"):
            export(renderer, catalog)
        if args.include_mascot:
            export(renderer, "App", mascot=True)


if __name__ == "__main__":
    main()
