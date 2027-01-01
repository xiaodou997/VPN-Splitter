# SPDX-License-Identifier: MIT
"""Bounded capture of a single complete synthetic batch, never a live VPN."""
import re

import socket_timing

PAUSE = re.compile(r'Range(Begin|End) Time=(\d+) Name="stop-the-world \(([^"]+)\)"')
ROLES = {"input", "send_out", "out", "send_back", "back", "output"}
STATES = {"Running", "Runnable", "Syscall", "Waiting", "NotExist"}
WARMUP = 32  # Bench.swift and conn/socket_timing.go


def peak_of(rows, run):
    read, echo = rows["1420/8"]
    j = echo.index(max(echo))
    return {
        "run": run, "batch": j + 1, "echo": echo[j], "read": read[j],
        "stages": {k: v[j] for k, v in rows["stages"].items()},
        "sockets": {d: {k: v[j] for k, v in fields.items()} for d, fields in rows["sockets"].items()},
    }


def capture(work, env, threshold_ns, runs, run_once):
    """Keep at most the current trace and the best previous one in the private workdir."""
    trace, retained = work / "scheduler.trace", work / "selected.trace"
    if trace.exists() or retained.exists():
        raise FileExistsError("unexpected previous trace in capture directory")
    peaks = []
    best = None
    try:
        for run in range(1, runs + 1):
            rows = run_once()
            if not trace.stat().st_size:
                raise ValueError("empty scheduler trace")
            peak = peak_of(rows, run)
            peaks.append(peak)
            if best is None or peak["echo"] > best["echo"]:
                best, begin, batches = peak, rows["starts"][peak["batch"] - 1], len(rows["starts"])
                trace.replace(retained)
            else:
                trace.unlink()
            if peak["echo"] >= threshold_ns:
                break
        retained.replace(trace)
        summary = socket_timing.analyze_trace(work, env, lambda lines: summarize(lines, begin, best, batches))
        return {"threshold": threshold_ns, "triggered": best["echo"] >= threshold_ns,
                "selected_run": best["run"], "peaks": peaks, **summary}
    finally:
        trace.unlink(missing_ok=True)
        retained.unlink(missing_ok=True)


def state_name(state, reason):
    if state == "Waiting":
        return {"network": "network_wait", "sync.(*Cond).Wait": "condition",
                "chan receive": "channel", "chan send": "channel"}.get(reason, "other_wait")
    return state.lower()


