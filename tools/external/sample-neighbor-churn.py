#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read-only IPv4 table sampler. Keep row identity in memory for one interval.
Persist only counts, classes and monotonic timestamps, never addresses or hashes.
A failed read starts a gap, not a mass removal followed by a mass addition.
"""
import argparse
import collections
import json
import os
import re
import subprocess
import time


def table_lines():
    try:
        result = subprocess.run(['/usr/sbin/netstat', '-rn', '-f', 'inet'],
                                capture_output=True, text=True, timeout=5,
                                env={'LC_ALL': 'C', 'LANG': 'C', 'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'})
        return result.stdout.splitlines() if result.returncode == 0 else None
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        return None


def rows_for(lines, interface):
    """Return semantic rows for one interface, or None if this sample is unusable."""
    rows = set()
    header = None
    internet = False
    count = 0
    for line in lines or ():
        fields = line.split()
        if not fields or fields == ['Routing', 'tables']:
            continue
        if fields == ['Internet:'] and not internet:
            internet = True
            continue
        if fields[0] == 'Destination' and internet and header is None:
            if fields not in (['Destination', 'Gateway', 'Flags', 'Netif', 'Expire'],
                              ['Destination', 'Gateway', 'Flags', 'Refs', 'Use', 'Netif', 'Expire']):
                return None
            header = fields
            netif = header.index('Netif')
            continue
        count += 1
        if not header or count > 8192 or len(line) > 1024 or len(fields) not in (len(header)-1, len(header)):
            return None
        expiry = fields[-1] if len(fields) == len(header) else None
        if expiry not in (None, '!') and not re.fullmatch('[0-9]+', expiry):
            return None
        if not all(re.fullmatch('[0-9]+', x) for x in fields[3:netif]):
            return None
        target, gateway, flags = fields[:3]
        if not re.fullmatch('[UGHRDMmdCXLS12Wc3BbIiYrg]+', flags):
            return None
        if fields[netif] == interface:
            rows.add((target, gateway, flags, expiry == '!'))
    return rows or None


def epoch_neighbor(row):
    target, _, flags, _ = row
    return flags in ('UHLWI', 'UHLWIi') and ('/' not in target or target.endswith('/32'))


def shape_of(row):
    target, _, flags, _ = row
    prefix = '/32' if target.endswith('/32') else ('/other' if '/' in target else '/host')
    return ('cloned' if 'W' in flags else 'other') + prefix


def summary(previous, rows):
    comparable = previous is not None and rows is not None
    added = rows - previous if comparable else set()
    removed = previous - rows if comparable else set()
    return dict(schema=2, sample_state=('unavailable' if rows is None else
                                       'delta' if comparable else 'baseline'),
                rows_total=len(rows) if rows is not None else None,
                cloned_rows=sum('W' in r[2] for r in rows) if rows is not None else None,
                epoch_neighbor_rows=sum(map(epoch_neighbor, rows)) if rows is not None else None,
                shapes=collections.Counter(map(shape_of, rows or ())),
                added_count=len(added) if comparable else None,
                removed_count=len(removed) if comparable else None,
                epoch_neighbor_added=sum(map(epoch_neighbor, added)) if comparable else None,
                epoch_neighbor_removed=sum(map(epoch_neighbor, removed)) if comparable else None,
                churn_shapes=collections.Counter(map(shape_of, added | removed)) if comparable else None,
                network_writes='NONE', raw_addresses='NOT_RECORDED')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--interface', required=True)
    parser.add_argument('--output', type=str, required=True)
    parser.add_argument('--seconds', type=int, default=600)
    parser.add_argument('--interval', type=float, default=5.0)
    args = parser.parse_args()
    if not re.fullmatch(r'en[0-9]+', args.interface):
        parser.error('requires a physical en interface')
    if not 1 <= args.seconds <= 7200 or not 0.5 <= args.interval <= 60:
        parser.error('duration 1..7200 s, interval 0.5..60 s')
    fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    previous = None
    deltas = gaps = 0
    start = time.monotonic()
    with os.fdopen(fd, 'w') as output:
        while time.monotonic() - start < args.seconds:
            begin = time.monotonic_ns()
            rows = rows_for(table_lines(), args.interface)
            record = summary(previous, rows)
            record.update(sample_begin_ns=begin, sample_end_ns=time.monotonic_ns())
            deltas += record['sample_state'] == 'delta'
            gaps += record['sample_state'] == 'unavailable'
            output.write(json.dumps(record) + '\n'); output.flush()
            previous = rows
            time.sleep(min(args.interval, max(0, start + args.seconds - time.monotonic())))
    print(f'sampler_finished=true deltas={deltas} gaps={gaps} network_writes=NONE raw_addresses=NOT_RECORDED')
    if gaps or not deltas:
        raise SystemExit(2)


if __name__ == '__main__':
    main()
