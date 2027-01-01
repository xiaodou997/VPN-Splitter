# SPDX-License-Identifier: MIT
"""Two wireguard-go peers in memory, optionally with loopback UDP transport.
Run after an unsigned WireGuard build. No system tunnel, routes or persistent keys.
"""
import argparse
import json
from math import ceil
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE))
import socket_timing  # noqa: E402
import stall  # noqa: E402
import system_trace  # noqa: E402

sys.path.insert(0, str(ROOT / "tools/wireguard"))
import build  # noqa: E402
import packet_flow_assets as assets  # noqa: E402

PRE_SERIES = "c7cc133fefb50b83fa9c09c916ca5cbe95521cd9"
BASE = "197b4859618dd16b6070d024588a7f020be86ad7"
PRE_UDP = "8f24b8fd3e667b495c90e8c24d61a5419fee86b5"
PRE_QUEUE = "56b338e5110d4045908c6a10aa06d98ad40afd59"
PRE_WORKERS = "9e955670d35c32909892a31efc3e9a75fb905b21"
PRE_DELIVERY = "7c86b015ad317de28b780b795d27e020e54c73d5"
BASELINES = {"pre-series": PRE_SERIES, "pre-workers": PRE_WORKERS, "pre-input": BASE, "pre-udp": PRE_UDP, "pre-queue": PRE_QUEUE,
             "pre-delivery": PRE_DELIVERY}
CACHE = ROOT / ".local/wireguard-engine"
TAIL_ROUNDS = 16384
STAGES = ("input_to_tun", "client_send", "udp_out", "server_receive", "echo",
          "server_send", "udp_back", "client_receive", "delivery")


def previous(folder, revision):
    # Only read known source paths. Never execute a historical installer.
    post_udp = revision in (PRE_QUEUE, PRE_WORKERS, PRE_DELIVERY)
    names = [s for s in assets.SOURCES if post_udp or
             not Path(s).name.startswith("packet-flow-scheduler")]
    patches = [assets.UDP_PATCH] if post_udp else []
    if revision == PRE_DELIVERY:
        patches.append(assets.WORKER_PATCH)
    for name in [*names, *patches, assets.LOCK]:
        dest = folder / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(subprocess.check_output(["git", "show", f"{revision}:{name}"], cwd=ROOT))
    pinned = json.loads((folder / assets.LOCK).read_text())
    if pinned["sources"] != {s: assets.blob((folder / s).read_bytes()) for s in names}:
        raise ValueError("historical source mismatch")
    return folder