def summarize(lines, begin, peak, batches, *, native_spans=None, ready_spans=None):
    """Intersect a Go trace with [begin,end). Never sum simultaneous tasks as elapsed time."""
    end = begin + peak["echo"]
    stages = peak["stages"]
    if end <= begin or sum(stages.values()) != end - begin:
        raise ValueError("invalid batch interval")
    slowest = max(stages, key=stages.get)
    left = begin
    for name, duration in stages.items():
        if name == slowest:
            break
        left += duration
    right = left + stages[slowest]
    states, labels, ready, running = {}, {}, {}, set()
    entered = {}
    roles = {key: {} for key in ROLES}
    focused = {key: {} for key in ROLES}
    totals = dict(any_runnable=0, runnable_without_running=0, longest_runnable=0,
                  no_running=0, stop_the_world=0, gc_pause=0, longest_transition_gap=0)
    last = last_change = begin
    pause = None
    stopped = False
    outputs = 0
    output_at = None

    def account(until):
        nonlocal last
        elapsed = until - last
        if elapsed < 0:
            raise ValueError("out of order Go events")
        if ready:
            totals["any_runnable"] += elapsed
        if not running:
            totals["no_running"] += elapsed
            if ready and pause is None:
                totals["runnable_without_running"] += elapsed
        if pause is not None:
            totals["stop_the_world"] += elapsed
            if pause.startswith("GC "):
                totals["gc_pause"] += elapsed
        overlap = min(until, right) - max(last, left)
        for gid, key in labels.items():
            state = states[gid][1]
            roles[key][state] = roles[key].get(state, 0) + elapsed
            if native_spans is not None and state == "syscall" and elapsed:
                # Keep only the longest contiguous Syscall per actor. The M at
                # entry identifies a native thread, not the goroutine's ID.
                start, machine = entered[gid]
                prior = native_spans.get(key)
                if prior is None or until - start > prior[1] - prior[0]:
                    native_spans[key] = start, until, machine
            if ready_spans is not None and state == "runnable" and elapsed:
                prior = ready_spans.get(key)
                if prior is None or until - ready[gid] > prior[1] - prior[0]:
                    ready_spans[key] = ready[gid], until
            if overlap > 0:
                focused[key][state] = focused[key].get(state, 0) + overlap
        last = until

    for line in lines:
        if "splitter.io" in line:
            match = socket_timing.MARK.search(line)
            if not match:
                raise ValueError("unknown Go trace marker")
            gid, ns, role = match.groups()
            if role == "output":
                # A marker at the end of each 8-packet group, including warmup.
                outputs += 1
                if outputs == WARMUP + peak["batch"]:
                    output_at = int(ns)
                if outputs > 1:
                    if labels.get(gid) != role or stopped:
                        raise ValueError("output worker changed")
                    continue
            if role == "stop":
                if stopped or int(ns) < end:
                    raise ValueError("incomplete Go trace")
                stopped = True
            elif int(ns) > begin or gid in labels or role in labels.values() or gid not in states:
                raise ValueError("missing or ambiguous worker")
            else:
                labels[gid] = role
            continue
        if last == end and pause is None:
            continue
        if "stop-the-world (" in line and "Range" in line:
            match = PAUSE.search(line)
            if not match:
                raise ValueError("unsupported Go pause")
            event, ns, name = match.groups()
            ns = int(ns)
            if ns > begin:
                account(min(end, ns))
            if ns >= end and pause is None:
                continue
            if event == "Begin" and pause is None:
                pause = name
            elif event == "End" and pause == name:
                pause = None
            else:
                raise ValueError("incomplete Go pause")
        elif last != end and " GoID=" in line and "StateTransition" in line:
            match = socket_timing.STATE.search(line)
            if not match:
                raise ValueError("unsupported Go state transition")
            ns, gid, old, new, reason = match.groups()
            ns = int(ns)
            if ns > begin:
                clipped = min(ns, end)
                account(clipped)
                totals["longest_transition_gap"] = max(totals["longest_transition_gap"], clipped - last_change)
                last_change = clipped
            if ns >= end:
                continue
            if new not in STATES or (gid in states and states[gid][0] != old) or (
                    gid not in states and old not in {"Undetermined", "NotExist"}):
                raise ValueError("missing or unknown Go state transition")
            if gid in ready:
                start = ready.pop(gid)
                totals["longest_runnable"] = max(totals["longest_runnable"], ns - start)
            running.discard(gid)
            if new == "Running":
                running.add(gid)
            elif new == "Runnable":
                ready[gid] = max(ns, begin)
            elif new == "Syscall" and native_spans is not None and gid in labels:
                match = re.match(r"M=(\d+) ", line)
                if not match or old != "Running":
                    raise ValueError("missing native thread on syscall entry")
                entered[gid] = max(ns, begin), int(match[1])
            if new == "NotExist":
                if gid in labels:
                    raise ValueError("worker exited before batch completion")
                states.pop(gid, None)
            else:
                states[gid] = new, state_name(new, reason)

    if not stopped or set(labels.values()) != ROLES or pause is not None:
        raise ValueError("missing worker or time boundary")
    if outputs != WARMUP + batches or output_at is None or not end - stages["delivery"] <= output_at <= end:
        raise ValueError("incomplete or misaligned output reads")
    account(end)
    totals["longest_transition_gap"] = max(totals["longest_transition_gap"], end - last_change)
    if ready:
        totals["longest_runnable"] = max(totals["longest_runnable"], end - min(ready.values()))
    if any(sum(row.values()) != end - begin for row in roles.values()) or any(
            sum(row.values()) != right - left for row in focused.values()):
        raise ValueError("missing worker coverage")
    return {"runtime": totals, "workers": roles, "slowest_stage": {"name": slowest, "workers": focused},
            "delivery_after_read_marker": end - output_at}
