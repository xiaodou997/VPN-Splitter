# SPDX-License-Identifier: MIT
"""PERF-16. Compare both OpenVPN bridges against one local server build."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

import loopback

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "tools/openvpn"))
import engine  # noqa: E402

BASE = "c7cc133fefb50b83fa9c09c916ca5cbe95521cd9"


def past(name):
    return subprocess.check_output(["git", "show", f"{BASE}:{name}"], cwd=ROOT)


def clients(work, modules):
    # Compile the pinned old C++ bridge as well as the old Swift adapter.
    # Never reuse the new submit API to represent the pre-series path.
    if past("third-party/openvpn/build-lock.json") != engine.LOCK_PATH.read_bytes():
        raise ValueError("different engine revisions")
    current = engine.prepare(False, tests=True)
    bridge = work / "bridge"
    bridge.mkdir()
    for suffix in ("h", "cpp"):
        name = "splitter-openvpn." + suffix
        (bridge / name).write_bytes(past("tools/openvpn/bridge/" + name))
    with patch.object(engine, "BRIDGE", bridge), patch.object(
            engine, "SYMBOLS", engine.SYMBOLS - {"_splitter_ovpn_submit"}):
        base = engine.prepare(False)
    flags = ["xcrun", "swiftc", "-target", "arm64-apple-macos26.0", "-swift-version", "6",
             "-O", "-warnings-as-errors", "-whole-module-optimization", "-parse-as-library"]
    subprocess.run([*flags, "-emit-library", "-emit-module", "-module-name", "NetworkExtension",
                    ROOT / "tests/packet_flow/paired/Flow.swift", "-o", "libNetworkExtension.dylib"],
                   cwd=work, check=True)
    session = (ROOT / "integrations/openvpn/ManagedOpenVPNSession.swift").read_text()
    models = session[session.index("struct OpenVPNAssignment:"):session.index("/// The system settings")]
    (work / "Models.swift").write_text("import PolicyCore\nimport ProviderConfiguration\n" + models)
    source = "integrations/openvpn/OpenVPNEngine.swift"
    (work / "OpenVPNEngine.swift").write_bytes(past(source))
    for version, build, swift in [("base", base, work / "OpenVPNEngine.swift"),
                                  ("current", current, ROOT / source)]:
        subprocess.run([*flags, "-I", ".", "-L", ".", "-lNetworkExtension", "-I", modules,
                        "-I", build["engine"], "-lc++", *engine.FRAMEWORKS, "Models.swift",
                        HERE / "fixtures/OpenVPNBench.swift", swift, modules / "PolicyCore.o",
                        modules / "AppCore.o", modules / "ProviderConfiguration.o",
                        build["engine"] / "libsplitter-openvpn.a", "-o", version], cwd=work, check=True)
    return current["tests"]


def measure(work, lab, version, transport):
    server = lab.server(transport=transport)
    try:
        profile = lab.directory / "bench.ovpn"
        profile.write_text(lab.profile(server.port, transport=transport))
        proc = subprocess.run(["/usr/bin/time", "-l", work / version, profile, loopback.NAME, loopback.PASSWORD],
                              cwd=work, capture_output=True, text=True, timeout=90)
        lines = proc.stdout.splitlines()
        if proc.returncode or not lines or lines[-1] != "verified 94358656":
            raise ValueError(f"incomplete {version} {transport} exchange")
        rows = {}
        for line in lines[:-1]:
            size, width, values = line.split(" ", 2)
            sample = json.loads("[" + values.replace("] [", "],[") + "]")
            if list(map(len, sample)) != [320, 320, 4]:
                raise ValueError("incomplete samples")
            rows[size + "/" + width] = sample
        if len(rows) != 6:
            raise ValueError("missing case")
        rows["resource"] = [s.strip() for s in proc.stderr.splitlines() if any(
            tag in s for tag in (" real ", "peak memory", "maximum resident", "instructions retired", "context switches"))]
        return rows
    finally:
        server.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--modules", required=True, type=Path, help="unsigned build Products/Release")
    parser.add_argument("--raw", required=True, type=Path)
    parser.add_argument("--current-first", action="store_true")
    args = parser.parse_args()
    first, second = ("current", "base") if args.current_first else ("base", "current")
    samples = {"udp": [], "tcp": []}
    with tempfile.TemporaryDirectory(prefix="ovpn-pair-") as directory:
        work = Path(directory)
        lab = loopback.Lab(clients(work, args.modules.resolve()))
        try:
            for i, version in enumerate([first, second, second, first] * 3):
                for transport in samples:
                    print(i, version, transport, flush=True)
                    samples[transport].append((version, measure(work, lab, version, transport)))
        finally:
            lab.close()
    with args.raw.open("x") as output:
        json.dump(samples, output)


if __name__ == "__main__":
    main()
