# SPDX-License-Identifier: MIT
"""Single-process Darwin System Trace. All raw files stay in the disposable pair directory."""
from pathlib import Path
import shutil
import subprocess
import xml.etree.ElementTree as ET

import socket_timing
import stall

HERE = Path(__file__).resolve().parent
ROUNDS = 512
TABLES = ('/trace-toc/run[@number="1"]/data/table[@schema="thread-state" or @schema="syscall" '
          'or (@schema="os-signpost" and not(@category) and not(@subsystem))]')
STATES = {"Running", "Runnable", "Blocked", "Preempted", "Interrupted", "Idle"}
CALLS = {"BSC_sendmsg": "sendmsg", "BSC_recvmsg": "recvmsg", "BSC_kevent": "kevent",
         "BSC_psynch_cvwait": "condition", "BSC_psynch_mutexwait": "mutex", "BSC_semwait_signal": "sleep"}


def instrument(core, work):
    """Only patch the exported test harness. A full 16K run would export gigabytes of XML."""
    replace = socket_timing.replace_once
    shutil.copyfile(HERE / "conn/system_clock.go", core / "conn/test_system_clock.go")
    for path, count, clock in [(core / "conn/test_socket_timing.go", "16_384", "SystemClock()"),
                               (core / "splitterbridge/trace.go", "16384", "conn.SystemClock()")]:
        code = replace(path.read_text(), count, str(ROUNDS))
        code = replace(code, "uint64(C.clock_gettime_nsec_np(C.CLOCK_UPTIME_RAW))", clock)
        if path.name == "test_socket_timing.go":
            entry = "func MarkOutputRead() {"
            code = replace(code, entry, entry + "\n\tif outputPackets.Load() == 0 { SystemClock() }")
        path.write_text(code)
    (work / "Bench.swift").write_text(replace((HERE / "Bench.swift").read_text(), "16_384", str(ROUNDS)))


def record(work, env):
    if env.get("PAIR_NETWORK") not in ("udp4", "udp6"):
        raise ValueError("System Trace requires loopback UDP")
    output = work / "measurements"
    command = ["xcrun", "xctrace", "record", "--template", "System Trace", "--instrument", "os_signpost",
               "--time-limit", "30s", "--output", work / "native.trace", "--target-stdout", output]
    for name in ("PAIR_NETWORK", "GOMAXPROCS"):
        if name in env:
            command.extend(["--env", name + "=" + env[name]])
    subprocess.run([*command, "--launch", "--", work / "bench", "--tail"], cwd=work, env=env,
                   check=True, timeout=120)
    # xctrace combines the target's stdout and stderr in one file.
    lines = output.read_text().splitlines()
    if not lines or not lines[-1].startswith("verified "):
        raise ValueError("incomplete System Trace workload")
    return "\n".join(line for line in lines if line.startswith(("1420 8 ", "verified "))), "\n".join(lines)


def identities(lines):
    clocks, machines, pids = [], {}, set()
    for line in lines:
        if line.startswith("clock "):
            pid, before, after = map(int, line.split()[1:])
            pids.add(pid)
            clocks.append((before, after))
        if line.startswith("native "):
            m, tid = map(int, line.split()[1:])
            if min(m, tid) <= 0 or m in machines or tid in machines.values():
                raise ValueError("ambiguous thread identity")
            machines[m] = tid
    if len(pids) != 1 or len(clocks) != 16 or not machines:
        raise ValueError("missing thread or clock markers")
    return pids.pop(), clocks, machines


def align(clocks, events, begin, end):
    # Each signpost is issued between two uptime reads. All brackets must
    # admit a common translation. Do not guess an offset from first launch.
    if not (len(events) == len(clocks) == 16 and clocks[7][1] <= begin < end <= clocks[8][0]):
        raise ValueError("clock markers do not bracket measurement")
    if any(b < a for a, b in zip(events, events[1:])) or any(
            b > c for (_, b), (c, _) in zip(clocks, clocks[1:])):
        raise ValueError("unordered clock markers")
    low = max(a - ns for (a, _), ns in zip(clocks, events))
    high = min(b - ns for (_, b), ns in zip(clocks, events))
    if not 0 <= high - low <= 2_000:
        raise ValueError("inconsistent or imprecise System Trace clock")
    return (low + high) // 2, high - low


