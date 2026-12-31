# SPDX-License-Identifier: MIT
"""MG-PERF-05. Two wireguard-go peers, no system interface, socket or persistent key.
Run after an unsigned WireGuard build. --compare uses the same harness for both versions.
"""
import argparse
import json
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "tools/wireguard"))
import build  # noqa: E402
import packet_flow_assets as assets  # noqa: E402

BASE = "197b4859618dd16b6070d024588a7f020be86ad7"
CACHE = ROOT / ".local/wireguard-engine"


def previous(folder):
    for name in [*assets.SOURCES, assets.LOCK]:
        dest = folder / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(subprocess.check_output(["git", "show", f"{BASE}:{name}"], cwd=ROOT))
    return folder


def compile_pair(source, work, env, lock, upstream, go):
    assets.checked_packet_flow(source, lock)
    work.mkdir()
    core = work / "core"
    shutil.copytree(upstream, core)
    bridge = core / "splitterbridge"
    bridge.mkdir()
    for name, content in build.checked_bridge(ROOT, lock).items():
        (bridge / name).write_bytes(content)
    for name in assets.GO_FILES:
        shutil.copyfile(source / "tools/wireguard/bridge" / name, bridge / name)
    shutil.copyfile(HERE / "peers.go", bridge / "peers.go")

    def run(*args, cwd=work):
        subprocess.run(args, env=env, cwd=cwd, check=True, timeout=180)

    run(go, "mod", "verify", cwd=core)
    run(go, "build", "-mod=readonly", "-buildmode=c-archive", "-o", work / "libflow.a", "./splitterbridge", cwd=core)
    module = work / "WireGuardKitGo"
    module.mkdir()
    # Only startup and shutdown use the fixture. Keep both packet paths unchanged.
    for name, target in [("splitter-packet-flow.h", module), ("SplitterPacketFlowBackend.swift", work)]:
        text = (source / "tools/wireguard/native" / name).read_text()
        for original, fixture in [("wgTurnOnPacketFlow", "benchStart"), ("wgTurnOffPacketFlow", "benchStop")]:
            if original not in text:
                raise ValueError("unexpected WireGuard lifecycle")
            text = text.replace(original, fixture)
        (target / name).write_text(text)
    (module / "module.modulemap").write_text('module WireGuardKitGo { header "splitter-packet-flow.h" export * }\n')
    swift = ["xcrun", "swiftc", "-O", "-swift-version", "6", "-warnings-as-errors", "-I", ".", "-L", "."]
    fixtures = HERE.parent / "fixtures"
    for name, files in [
        ("Network", [fixtures / "Network.swift"]),
        ("NetworkExtension", [HERE / "Flow.swift"]),
        ("WireGuardKit", [fixtures / "WireGuardModels.swift", "SplitterPacketFlowBackend.swift",
                          "-lNetwork", "-lNetworkExtension", "libflow.a"]),
    ]:
        run(*swift, "-D", "SWIFT_PACKAGE", "-emit-library", "-emit-module", "-module-name", name,
            *files, "-o", "lib" + name + ".dylib")
    run(*swift, "-parse-as-library", "-lWireGuardKit", "-lNetwork", "-lNetworkExtension", HERE / "Bench.swift", "-o", "bench")


def measure(work, env):
    proc = subprocess.run(["/usr/bin/time", "-l", "./bench"], cwd=work, env=env,
                          capture_output=True, text=True, timeout=90, check=True)
    rows = {}
    for line in proc.stdout.splitlines()[:-1]:
        size, width, arrays = line.split(" ", 2)
        values = json.loads("[" + arrays.replace("] [", "],[") + "]")
        if list(map(len, values)) != [320, 320, 4]:
            raise ValueError("incomplete measurement")
        rows[size + "/" + width] = values
    if len(rows) != 6 or proc.stdout.splitlines()[-1] != "verified 94358656":
        raise ValueError("unexpected packet totals")
    rows["resource"] = [line.strip() for line in proc.stderr.splitlines() if any(item in line for item in
                        [" real ", "peak memory", "maximum resident", "instructions retired", "context switches"])]
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", action="store_true", help="three interleaved old/new/new/old rounds")
    parser.add_argument("--raw", type=Path, help="write per-process samples in ns to a new JSON file")
    args = parser.parse_args()
    env = build.clean_environment()
    env.update(GOMODCACHE=str(CACHE / "gomodcache"), CGO_ENABLED="1")
    commands = build.Commands(env)
    lock = json.loads(build.LOCK_PATH.read_text())
    go = build.preflight(commands, lock)["go"]
    repo = build.source_repository(commands, CACHE / "sources", "engine", lock["engine"], fetch=False)
    with tempfile.TemporaryDirectory(prefix="wg-pair-") as directory:
        work = Path(directory)
        upstream = work / "upstream"
        build.export_source(commands, repo, lock["engine"], upstream)
        sources = {"current": ROOT}
        if args.compare:
            sources["base"] = previous(work / "base-src")
        for name, source in sources.items():
            compile_pair(source, work / name, env, lock, upstream, go)
        order = ["base", "current", "current", "base"] * 3 if args.compare else ["current"]
        samples = [(name, measure(work / name, env)) for name in order]
    if args.raw:
        with args.raw.open("x") as output:
            json.dump(samples, output)
    print("two in-memory peers, 94,358,656 bytes each direction per process")
    print("source size/width  read_us  read_p95  echo_us  echo_p95  stream_us_per_packet")
    for key in samples[0][1]:
        if key == "resource":
            continue
        for source in sorted(sources):
            rows = []
            for name, sample in samples:
                if source == name:
                    read, echo, stream = sample[key]
                    rows.append([median(read), sorted(read)[303], median(echo), sorted(echo)[303], median(stream)])
            print(source, key, *(f"{median(values) / 1000:.2f}" for values in zip(*rows)))


if __name__ == "__main__":
    main()
