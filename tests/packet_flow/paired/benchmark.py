# SPDX-License-Identifier: MIT
"""Two wireguard-go peers in memory, optionally with loopback UDP transport.
Run after an unsigned WireGuard build. No system tunnel, routes or persistent keys.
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
PRE_UDP = "8f24b8fd3e667b495c90e8c24d61a5419fee86b5"
PRE_QUEUE = "56b338e5110d4045908c6a10aa06d98ad40afd59"
BASELINES = {"pre-input": BASE, "pre-udp": PRE_UDP, "pre-queue": PRE_QUEUE}
CACHE = ROOT / ".local/wireguard-engine"


def previous(folder, revision):
    # Only read known source paths. Never execute a historical installer.
    names = [s for s in assets.SOURCES if revision == PRE_QUEUE or
             not Path(s).name.startswith("packet-flow-scheduler")]
    patches = [assets.UDP_PATCH] if revision == PRE_QUEUE else []
    for name in [*names, *patches, assets.LOCK]:
        dest = folder / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(subprocess.check_output(["git", "show", f"{revision}:{name}"], cwd=ROOT))
    pinned = json.loads((folder / assets.LOCK).read_text())
    if pinned["sources"] != {s: assets.blob((folder / s).read_bytes()) for s in names}:
        raise ValueError("historical source mismatch")
    return folder


def compile_pair(source, work, env, lock, upstream, go):
    pinned = json.loads((source / assets.LOCK).read_text())
    if source == ROOT or "darwin_udp" in pinned:
        assets.checked_packet_flow(source, lock)
    work.mkdir()
    core = work / "core"
    shutil.copytree(upstream, core)
    if "darwin_udp" in pinned:
        assets.prepare_darwin_udp(source, core)
    shutil.copyfile(HERE / "conn/loopback.go", core / "conn/test_loopback.go")
    bridge = core / "splitterbridge"
    bridge.mkdir()
    for name, content in build.checked_bridge(ROOT, lock).items():
        (bridge / name).write_bytes(content)
    if pinned["engine_revision"] != lock["engine"]["revision"]:
        raise ValueError("cannot compare different upstream revisions")
    for name in assets.GO_FILES:
        if "tools/wireguard/bridge/" + name not in pinned["sources"]:
            continue
        shutil.copyfile(source / "tools/wireguard/bridge" / name, bridge / name)
    shutil.copyfile(HERE / "peers.go", bridge / "peers.go")
    # Use the production start and stop code, replacing the client socket
    # factory only. No production wildcard listener is allowed in this test.
    api = bridge / "packet-flow-api.go"
    contents = api.read_text()
    if contents.count("conn.NewStdNetBind()") != 1:
        raise ValueError("unexpected client bind factory")
    api.write_text(contents.replace("conn.NewStdNetBind()", "conn.Bind(clientBind)"))

    def run(*args, cwd=work):
        subprocess.run(args, env=env, cwd=cwd, check=True, timeout=180)

    run(go, "mod", "verify", cwd=core)
    if env.get("PAIR_NETWORK") in {"udp4", "udp6"}:
        shutil.copyfile(HERE / "conn/udp_test.go", core / "conn/splitter_udp_test.go")
        run(go, "test", "-mod=readonly", "-race", "-count=1", "-timeout=30s",
            "-run", "^TestSplitterLoopbackDatagrams$", "./conn", cwd=core)
        run(go, "test", "-mod=readonly", "-run", "^$", "-bench", "^BenchmarkSplitterDatagram$",
            "-benchtime=250ms", "-count=3", "./conn", cwd=core)
    run(go, "build", "-mod=readonly", "-buildmode=c-archive", "-o", work / "libflow.a", "./splitterbridge", cwd=core)
    module = work / "WireGuardKitGo"
    module.mkdir()
    # Wrap startup and shutdown to include the second device.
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
    stats = [line for line in proc.stderr.splitlines() if line.startswith("go_heap ")]
    if len(stats) != 1:
        raise ValueError("missing Go allocation counts")
    rows["resource"].extend(stats)
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", action="store_true", help="three interleaved old/new/new/old rounds")
    parser.add_argument("--baseline", choices=BASELINES, default="pre-input")
    parser.add_argument("--transport", choices=["memory", "udp4", "udp6"], default="memory",
                        help="use only memory (default), 127.0.0.1 or ::1")
    parser.add_argument("--gomaxprocs", type=int, help="set the same explicit Go limit for both peers during measurement")
    parser.add_argument("--raw", type=Path, help="write per-process samples in ns to a new JSON file")
    args = parser.parse_args()
    if args.gomaxprocs is not None and args.gomaxprocs < 1:
        parser.error("--gomaxprocs must be positive")
    env = build.clean_environment()
    env.update(GOMODCACHE=str(CACHE / "gomodcache"), CGO_ENABLED="1", PAIR_NETWORK=args.transport)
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
            sources["base"] = previous(work / "base-src", BASELINES[args.baseline])
        for name, source in sources.items():
            print(f"Building {name} ({args.transport})", flush=True)
            compile_pair(source, work / name, env, lock, upstream, go)
        if args.gomaxprocs is not None:
            env["GOMAXPROCS"] = str(args.gomaxprocs)
        order = ["base", "current", "current", "base"] * 3 if args.compare else ["current"]
        samples = [(name, measure(work / name, env)) for name in order]
    if args.raw:
        with args.raw.open("x") as output:
            json.dump(samples, output)
    print(f"two peers, {args.transport}, 94,358,656 bytes each direction per process")
    print("source Go_total_alloc_bytes Go_mallocs Go_gc_cycles")
    for source in sorted(sources):
        counts = [map(int, row["resource"][-1].split()[1:]) for name, row in samples if name == source]
        print(source, *(median(column) for column in zip(*counts)))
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