def compile_pair(source, work, env, lock, upstream, go, stages=False, sockets=False, scheduler=False, *,
                 capture=False, system=False):
    # Both versions must match the app, including runs without Instruments.
    flags = "-arch arm64 -mmacosx-version-min=26.0"
    env = dict(env, MACOSX_DEPLOYMENT_TARGET="26.0",
               CGO_CFLAGS="-O2 -g " + flags, CGO_LDFLAGS=flags)
    pinned = json.loads((source / assets.LOCK).read_text())
    if source == ROOT or "data_workers" in pinned:
        assets.checked_packet_flow(source, lock)
    work.mkdir()
    core = work / "core"
    shutil.copytree(upstream, core)
    if source == ROOT or "data_workers" in pinned:
        assets.prepare_packet_flow_engine(source, core)
    elif "darwin_udp" in pinned:
        # These older baselines predate the worker patch.
        _, path, _ = assets.ENGINE_PATCHES["darwin_udp"]
        (core / path).write_bytes(assets.patched_engine_source(source, core, "darwin_udp", pinned["darwin_udp"]))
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
    if stages:
        shutil.copyfile(HERE / "trace.go", bridge / "trace.go")
        # Wrapping the TUN preserves all its methods, including the worker policy.
        contents = contents.replace("device.NewDevice(flow, conn.NewStdNetBind(),",
                                    "device.NewDevice(tracingTUN{flow,0,7}, tracingBind{conn.Bind(clientBind),1,6},")
        peers = bridge / "peers.go"
        server = peers.read_text().replace("device.NewDevice(f, binds[1],",
                                           "device.NewDevice(tracingTUN{f,4,3}, tracingBind{binds[1],5,2},")
        if "conn.NewStdNetBind()" in contents or "tracingTUN" not in server or server.count("server.Close()") != 1:
            raise ValueError("unexpected trace fixture")
        peers.write_text(server.replace("server.Close()", "server.Close()\n\twriteTrace()"))
    api.write_text(contents.replace("conn.NewStdNetBind()", "conn.Bind(clientBind)"))

    def run(*args, cwd=work):
        subprocess.run(args, env=env, cwd=cwd, check=True, timeout=180)

    run(go, "mod", "verify", cwd=core)
    if source == ROOT:
        shutil.copyfile(HERE / "workers_test.go", bridge / "workers_test.go")
        run(go, "test", "-mod=readonly", "-race", "-count=1", "-timeout=30s",
            "-run", "^TestPacketFlowWorkerLifecycle$", "./splitterbridge", cwd=core)
    if env.get("PAIR_NETWORK") in {"udp4", "udp6"}:
        shutil.copyfile(HERE / "conn/udp_test.go", core / "conn/splitter_udp_test.go")
        checks = "^TestSplitter(LoopbackDatagrams|EndpointReuse)$" if source == ROOT else "^TestSplitterLoopbackDatagrams$"
        run(go, "test", "-mod=readonly", "-race", "-count=1", "-timeout=30s",
            "-run", checks, "./conn", cwd=core)
        run(go, "test", "-mod=readonly", "-run", "^$", "-bench", "^BenchmarkSplitterDatagram$",
            "-benchtime=250ms", "-count=3", "./conn", cwd=core)
    # Keep ordinary datagram tests and allocation baselines uninstrumented.
    if sockets:
        socket_timing.instrument(core, scheduler, capture=capture or system)
        if system:
            system_trace.instrument(core, work)
        shutil.copyfile(HERE / "conn/socket_timing_test.go", core / "conn/socket_timing_test.go")
        run(go, "test", "-mod=readonly", "-race", "-count=1", "-timeout=30s",
            "-run", "^TestSocketTiming", "./conn", cwd=core)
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
    swift = ["xcrun", "swiftc", "-O", "-swift-version", "6", "-warnings-as-errors",
             "-target", "arm64-apple-macos26.0", "-I", ".", "-L", "."]
    fixtures = HERE.parent / "fixtures"
    for name, files in [
        ("Network", [fixtures / "Network.swift"]),
        ("NetworkExtension", [HERE / "Flow.swift"]),
        ("WireGuardKit", [fixtures / "WireGuardModels.swift", "SplitterPacketFlowBackend.swift",
                          "-lNetwork", "-lNetworkExtension", "libflow.a"]),
    ]:
        run(*swift, "-D", "SWIFT_PACKAGE", "-emit-library", "-emit-module", "-module-name", name,
            *files, "-o", "lib" + name + ".dylib")
    if system:
        swift.extend(["-D", "SYSTEM_TRACE"])
    run(*swift, "-parse-as-library", "-lWireGuardKit", "-lNetwork", "-lNetworkExtension",
        (work if system else HERE) / "Bench.swift", "-o", "bench")


def stage_intervals(starts, echoes, checkpoints):
    if len(checkpoints) != len(STAGES) - 1 or any(len(series) != len(starts) for series in [echoes, *checkpoints]):
        raise ValueError("missing packet checkpoint")
    timeline = [starts, *checkpoints, [start + echo for start, echo in zip(starts, echoes)]]
    result = {}
    for name, before, after in zip(STAGES, timeline, timeline[1:]):
        intervals = [b - a for a, b in zip(before, after)]
        if min(intervals) < 0:
            raise ValueError(f"out-of-order packet checkpoint at {name}")
        result[name] = intervals
    return result


