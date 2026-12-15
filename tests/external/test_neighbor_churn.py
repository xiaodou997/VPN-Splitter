# SPDX-License-Identifier: MIT
"""Synthetic netstat samples only. No live network reads."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

script = Path(__file__).resolve().parents[2] / 'tools/external/sample-neighbor-churn.py'
spec = importlib.util.spec_from_file_location('churn_sampler', script)
sampler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sampler)
HEADER = ['Routing tables', '', 'Internet:', 'Destination Gateway Flags Netif Expire']
LAN = '192.0.2 link#7 UCS en7 !'
CACHE = '192.0.2.5 a:b:c:d:e:f UHLWIi en7 21'


class NeighborSamplerTests(unittest.TestCase):
    def test_expire_is_not_interface(self):
        rows = sampler.rows_for(HEADER + [LAN, CACHE, '192.0.2.6 link#7 UHLWI en7',
                                          '198.51.100.9 link#8 UHLWI en8 7'], 'en7')
        self.assertEqual(len(rows), 3)

    def test_extended_header_and_expire_countdown(self):
        header = HEADER[:3] + ['Destination Gateway Flags Refs Use Netif Expire']
        a = sampler.rows_for(header + [CACHE.replace(' en7', ' 1 200 en7')], 'en7')
        b = sampler.rows_for(header + [CACHE.replace(' en7 21', ' 2 300 en7 1')], 'en7')
        self.assertTrue(a)
        self.assertEqual(a, b)
        self.assertNotEqual(a, sampler.rows_for(header + [CACHE.replace(' en7 21', ' 2 300 en7 !')], 'en7'))

    def test_missing_and_invalid_data_are_never_churn(self):
        valid = sampler.rows_for(HEADER + [LAN, CACHE], 'en7')
        for lines in [None, [], HEADER, HEADER + [LAN, 'broken'], HEADER + [LAN, CACHE + ' extra'],
                      HEADER + [CACHE.replace('21', 'invalid')], HEADER + [CACHE.replace('UHLWIi', 'U?')],
                      HEADER + [CACHE.replace('en7', 'en1')]]:
            self.assertIsNone(sampler.rows_for(lines, 'en7'))
            self.assertIsNone(sampler.summary(valid, None)['removed_count'])
        self.assertIsNone(sampler.summary(None, valid)['added_count'])
        with patch.object(sampler.subprocess, 'run', side_effect=OSError):
            self.assertIsNone(sampler.table_lines())

    def test_cli_does_not_compare_across_a_failed_observation(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / 'summary.jsonl'
            args = ['sample', '--interface', 'en7', '--output', str(output), '--seconds', '4', '--interval', '1']
            with patch('sys.argv', args), patch.object(sampler, 'table_lines', side_effect=[
                    HEADER + [LAN], None, HEADER + [LAN, CACHE], HEADER + [LAN]]), \
                    patch.object(sampler.time, 'monotonic', side_effect=[0, 0, 0, 1, 1, 2, 2, 3, 3, 4]), \
                    patch.object(sampler.time, 'sleep'), patch('builtins.print'):
                with self.assertRaises(SystemExit) as error:
                    sampler.main()
            self.assertEqual(error.exception.code, 2)
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            samples = [json.loads(line) for line in output.read_text().splitlines()]
            self.assertEqual([r['sample_state'] for r in samples], ['baseline', 'unavailable', 'baseline', 'delta'])
            self.assertEqual([r['removed_count'] for r in samples], [None, None, None, 1])
            self.assertNotIn('192.0.2', output.read_text())

    def test_epoch_pattern_is_exact_and_addresses_are_never_serialized(self):
        previous = sampler.rows_for(HEADER + [LAN], 'en7')
        rows = sampler.rows_for(HEADER + [LAN, CACHE, CACHE.replace('UHLWIi', 'UHLWIir'),
                                         '198.51.100.0/24 link#7 UHLWI en7'], 'en7')
        record = sampler.summary(previous, rows)
        self.assertEqual(record['added_count'], 3)
        self.assertEqual(record['cloned_rows'], 3)
        self.assertEqual(record['epoch_neighbor_rows'], 1)
        self.assertEqual(record['epoch_neighbor_added'], 1)
        self.assertEqual(sampler.summary(rows, previous)['epoch_neighbor_removed'], 1)
        self.assertEqual(sampler.summary(rows, rows)['removed_count'], 0)
        for raw in ['192.0.', '198.51.', 'en7', 'link#7', 'a:b:c:d:e:f']:
            self.assertNotIn(raw, json.dumps(record))
