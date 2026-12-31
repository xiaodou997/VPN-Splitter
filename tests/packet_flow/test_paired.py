# SPDX-License-Identifier: MIT
"""Timing accounting only. No Go build, socket, or native code is run here."""
from contextlib import redirect_stdout
import importlib.util
from io import StringIO
from pathlib import Path
import unittest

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
