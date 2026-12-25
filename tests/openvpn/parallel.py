# SPDX-License-Identifier: MIT
"""Runs the OpenVPN tests, every engine test in a process of its own: most of them wait for timers.

Without the built engine only the contracts and the session with a double run, and that is said.
"""
import concurrent.futures
import os
import pathlib
import subprocess
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent


def names(suite):
    for item in suite:
        yield from names(item) if isinstance(item, unittest.TestSuite) else [item.id()]


def built():
    sys.path.insert(0, str(HERE.parents[1] / "tools/openvpn"))
    import engine
    try:
        folders = engine.prepare(False, tests=True, make=False)
    except engine.BuildError as error:
        print(f"real engine: NOT RUN ({error})", flush=True)
        return False
    os.environ.update(OPENVPN_ENGINE=str(folders["engine"]), OPENVPN_TOOLS=str(folders["tests"]))
    return True


def run(name):
    result = subprocess.run([sys.executable, "-m", "unittest", name], cwd=HERE, capture_output=True, text=True, timeout=300)
    return name, result.returncode, result.stderr


def main():
    real = built()
    sys.path.insert(0, str(HERE))
    wanted = sys.argv[1:]
    # The session tests share one build of the Swift modules, so they stay together.
    tests = ["test_session", "test_contracts"] + (list(names(unittest.defaultTestLoader.loadTestsFromName("test_engine"))) if real else [])
    tests = [name for name in tests if not wanted or any(part in name for part in wanted)]
    failed = 0
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        for name, code, text in pool.map(run, tests):
            print(("ok    " if code == 0 else "FAIL  ") + name.split(".")[-1], flush=True)
            if code:
                failed += 1
                print(text)
    print(f"{len(tests) - failed}/{len(tests)} passed")
    return 1 if failed or not tests else 0


if __name__ == "__main__":
    raise SystemExit(main())