def measure(work, env, tail=False, stages=False, sockets=False, scheduler=False, *, include_starts=False, system=False):
    if include_starts and not tail:
        raise ValueError("batch start times require tail mode")
    args = ["./bench", "--tail"] if tail else ["./bench"]
    if system:
        stdout, stderr = system_trace.record(work, env)
    else:
        proc = subprocess.run(["/usr/bin/time", "-l", *args], cwd=work, env=env,
                              capture_output=True, text=True, timeout=90, check=True)
        stdout, stderr = proc.stdout, proc.stderr
    rounds = system_trace.ROUNDS if system else TAIL_ROUNDS
    rows = {}
    for line in stdout.splitlines()[:-1]:
        size, width, arrays = line.split(" ", 2)
        values = json.loads("[" + arrays.replace("] [", "],[") + "]")
        if list(map(len, values)) != ([rounds] * 3 if tail else [320, 320, 4]):
            raise ValueError("incomplete measurement")
        if tail:
            starts = values.pop()
            if stages:
                checkpoints = [json.loads(s) for s in stderr.splitlines() if s.startswith("[")]
                if sockets:
                    checkpoints, stamps = checkpoints[:8], checkpoints[8:]
                    rows["sockets"] = socket_timing.socket_intervals(checkpoints, stamps)
                    if scheduler:
                        rows["scheduler"] = socket_timing.read_schedule(work, env, stamps, starts, checkpoints[0])
                rows["stages"] = stage_intervals(starts, values[1], checkpoints)
        rows[size + "/" + width] = values
    expected = (rounds + stall.WARMUP) * 8 * 1420 if tail else 94358656
    expected_rows = 1 + sum((stages, sockets, scheduler)) if tail else 6
    if (len(rows) != expected_rows or (tail and "1420/8" not in rows)
            or stdout.splitlines()[-1] != f"verified {expected}"):
        raise ValueError("unexpected packet totals")
    rows["resource"] = [line.strip() for line in stderr.splitlines() if any(item in line for item in
                        [" real ", "peak memory", "maximum resident", "instructions retired", "context switches"])]
    stats = [line for line in stderr.splitlines() if line.startswith("go_heap ")]
    if len(stats) != 1:
        raise ValueError("missing Go allocation counts")
    rows["resource"].extend(stats)
    if include_starts:
        rows["starts"] = starts
    return rows


