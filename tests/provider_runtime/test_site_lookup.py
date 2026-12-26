# SPDX-License-Identifier: MIT
"""The question for a website's address, sent by the real code to a synthetic resolver on 127.0.0.1."""
from collections import Counter
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).with_name('fixtures')


def encoded(name):
    return b''.join(bytes([len(label)]) + label.encode() for label in name.split('.')) + b'\0'


def record(owner, kind, content):
    return owner + struct.pack('!HHIH', kind, 1, 60, len(content)) + content


class Resolver(threading.Thread):
    """Answers by name, so that every name is one case."""
    def __init__(self):
        super().__init__(daemon=True)
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.socket.bind(('127.0.0.1', 0))
        self.asked = Counter()
        self.problems = []

    def run(self):
        while True:
            try:
                data, sender = self.socket.recvfrom(4096)
            except OSError:
                return
            number, flags, questions = struct.unpack('!HHH', data[:6])
            labels, at = [], 12
            while data[at]:
                labels.append(data[at + 1:at + 1 + data[at]].decode())
                at += data[at] + 1
            name = '.'.join(labels)
            six = data[at + 1:] == b'\0\x1c\0\1'
            if (flags, questions) != (0x0100, 1) or not (six or data[at + 1:] == b'\0\1\0\1'):
                self.problems.append(data)
            self.asked[name + (' 6' if six else '')] += 1
            question = data[12:]

            def reply(*answers, code=0, number=number, question=question):
                head = struct.pack('!HHHHHH', number, 0x8180 | code, 1, len(answers), 0, 0)
                self.socket.sendto(head + question + b''.join(answers), sender)
            me, address = b'\xc0\x0c', lambda last: socket.inet_aton('198.51.100.' + str(last))
            if six:
                match name:
                    case 'six.test' | 'both.test': reply(record(me, 28, socket.inet_pton(socket.AF_INET6, '2001:db8::6')))
                    case 'silent.test' | 'half.test': pass
                    case 'refused.test': reply(code=5)
                    case _: reply()
                continue
            match name:
                case 'plain.test': reply(record(me, 1, address(1)), record(me, 1, address(2)))
                case 'alias.test':
                    reply(record(me, 5, encoded('edge.test')), record(encoded('edge.test'), 1, address(3)), record(encoded('other.test'), 1, address(99)))
                case 'forged.test':  # Another number, another question, then the real one.
                    reply(record(me, 1, address(66)), number=number ^ 1)
                    reply(record(me, 1, address(67)), question=encoded('elsewhere.test') + b'\0\1\0\1')
                    self.socket.sendto(b'\0', sender)
                    reply(record(me, 1, address(4)))
                case 'lost.test' if self.asked[name] > 1: reply(record(me, 1, address(5)))
                case 'missing.test': reply(code=3)
                case 'refused.test': reply(code=5)
                case 'both.test' | 'half.test': reply(record(me, 1, address(6)))
                case 'six.test': reply()


class SiteLookupTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'darwin', 'NOT RUN: Apple Network framework')
    def test_real_questions_on_loopback(self):
        with tempfile.TemporaryDirectory(prefix='vpnsplitter-sites-') as temp:
            work, built = Path(temp), []
            swift = ['swiftc', '-target', 'arm64-apple-macos26.0', '-swift-version', '6', '-warnings-as-errors', '-I', temp, '-L', temp]

            def run(arguments, timeout=120):
                done = subprocess.run(arguments, capture_output=True, text=True, cwd=work, timeout=timeout)
                self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
                return done.stdout
            for name in ['PolicyCore', 'AppCore', 'ProviderConfiguration', 'ManagedSettings']:
                run([*swift, '-D', 'SWIFT_PACKAGE', '-emit-library', '-emit-module', '-module-name', name, *['-l' + n for n in built],
                     *map(str, sorted((ROOT / 'Packages' / name / 'Sources' / name).glob('*.swift'))), '-o', str(work / f'lib{name}.dylib')])
                built.append(name)
            run([*swift, '-parse-as-library', *['-l' + n for n in built],
                 *[str(ROOT / 'integrations/wireguard' / n) for n in ['ManagedServerNames.swift', 'ManagedSiteLookup.swift']],
                 str(FIXTURES / 'SiteLookupHarness.swift'), '-Xlinker', '-rpath', '-Xlinker', temp, '-o', str(work / 'harness')])
            resolver = Resolver()
            resolver.start()
            self.addCleanup(resolver.socket.close)
            names = ['plain.test', 'alias.test', 'forged.test', 'lost.test', 'missing.test', 'refused.test', 'six.test', 'both.test', 'half.test', 'silent.test']
            lines = dict(line.split('=', 1) for line in run([str(work / 'harness'), str(resolver.socket.getsockname()[1]), *names], 30).splitlines())
        self.assertEqual(lines, {
            'plain.test': '198.51.100.1,198.51.100.2', 'alias.test': '198.51.100.3', 'forged.test': '198.51.100.4', 'lost.test': '198.51.100.5',
            'missing.test': ' open', 'refused.test': ' open', 'six.test': '2001:db8::6', 'both.test': '198.51.100.6,2001:db8::6',
            'half.test': '198.51.100.6 open', 'silent.test': ' open', 'blind': ' open', 'localhost': '127.0.0.1,::1',
            'pauses': '3.0 seconds,6.0 seconds,12.0 seconds,24.0 seconds,48.0 seconds,60.0 seconds,60.0 seconds 60.0 seconds'})
        self.assertEqual(resolver.problems, [])
        twice = {'lost.test', 'refused.test', 'refused.test 6', 'silent.test', 'silent.test 6', 'half.test 6'}
        self.assertEqual(resolver.asked, {asked: 2 if asked in twice else 1 for name in names for asked in (name, name + ' 6')})
        print('site-lookup=PASS lookup_network_framework=ACTUAL resolver=SYNTHETIC tunnel=NOT_TESTED')


if __name__ == '__main__':
    unittest.main()