def count_datagram(stats, call, size, error, cpu):
    # Darwin EAGAIN is 35. These are attempts, not received datagrams.
    if call == "BSC_recvmsg" and error == 35:
        name = "would_block"
    elif size == 1452 and error == 0:
        name = CALLS[call]
    else:
        return  # Setup, keepalives and non-payload results.
    if cpu < 0:
        raise ValueError("invalid on-core duration")
    stats[name]["count"] += 1
    stats[name]["on_core"] += cpu


def export_rows(source, pid, stats):
    """Resolve XML IDs across tables, discarding stacks, arguments and unrelated processes."""
    values = {}
    fields = {"start-time", "event-time", "duration", "thread-state", "syscall", "signpost-name",
              "category", "subsystem", "tid", "pid", "syscall-return", "duration-on-core"}

    def value(item):
        if item is None:
            raise ValueError("missing Instruments field")
        if "ref" in item.attrib:
            try:
                return values[(item.tag, item.attrib["ref"])]
            except KeyError as error:
                raise ValueError("unknown Instruments reference") from error
        if item.tag in ("thread", "process"):
            if not len(item) or item[0].tag != {"thread": "tid", "process": "pid"}[item.tag]:
                raise ValueError("missing Instruments identity")
            return value(item[0])
        return item.text

    for _, row in ET.iterparse(source):
        if row.tag != "row":
            continue
        # A later row can reference a thread first mentioned in a nested narrative.
        for item in row.iter():
            if "id" in item.attrib and (item.tag in fields or item.tag in ("thread", "process")):
                values[(item.tag, item.attrib["id"])] = value(item)
        try:
            if int(value(row.find("process"))) != pid:
                continue
            tid = int(value(row.find("thread")))
            if row[0].tag == "event-time":
                if (value(row.find("subsystem")) == "local.vpnsplitter.paired"
                        and value(row.find("category")) == "Clock" and value(row.find("signpost-name")) == "Clock"):
                    yield "clock", int(value(row[0])), 0, tid, None
            else:
                if row[0].tag != "start-time" or row[2].tag not in ("syscall", "thread-state"):
                    raise ValueError("unsupported Instruments table")
                start = int(value(row[0]))
                if row[3].tag != "duration":
                    raise ValueError("missing Instruments duration")
                name = value(row[2])
                if name in ("BSC_recvmsg", "BSC_sendmsg"):
                    if (len(row) < 13 or row[5].tag != "duration-on-core"
                            or row[11].tag != "syscall-return" or row[12].tag != "syscall-return"):
                        raise ValueError("missing UDP call result")
                    count_datagram(stats, name, int(value(row[11])), int(value(row[12])), int(value(row[5])))
                yield row[2].tag, start, start + int(value(row[3])), tid, name
        finally:
            row.clear()


def describe(states, calls, start, end):
    """Only one thread, one half-open interval. Syscalls and scheduler states overlap."""
    times = {}
    cursor = start
    for a, b, name in sorted(states):
        left, right = max(a, start), min(b, end)
        if left >= right:
            continue
        if left != cursor or name not in STATES:
            raise ValueError("incomplete thread-state coverage")
        times[name] = times.get(name, 0) + right - left
        cursor = right
    if cursor != end:
        raise ValueError("missing end of native thread window")
    longest = {}
    for a, b, name in calls:
        elapsed = min(b, end) - max(a, start)
        if elapsed > 0:
            label = CALLS.get(name, "other")
            longest[label] = max(elapsed, longest.get(label, 0))
    return {"duration": end - start, "states": times, "longest_calls": longest}


