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
