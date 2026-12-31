# SPDX-License-Identifier: MIT
"""Optional timing for the pinned Darwin loopback fixture only."""
from pathlib import Path
import re
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
DIRECTIONS = ("out", "back")


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError("unexpected loopback timing hook")
    return source.replace(old, new)


def instrument(core, scheduler, *, capture=False):
    # Only in a disposable export, after both the source and patch are verified.
    bind = core / "conn/bind_std.go"
    peers = core / "splitterbridge/peers.go"
    receiver = replace_once(
        bind.read_text(), "size, _, _, addr, err := conn.ReadMsgUDPAddrPort(bufs[0], nil)",
        "size, addr, err := observedRead(conn, bufs[0])")
    sender = replace_once(
        receiver, "_, _, err := conn.WriteMsgUDPAddrPort(bufs[0], nil, endpoint.(*StdNetEndpoint).AddrPort)\n\t\treturn err",
        "return observedSend(conn, bufs[0], endpoint.(*StdNetEndpoint).AddrPort)")
    setup = replace_once(peers.read_text(), "binds = pair",
                         "binds = pair\n\t\tconn.StartSocketTiming(pair, " + str(scheduler).lower() + ")")
    setup = replace_once(setup, "writeTrace()", "writeTrace()\n\tconn.ReportSocketTiming()")
    shutil.copyfile(HERE / "conn/socket_timing.go", core / "conn/test_socket_timing.go")
    if scheduler:
        trace = core / "splitterbridge/trace.go"
        trace.write_text(replace_once(trace.read_text(), "n := s.count.Add(1)",
                                      "n := s.count.Add(1)\n\tif stage == 0 && n == 1 { conn.MarkInputReader() }"))
    if capture:
        api = core / "splitterbridge/packet-flow-api.go"
        hook = "unsafe.Slice((*uint16)(unsafe.Pointer(sizes)), int(limit)))"
        api.write_text(replace_once(api.read_text(), hook, hook + "\n\tif n == 1 && err == nil { conn.MarkOutputRead() }"))
    bind.write_text(sender)
    peers.write_text(setup)


def socket_intervals(checkpoints, stamps):
    """Send and receive overlap. Only the receive-side split is additive."""
    if (len(checkpoints) != 8 or not checkpoints[0] or len(stamps) != 12 or
            any(len(x) != len(checkpoints[0]) for x in [*checkpoints, *stamps])):
        raise ValueError("missing socket sample")
    result = {}
    for direction, offset, stage in (("out", 0, 1), ("back", 6, 5)):
        tx, sent, arrived, rx, done, worst = stamps[offset:offset + 6]
        for row in zip(checkpoints[stage], tx, sent, arrived, rx, done, worst, checkpoints[stage + 1]):
            before, start, end, kernel, read, returned, longest, after = row
            if not (0 < before <= start <= kernel <= returned <= after and end >= start
                    and 0 < read <= returned and longest >= returned - kernel):
                raise ValueError("invalid socket timing or packet order")
        result[direction] = {
            "send_call": [b - a for a, b in zip(tx, sent)],
            "read_call": [b - a for a, b in zip(rx, done)],
            "to_kernel": [b - a for a, b in zip(tx, arrived)],
            "before_read": [max(0, b - a) for a, b in zip(arrived, rx)],
            "inside_read": [c - max(a, b) for a, b, c in zip(arrived, rx, done)],
            "kernel_to_return": [b - a for a, b in zip(arrived, done)],
            "worst_in_batch": worst,
        }
    return result


# Go 1.26/1.27 parsed trace transitions identify the target by GoID, not
# by G (which may be the goroutine making a receiver runnable).
MARK = re.compile(r' G=(\d+) Log Time=(\d+).* Category="splitter\.io" Message="(out|back|send_out|send_back|input|output|stop)"')
STATE = re.compile(r'StateTransition Time=(\d+) GoID=(\d+) (\w+)->(\w+) Reason="([^"]*)"')


def schedule_windows(lines, stamps, input_span):
    """Attribute only the intersection of runtime waits and this actor's measured interval."""
    count = len(stamps[0])
    spans = {"input": input_span}
    for i, name in enumerate(DIRECTIONS):
        offset = i * 6
        tx, sent, arrival, read, end, _ = stamps[offset:offset + 6]
        spans[name] = ([max(k, r) for k, r in zip(arrival, read)], end)
        spans["send_" + name] = (tx, sent)
    actors, opened, windows = {}, {}, {k: [] for k in spans}
    stop = None
    for line in lines:
        if "splitter.io" in line:
            match = MARK.search(line)
            if not match:
                raise ValueError("unsupported Go trace marker")
            gid, ns, name = match.groups()
            if name == "stop":
                stop = int(ns)
            elif name not in spans or gid in actors or any(name == k for k, _ in actors.values()):
                raise ValueError("duplicate timing marker")
            else:
                actors[gid] = name, int(ns)
        elif " GoID=" in line:
            match = STATE.search(line)
            if not match or match[2] not in actors:
                continue
            ns, gid, old, new, reason = match.groups()
            name = actors[gid][0]
            ns = int(ns)
            if gid in opened:
                start, state, metric = opened.pop(gid)
                if old != state or ns < start:
                    raise ValueError("incomplete Go trace transitions")
                windows[name].append((start, ns, metric))
            if new == "Waiting" and reason == "network":
                opened[gid] = ns, new, "network_wait"
            elif new == "Syscall":
                opened[gid] = ns, new, "syscall"
            elif new == "Waiting" and reason == "sync.(*Cond).Wait":
                opened[gid] = ns, new, "condition"
            elif new == "Runnable":
                opened[gid] = ns, new, "runnable"
    if stop is None or len(actors) != len(spans):
        raise ValueError("missing Go trace markers")
    result = {}
    for name, begin in actors.values():
        left, end = spans[name]
        if not (count and len(end) == len(left) == count and begin <= left[0] <= end[-1] <= stop
                and windows[name] and all(a <= b for a, b in zip(end, left[1:]))):
            raise ValueError("unmatched Go execution trace window")
        metrics = ["runnable", "syscall"]
        if name in DIRECTIONS:
            metrics.append("network_wait")
        if name == "input":
            metrics.append("condition")
        totals = {metric: [0] * count for metric in metrics}
        i = 0
        # Within one goroutine a recorded wait cannot span the return of a
        # read/send and the beginning of its next call.
        for start, finish, metric in windows[name]:
            while i < count and end[i] <= start:
                i += 1
            if i < count and metric in totals:
                low = max(start, left[i])
                totals[metric][i] += max(0, min(finish, end[i]) - low)
        if any(sum(values) > b - a for a, b, *values in zip(left, end, *totals.values())):
            raise ValueError("overlapping Go wait intervals")
        result[name] = totals
    return result


def read_schedule(work, env, stamps, starts, tun_read):
    return analyze_trace(work, env, lambda lines: schedule_windows(lines, stamps, (starts, tun_read)))


def analyze_trace(work, env, analyze):
    path = work / "scheduler.trace"
    try:
        with subprocess.Popen(["go", "tool", "trace", "-d=parsed", path], cwd=work, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as proc:
            result = analyze(proc.stdout)
        if proc.returncode:
            raise ValueError("Go trace analysis failed")
        return result
    finally:
        path.unlink(missing_ok=True)
