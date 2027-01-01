# SPDX-License-Identifier: MIT
"""Offline audit of the manually selected v1 website groups against a pinned checkout."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
NOTICE = ROOT / "third-party/geosite"
SOURCES = """bilibili bilibili-cdn douyin xiaohongshu iqiyi youku kuaishou tencent tencent-tme
             alibaba jd zhihu douban sina baidu netease openai google""".split()


def verify(checkout: Path):
    lock = json.loads((NOTICE / "build-lock.json").read_text())
    def git(*args):
        return subprocess.check_output(["git", "-C", str(checkout), *args])
    if git("rev-parse", "HEAD").decode().strip() != lock["revision"]:
        raise ValueError("unexpected domain-list-community revision")
    if git("show", "HEAD:LICENSE") != (NOTICE / "LICENSE.reference").read_bytes():
        raise ValueError("license mismatch")
    lines = set()
    for item in SOURCES:
        for line in git("show", "HEAD:data/" + item).decode().splitlines():
            parts = line.partition("#")[0].split()
            if parts:
                lines.add(parts[0])
    source = (ROOT / "Packages/ExternalCore/Sources/ExternalCore/GeoSite.swift").read_text()
    entries = re.findall(r'"([a-z0-9-]+(?:\.[a-z0-9-]+)+)"', source)
    exact = set(re.findall(r'exact: \["([^"]+)"\]', source))
    if len(entries) != lock["entries"] or len(exact) != lock["exact"]:
        raise ValueError("review catalog size and exact names")
    for name in entries:
        # Narrow two parent suffixes to music services, never broaden them.
        key = {"music.126.net": "126.net", "music.163.com": "163.com"}.get(name, name)
        if (("full:" if name in exact else "") + key) not in lines:
            raise ValueError("unverified entry: " + name)
    print(f"verified {len(entries)} entries including {len(exact)} exact hosts")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