def report_tail(samples, sources, stages):
    print("source interval count p50_us p95_us p99_us max_us")
    for source in sorted(sources):
        runs = [r for name, r in samples if name == source]
        columns = {"read": [r["1420/8"][0] for r in runs], "echo": [r["1420/8"][1] for r in runs]}
        if stages:
            columns.update({f"stage.{stage}": [r["stages"][stage] for r in runs] for stage in STAGES})
        for section in ("sockets", "scheduler"):
            for direction, data in runs[0].get(section, {}).items():
                for key in data:
                    columns[f"{section}.{direction}.{key}"] = [r[section][direction][key] for r in runs]
        for name, series in columns.items():
            xs = sorted(x for row in series for x in row)
            print(source, name, len(xs), *(f"{xs[ceil(len(xs)*q)-1]/1000:.3f}" for q in (.5, .95, .99, 1)))
        if "sockets" in runs[0]:
            # Keep the context of one real event together. Marginal maxima in
            # the columns above can belong to completely different batches.
            run, batch = max(((i, j) for i, r in enumerate(runs) for j in range(len(r["1420/8"][1]))),
                             key=lambda ij: runs[ij[0]]["1420/8"][1][ij[1]])
            print(source, "slowest_ns", json.dumps({
                "run_for_source": run + 1, "batch": batch + 1,
                "timings": {name: series[run][batch] for name, series in columns.items()},
            }))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", action="store_true", help="three interleaved old/new/new/old rounds")
    parser.add_argument("--current-first", action="store_true", help="reverse comparison order to current/base/base/current")
    parser.add_argument("--baseline", choices=BASELINES, default="pre-input")
    parser.add_argument("--transport", choices=["memory", "udp4", "udp6"], default="memory",
                        help="use only memory (default), 127.0.0.1 or ::1")
    parser.add_argument("--gomaxprocs", type=int, help="set the same explicit Go limit for both peers during measurement")
    parser.add_argument("--tail", action="store_true", help="16,384 batches of eight 1,420-byte packets, no stream")
    parser.add_argument("--stages", action="store_true", help="trace last-packet milestones in a separate UDP tail run")
    parser.add_argument("--sockets", action="store_true", help="add macOS loopback socket timings to --stages")
    parser.add_argument("--scheduler", action="store_true", help="trace Go receive scheduling for the entire --sockets run")
    parser.add_argument("--system-trace", action="store_true", help="correlate one short UDP run with Instruments")
    parser.add_argument("--capture-ms", type=int, help="trace the slowest batch, stopping at this echo latency in ms")
    parser.add_argument("--runs", type=int, help="maximum processes for --capture-ms (1 to 64, default 1)")
    parser.add_argument("--raw", type=Path, help="write per-process samples in ns to a new JSON file")
    args = parser.parse_args()
    if args.system_trace:
        if args.compare or args.capture_ms is not None or args.runs is not None:
            parser.error("--system-trace requires one current-source run")
        args.scheduler = True
    if args.capture_ms is not None:
        if args.compare or not 1 <= args.capture_ms < 10000:
            parser.error("--capture-ms requires 1 to 9999 ms and the current source alone")
        if args.runs is not None and not 1 <= args.runs <= 64:
            parser.error("--runs must be between 1 and 64")
        args.scheduler = True
    elif args.runs is not None:
        parser.error("--runs requires --capture-ms")
    args.sockets = args.sockets or args.scheduler
    args.stages = args.stages or args.sockets
    if args.sockets and args.compare and args.baseline not in ("pre-workers", "pre-queue", "pre-delivery"):
        parser.error("socket timing requires a single-datagram baseline (pre-queue, pre-workers or pre-delivery)")
    if args.stages and args.transport == "memory":
        parser.error("--stages requires --transport udp4 or udp6")
    if args.current_first and not args.compare:
        parser.error("--current-first requires --compare")
    tail = args.tail or args.stages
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
            compile_pair(source, work / name, env, lock, upstream, go, args.stages, args.sockets, args.scheduler,
                         capture=args.capture_ms is not None, system=args.system_trace)
        if args.gomaxprocs is not None:
            env["GOMAXPROCS"] = str(args.gomaxprocs)
        if args.system_trace:
            current = work / "current"
            rows = measure(current, env, tail=True, stages=True, sockets=True, include_starts=True, system=True)
            samples = system_trace.analyze(current, env, rows)
        elif args.capture_ms is not None:
            current = work / "current"
            # Defer the expensive decoder until a complete run is selected.
            def run_once():
                return measure(current, env, tail=True, stages=True, sockets=True, include_starts=True)

            samples = stall.capture(current, env, args.capture_ms * 1_000_000, args.runs or 1, run_once)
        else:
            first, second = ("current", "base") if args.current_first else ("base", "current")
            order = [first, second, second, first] * 3 if args.compare else ["current"]
            samples = [(name, measure(work / name, env, tail, args.stages, args.sockets, args.scheduler)) for name in order]
    if args.raw:
        with args.raw.open("x") as output:
            json.dump(samples, output)
    if args.capture_ms is not None or args.system_trace:
        print("system_ns" if args.system_trace else "capture_ns", json.dumps(samples, sort_keys=True))
        return
    if tail:
        report_tail(samples, sources, args.stages)
        return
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