def process_activity(states, start, end):
    """Runnable goroutines have no assigned thread. Take unions over this PID only."""
    running, ready = [], []
    for intervals in states.values():
        for a, b, state in intervals:
            if a < end and b > start:
                if state == "Running":
                    running.append((max(start, a), min(b, end)))
                elif state in ("Preempted", "Runnable"):
                    ready.append((max(start, a), min(b, end)))

    def union(intervals):
        total, cursor = 0, start
        for a, b in sorted(intervals):
            total += max(0, b - max(cursor, a))
            cursor = max(cursor, b)
        return total

    active = union(running)
    either = union(running + ready)
    return {"duration": end - start, "running": active, "ready_only": either - active,
            "neither_observed": end - start - either}


def correlate(records, clocks, machines, spans, begin, end, ready_spans=None):
    marks, drivers, states, calls = [], set(), {}, {}
    for kind, a, b, tid, name in records:
        if kind == "clock":
            marks.append(a)
            drivers.add(tid)
        else:
            table = calls if kind == "syscall" else states
            table.setdefault(tid, []).append((a, b, name))
    offset, width = align(clocks, marks, begin, end)
    start, finish = begin - offset, end - offset
    if len(drivers) != 1 or not spans:
        raise ValueError("ambiguous driver or no Go syscall spans")

    def window(tid, left, right):
        return describe(states.get(tid, []), calls.get(tid, []), left, right)

    result = {"clock_bracket": width, "driver": window(drivers.pop(), start, finish)}
    if ready_spans:
        role, (a, b) = max(ready_spans.items(), key=lambda pair: pair[1][1] - pair[1][0])
        result["during_longest_worker_ready"] = {
            "worker": role, **process_activity(states, a - offset, b - offset)}
    workers = {}
    for role, (a, b, m) in spans.items():
        if m not in machines or not begin <= a < b <= end:
            raise ValueError("unmatched native thread for Go syscall")
        workers[role] = window(machines[m], a - offset, b - offset)
    result["longest_go_syscalls"] = workers
    for code, label in (("BSC_sendmsg", "sendmsg"), ("BSC_recvmsg", "recvmsg")):
        spans_for_call = [(min(b, finish) - max(a, start), tid, max(a, start), min(b, finish))
                          for tid, rows in calls.items() for a, b, name in rows
                          if name == code and b > start and a < finish and b > a]
        if not spans_for_call:
            raise ValueError("missing UDP system calls")
        _, tid, a, b = max(spans_for_call)
        result[label] = {"count": len(spans_for_call), "longest": window(tid, a, b)}
    return result


def native_summary(xml, pid, clocks, machines, spans, begin, end, ready_spans=None):
    stats = {k: {"count": 0, "on_core": 0} for k in ("sendmsg", "recvmsg", "would_block")}
    native = correlate(export_rows(xml, pid, stats), clocks, machines, spans, begin, end, ready_spans)
    # Both peers exchange one encrypted datagram per packet in both directions.
    if any(stats[k]["count"] != (ROUNDS + stall.WARMUP) * 8 * 2 for k in ("sendmsg", "recvmsg")):
        raise ValueError("incomplete native payload count")
    native["udp_with_warmup"] = stats
    return native


def analyze(work, env, rows):
    peak = stall.peak_of(rows, 1)
    begin = rows["starts"][peak["batch"] - 1]
    pid, clocks, machines = identities((work / "measurements").read_text().splitlines())
    spans, ready = {}, {}
    summary = socket_timing.analyze_trace(
        work, env, lambda lines: stall.summarize(lines, begin, peak, ROUNDS, native_spans=spans, ready_spans=ready))
    xml = work / "native.xml"
    subprocess.run(["xcrun", "xctrace", "export", "--input", work / "native.trace",
                    "--xpath", TABLES, "--output", xml], cwd=work, env=env, timeout=180, check=True)
    native = native_summary(xml, pid, clocks, machines, spans, begin, begin + peak["echo"], ready)
    return {"batches": ROUNDS, "peak": peak, "native": native, **summary}
