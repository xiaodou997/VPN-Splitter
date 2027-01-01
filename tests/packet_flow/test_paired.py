# SPDX-License-Identifier: MIT
"""Timing accounting only. No Go build, socket, or native code is run here."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("paired_bench", Path(__file__).parent / "paired/benchmark.py")
bench = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bench)


class PairedTimingTests(unittest.TestCase):
    def test_stages_use_one_batch_and_account_for_the_entire_echo(self):
        marks = [[100 + i, 200 + 2 * i] for i in range(1, 9)]
        intervals = bench.stage_intervals([100, 200], [12, 18], marks)
        self.assertEqual(list(intervals), list(bench.STAGES))
        self.assertEqual(intervals["input_to_tun"], [1, 2])
        self.assertEqual(intervals["delivery"], [4, 2])
        self.assertEqual([sum(v) for v in zip(*intervals.values())], [12, 18])

    def test_echo_turn_does_not_hide_full_round_trip(self):
        row = {"1420/8": [[1000], [9000]], "stages": {name: [1000] for name in bench.STAGES}}
        output = StringIO()
        with redirect_stdout(output):
            bench.report_tail([("base", row)], ["base"], True)
        lines = output.getvalue().splitlines()
        self.assertIn("base echo 1 9.000 9.000 9.000 9.000", lines)
        self.assertIn("base stage.echo 1 1.000 1.000 1.000 1.000", lines)

    def test_incomplete_or_impossible_timeline_fails(self):
        marks = [[i] for i in range(1, 9)]
        for bad in (marks[:-1], marks[:-1] + [[]], marks[::-1], marks[:-1] + [[11]]):
            with self.subTest(marks=bad), self.assertRaises(ValueError):
                bench.stage_intervals([0], [10], bad)


class SocketTimingTests(unittest.TestCase):
    # First read enters before kernel reception. Second enters later. Send
    # returns after the first packet was observed and before the second.
    marks = [[1, 101], [10, 110], [41, 141], [42, 142],
             [44, 144], [50, 150], [81, 181], [93, 193]]
    times = [[11, 111], [47, 118], [20, 120], [15, 132], [40, 140], [21, 20],
             [51, 151], [58, 158], [60, 160], [52, 161], [80, 180], [30, 21]]
    # A different goroutine (G=7) makes receiver GoID=2 runnable.
    inputs = ([5, 105], [10, 110])
    events = [
        'M=1 P=0 G=6 Log Time=1 Task=0 Category="splitter.io" Message="input"',
        'M=1 P=0 G=4 Log Time=1 Task=0 Category="splitter.io" Message="send_out"',
        'M=1 P=0 G=5 Log Time=1 Task=0 Category="splitter.io" Message="send_back"',
        'M=1 P=0 G=2 Log Time=1 Task=0 Category="splitter.io" Message="out"',
        'M=1 P=0 G=3 Log Time=2 Task=0 Category="splitter.io" Message="back"',
        'M=1 P=0 G=6 StateTransition Time=3 GoID=6 Running->Waiting Reason="sync.(*Cond).Wait"',
        'M=1 P=0 G=8 StateTransition Time=7 GoID=6 Waiting->Runnable Reason=""',
        'M=1 P=0 G=6 StateTransition Time=8 GoID=6 Runnable->Running Reason=""',
        'M=1 P=0 G=4 StateTransition Time=12 GoID=4 Running->Syscall Reason=""',
        'M=1 P=0 G=4 StateTransition Time=16 GoID=4 Syscall->Running Reason=""',
        'M=1 P=0 G=2 StateTransition Time=17 GoID=2 Running->Waiting Reason="network"',
        'M=1 P=0 G=7 StateTransition Time=25 GoID=2 Waiting->Runnable Reason=""',
        'M=1 P=0 G=2 StateTransition Time=29 GoID=2 Runnable->Running Reason=""',
        'M=1 P=0 G=5 StateTransition Time=52 GoID=5 Running->Syscall Reason=""',
        'M=1 P=0 G=5 StateTransition Time=57 GoID=5 Syscall->Running Reason=""',
        'M=1 P=0 G=3 StateTransition Time=61 GoID=3 Running->Runnable Reason="preempted"',
        'M=1 P=0 G=3 StateTransition Time=65 GoID=3 Runnable->Running Reason=""',
        'M=1 P=0 G=2 StateTransition Time=133 GoID=2 Running->Waiting Reason="network"',
        'M=1 P=0 G=9 StateTransition Time=135 GoID=2 Waiting->Runnable Reason=""',
        'M=1 P=0 G=2 StateTransition Time=136 GoID=2 Runnable->Running Reason=""',
        'M=1 P=0 G=4 Log Time=200 Task=0 Category="splitter.io" Message="stop"',
    ]

    def test_receive_windows_and_overlapping_send(self):
        result = bench.socket_timing.socket_intervals(self.marks, self.times)
        self.assertEqual(result["out"]["send_call"], [36, 7])
        self.assertEqual(result["out"]["read_call"], [25, 8])
        self.assertEqual(result["out"]["before_read"], [0, 12])
        self.assertEqual(result["out"]["inside_read"], [20, 8])
        for fields in result.values():
            self.assertEqual([a + b for a, b in zip(fields["before_read"], fields["inside_read"])],
                             fields["kernel_to_return"])

    def test_reject_truncated_or_impossible_samples(self):
        for i, value in [(0, [21, 111]), (1, [9, 118]), (2, [0, 120]), (3, [41, 132]),
                         (4, [42, 140]), (5, [19, 20]), (6, []), (11, [30])]:
            bad = self.times.copy()
            bad[i] = value
            with self.subTest(i=i), self.assertRaises(ValueError):
                bench.socket_timing.socket_intervals(self.marks, bad)

    def test_only_receive_goroutine_waits_after_arrival_count(self):
        result = bench.socket_timing.schedule_windows(self.events, self.times, self.inputs)
        self.assertEqual(result["input"]["condition"], [2, 0])
        self.assertEqual(result["input"]["runnable"], [1, 0])
        self.assertEqual(result["send_out"]["syscall"], [4, 0])
        self.assertEqual(result["send_back"]["syscall"], [5, 0])
        self.assertEqual(result["out"], {"network_wait": [5, 2], "runnable": [4, 1], "syscall": [0, 0]})
        self.assertEqual(result["back"], {"network_wait": [0, 0], "runnable": [4, 0], "syscall": [0, 0]})

    def test_incomplete_or_changed_execution_trace_rejected(self):
        for events in ([], self.events[1:], self.events[:-1], [e for e in self.events if "Time=25 " not in e],
                       self.events[:-1] + [self.events[-1].replace("200", "162")],
                       [event.replace("GoID", "other") for event in self.events]):
            with self.subTest(events=events), self.assertRaises(ValueError):
                bench.socket_timing.schedule_windows(events, self.times, self.inputs)

    def test_changed_or_ambiguous_source_hook_rejected(self):
        for source in ("no match", "hook hook"):
            with self.subTest(source=source), self.assertRaises(ValueError):
                bench.socket_timing.replace_once(source, "hook", "changed")


class StallTests(unittest.TestCase):
    # Only the input reader is ready at the left boundary. Another reader
    # becomes runnable during a GC pause. Neither gets CPU until time 18.
    peak = {"echo": 10, "batch": 2, "stages": {"input_to_tun": 6, "delivery": 4}}
    output = 'M=1 P=0 G=8 Log Time=19 Task=0 Category="splitter.io" Message="output"'
    events = [
        f'M=1 P=0 G=1 StateTransition Time=0 GoID={i} Undetermined->Waiting Reason="network"'
        for i in (2, 3, 4, 5, 6, 8)
    ] + SocketTimingTests.events[:5] + [output.replace("Time=19", "Time=3")] * 33 + [
        'M=1 P=0 G=7 StateTransition Time=5 GoID=6 Waiting->Runnable Reason=""',
        'M=1 P=0 G=7 RangeBegin Time=12 Name="stop-the-world (GC sweep termination)"',
        'M=1 P=0 G=7 StateTransition Time=13 GoID=2 Waiting->Runnable Reason=""',
        'M=1 P=0 G=7 RangeEnd Time=15 Name="stop-the-world (GC sweep termination)"',
        'M=1 P=0 G=6 StateTransition Time=18 GoID=6 Runnable->Running Reason=""',
        'M=1 P=0 G=6 StateTransition Time=19 GoID=6 Running->Syscall Reason=""',
        output,
        SocketTimingTests.events[-1],
    ]

    def test_clip_union_and_exclude_gc_from_unserved_time(self):
        summary = bench.stall.summarize(self.events, 10, self.peak, 2)
        self.assertEqual(summary["runtime"], {
            "any_runnable": 10, "runnable_without_running": 6, "longest_runnable": 8,
            "no_running": 9, "stop_the_world": 3, "gc_pause": 3, "longest_transition_gap": 5})
        self.assertEqual(summary["workers"]["input"], {"runnable": 8, "running": 1, "syscall": 1})
        self.assertEqual(summary["workers"]["out"], {"network_wait": 3, "runnable": 7})
        self.assertEqual(summary["slowest_stage"]["name"], "input_to_tun")
        self.assertEqual(summary["slowest_stage"]["workers"]["input"], {"runnable": 6})
        self.assertEqual(summary["delivery_after_read_marker"], 1)
        for row in summary["workers"].values():
            self.assertEqual(sum(row.values()), 10)

    def test_reject_missing_or_inconsistent_events(self):
        for dropped in (0, 6, -8, -7, -5, -2, -1):
            bad = self.events.copy()
            bad.pop(dropped)
            with self.subTest(dropped=dropped), self.assertRaises(ValueError):
                bench.stall.summarize(bad, 10, self.peak, 2)
        for before, after in [("Time=13", "Time=11"), ("Time=200", "Time=19"),
                              ("Runnable->Running", "Runnable->NotExist"), ("Time=2 ", "Time=21 "),
                              (self.output, self.output.replace("G=8", "G=9")),
                              (self.output, self.output.replace("Time=19", "Time=15"))]:
            with self.subTest(before=before), self.assertRaises(ValueError):
                bench.stall.summarize([e.replace(before, after) for e in self.events], 10, self.peak, 2)

    def test_select_trace_and_batch_together_and_stop_at_threshold(self):
        for threshold, attempts in [(10, 2), (12, 3)]:
            with self.subTest(threshold=threshold), TemporaryDirectory() as directory:
                work = Path(directory)
                trace = work / "scheduler.trace"
                lengths = iter([8, 10, 9])

                def run_once():
                    length = next(lengths)
                    trace.write_text(str(length))
                    return {"1420/8": [[2, 3], [4, length]], "starts": [1, 10],
                            "stages": {"input_to_tun": [1, length - 4], "delivery": [3, 4]},
                            "sockets": {"out": {"send_call": [5, 6]}}}

                def decode(folder, env, analyze):
                    self.assertEqual(trace.read_text(), "10")
                    return analyze(self.events)

                with patch.object(bench.socket_timing, "analyze_trace", decode):
                    result = bench.stall.capture(work, {}, threshold, 3, run_once)
                self.assertEqual(result["selected_run"], 2)
                self.assertEqual(result["triggered"], threshold == 10)
                self.assertEqual(len(result["peaks"]), attempts)
                self.assertEqual(result["peaks"][1], {
                    "run": 2, "batch": 2, "echo": 10, "read": 3,
                    "stages": self.peak["stages"], "sockets": {"out": {"send_call": 6}}})
                self.assertEqual(result["workers"]["input"]["runnable"], 8)
                self.assertEqual(list(work.iterdir()), [])

    def test_failed_run_cleans_both_traces(self):
        with TemporaryDirectory() as directory:
            work = Path(directory)

            def run_once():
                (work / "scheduler.trace").write_text("private")
                if (work / "selected.trace").exists():
                    raise ValueError("failed measurement")
                return {"1420/8": [[2], [4]], "starts": [1], "stages": {}, "sockets": {}}

            with self.assertRaisesRegex(ValueError, "failed measurement"):
                bench.stall.capture(work, {}, 100, 2, run_once)
            self.assertEqual(list(work.iterdir()), [])

    def test_decode_failure_cleans_capture_and_existing_files_are_never_reused(self):
        with TemporaryDirectory() as directory:
            work = Path(directory)
            trace = work / "scheduler.trace"

            def run_once():
                trace.write_text("private")
                return {"1420/8": [[2], [4]], "starts": [1], "stages": {"delivery": [4]}, "sockets": {}}

            with patch.object(bench.socket_timing, "analyze_trace", side_effect=ValueError("bad trace")):
                with self.assertRaisesRegex(ValueError, "bad trace"):
                    bench.stall.capture(work, {}, 4, 1, run_once)
            self.assertEqual(list(work.iterdir()), [])
            trace.write_text("existing")
            with self.assertRaises(FileExistsError):
                bench.stall.capture(work, {}, 4, 1, run_once)
            self.assertEqual(trace.read_text(), "existing")

    def test_invalid_or_unbounded_capture_rejected_before_build(self):
        for args in ("--capture-ms 1", "--runs 1", "--capture-ms 0 --transport udp4",
                     "--capture-ms 10000 --transport udp4", "--capture-ms 2 --transport udp4 --runs 65",
                     "--capture-ms 2 --transport udp6 --runs 0", "--capture-ms 3 --transport udp4 --compare"):
            with self.subTest(args=args), patch("sys.argv", ["benchmark", *args.split()]), redirect_stderr(StringIO()):
                with self.assertRaises(SystemExit) as error:
                    bench.main()
                self.assertEqual(error.exception.code, 2)


class SystemTraceTests(unittest.TestCase):
    markers = [i * 100 for i in range(16)]
    clocks = [(m + 999, m + 1001) for m in markers]
    records = [("clock", m, 0, 10, None) for m in markers] + [
        ("thread-state", 700, 800, 10, "Blocked"),
        ("thread-state", 710, 750, 20, "Running"),
        ("thread-state", 750, 775, 20, "Preempted"),
        ("thread-state", 775, 810, 20, "Running"),
        ("syscall", 710, 748, 20, "BSC_recvmsg"),
        ("syscall", 753, 781, 20, "BSC_sendmsg"),
        ("syscall", 764, 766, 20, "private_call_name"),
    ]

    def test_clock_intersection_and_rejection_of_drift_or_missing_marks(self):
        align = bench.system_trace.align
        self.assertEqual(align(self.clocks, self.markers, 1720, 1790), (1000, 2))
        for stamps in (self.markers[:-1], self.markers[::-1], self.markers[:-1] + [1503]):
            with self.subTest(stamps=stamps), self.assertRaises(ValueError):
                align(self.clocks, stamps, 1720, 1790)
        with self.assertRaises(ValueError):
            align(self.clocks, self.markers, 1700, 1790)

    def test_thread_identity_is_one_to_one(self):
        rows = [f"clock 3 {a} {b}" for a, b in self.clocks] + ["native 42 20"]
        self.assertEqual(bench.system_trace.identities(rows), (3, self.clocks, {42: 20}))
        for line in ("native 42 30", "native 43 20", "native 0 22", "clock 4 60 70"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                bench.system_trace.identities(rows + [line])

    def test_native_intervals_are_clipped_and_do_not_sum_overlapping_calls(self):
        r = bench.system_trace.correlate(self.records, self.clocks, {42: 20},
                                         {"out": (1745, 1785, 42)}, 1720, 1790)
        self.assertEqual(r["driver"]["states"], {"Blocked": 70})
        self.assertEqual(r["recvmsg"]["longest"]["duration"], 28)
        self.assertEqual(r["longest_go_syscalls"]["out"], {
            "duration": 40, "states": {"Running": 15, "Preempted": 25},
            "longest_calls": {"recvmsg": 3, "sendmsg": 28, "other": 2}})
        self.assertNotIn("private_call_name", str(r))

    def test_missing_mapping_gap_overlap_or_unknown_state_rejected(self):
        for tid, change in [(2, None), (20, None), (20, ("thread-state", 750, 775, 20, "Unknown")),
                            (20, ("thread-state", 749, 775, 20, "Running"))]:
            events = list(self.records)
            if tid == 20:
                events.pop(18)
            if change:
                events.append(change)
            with self.subTest(tid=tid, change=change), self.assertRaises(ValueError):
                bench.system_trace.correlate(events, self.clocks, {42: tid}, {"out": (1745, 1785, 42)}, 1720, 1790)

    def test_xml_references_pid_filter_and_payload_accounting(self):
        xml = """<trace><node><row><start-time>5</start-time><thread id="1"><tid>23</tid></thread>
        <syscall id="2">BSC_recvmsg</syscall><duration id="3">4</duration><process id="4"><pid>11</pid></process>
        <duration-on-core id="5">2</duration-on-core><sentinel/><a/><a/><a/><a/>
        <syscall-return id="6">1452</syscall-return><syscall-return id="7">0</syscall-return></row>
        <row><start-time>10</start-time><thread ref="1"/><syscall ref="2"/><duration ref="3"/><process ref="4"/>
        <duration-on-core ref="5"/><sentinel/><a/><a/><a/><a/><syscall-return ref="7"/>
        <syscall-return>35</syscall-return></row></node><node>
        <row><start-time>1</start-time><thread ref="1"/><thread-state>Running</thread-state>
        <duration ref="3"/><process ref="4"/></row></node></trace>"""
        stats = {k: {"count": 0, "on_core": 0} for k in ("recvmsg", "would_block")}
        export = bench.system_trace.export_rows
        self.assertEqual(list(export(StringIO(xml), 12, stats)), [])
        self.assertEqual(list(export(StringIO(xml), 11, stats)), [
            ("syscall", 5, 9, 23, "BSC_recvmsg"), ("syscall", 10, 14, 23, "BSC_recvmsg"),
            ("thread-state", 1, 5, 23, "Running")])
        self.assertEqual(stats["recvmsg"], {"count": 1, "on_core": 2})
        self.assertEqual(stats["would_block"], {"count": 1, "on_core": 2})
        with self.assertRaises(ValueError):
            list(export(StringIO(xml.replace('ref="2"', 'ref="9"')), 11, stats))

    def test_capture_uses_machine_at_entry_and_only_longest_span(self):
        events = StallTests.events[:-2] + [
            'M=2 P=0 G=6 StateTransition Time=22 GoID=6 Syscall->Running Reason=""',
            'M=3 P=1 G=6 StateTransition Time=24 GoID=6 Running->Syscall Reason=""',
            StallTests.output.replace("Time=19", "Time=29"), StallTests.events[-1]]
        peak = {"echo": 20, "batch": 2, "stages": {"delivery": 20}}
        native, ready = {}, {}
        bench.stall.summarize(events, 10, peak, 2, native_spans=native, ready_spans=ready)
        self.assertEqual(native, {"input": (24, 30, 3)})
        self.assertEqual(ready, {"input": (10, 18), "out": (13, 30)})

    def test_process_timeline_deduplicates_threads_and_prioritizes_running(self):
        states = {10: [(0, 15, "Running"), (15, 25, "Runnable")],
                  20: [(2, 12, "Preempted"), (12, 20, "Running"), (20, 24, "Blocked")],
                  30: [(21, 24, "Preempted")]}
        self.assertEqual(bench.system_trace.process_activity(states, 10, 30), {
            "duration": 20, "running": 10, "ready_only": 5, "neither_observed": 5})

    def test_single_target_only(self):
        for args in ("", "--transport udp4 --compare", "--transport udp6 --runs 2", "--transport udp4 --capture-ms 2"):
            with patch("sys.argv", ["benchmark", "--system-trace", *args.split()]), redirect_stderr(StringIO()):
                with self.assertRaises(SystemExit) as error:
                    bench.main()
                self.assertEqual(error.exception.code, 2)

    def test_system_recording_only_launches_the_private_loopback_target(self):
        with TemporaryDirectory() as directory, patch("subprocess.run") as run:
            work = Path(directory)
            with self.assertRaises(ValueError):
                bench.system_trace.record(work, {"PAIR_NETWORK": "memory"})
            run.assert_not_called()
            (work / "measurements").write_text("clock 3 40 42\n1420 8 []\n[20]\nverified 0\n")
            stdout, stderr = bench.system_trace.record(work, {"PAIR_NETWORK": "udp6"})
            command = run.call_args.args[0]
            self.assertEqual(command[-4:], ["--launch", "--", work / "bench", "--tail"])
            self.assertIn("PAIR_NETWORK=udp6", command)
            self.assertNotIn("--all-processes", command)
            self.assertNotIn("--attach", command)
            self.assertEqual(stdout, "1420 8 []\nverified 0")
            self.assertIn("[20]", stderr)

    def test_native_summary_requires_complete_datagram_counts(self):
        with patch.object(bench.system_trace, "export_rows", return_value=iter(self.records)):
            with self.assertRaisesRegex(ValueError, "payload count"):
                bench.system_trace.native_summary(None, 3, self.clocks, {42: 20},
                                                  {"out": (1745, 1785, 42)}, 1720, 1790)
