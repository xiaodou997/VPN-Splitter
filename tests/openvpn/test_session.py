# SPDX-License-Identifier: MIT
"""The extension's OpenVPN run: its own code with a double in place of the engine, then with the real one."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(HERE), str(ROOT / "tests/provider_runtime")]
import loopback  # noqa: E402
import runtime_modules  # noqa: E402

ENGINE, TOOLS = os.environ.get("OPENVPN_ENGINE"), os.environ.get("OPENVPN_TOOLS")
SESSION = [ROOT / "integrations/wireguard/ManagedTunnelSession.swift", ROOT / "integrations/wireguard/ManagedSites.swift", ROOT / "integrations/wireguard/ManagedNames.swift", ROOT / "integrations/wireguard/ManagedTunnelPaths.swift",
           ROOT / "integrations/openvpn/ManagedOpenVPNSession.swift"]
FIXTURES = HERE / "fixtures"
DOUBLES = [runtime_modules.FIXTURES / "NativeRuntimeDoubles.swift", runtime_modules.FIXTURES / "SiteLookupDouble.swift", runtime_modules.FIXTURES / "WildcardPackets.swift",
           FIXTURES / "OpenVPNSystemDoubles.swift", FIXTURES / "OpenVPNSessionRun.swift"]
LIBRARIES = ["-lc++", "-framework", "CoreFoundation", "-framework", "SystemConfiguration", "-framework", "IOKit", "-framework", "CoreServices"]


class Session(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="ovpn-session-")
        cls.addClassCleanup(temporary.cleanup)
        cls.work = Path(temporary.name)
        cls.swift, cls.built, _ = runtime_modules.build(cls.work, cls.run_tool)
        with ThreadPoolExecutor() as pool:
            cls.scenarios = pool.submit(cls.program, "scenarios", FIXTURES / "OpenVPNEngineDouble.swift", FIXTURES / "OpenVPNSessionHarness.swift")
            cls.loopback = pool.submit(cls.program, "loopback", ROOT / "integrations/openvpn/OpenVPNEngine.swift", FIXTURES / "OpenVPNLoopbackHarness.swift",
                                       extra=["-I", ENGINE, str(Path(ENGINE) / "libsplitter-openvpn.a"), *LIBRARIES]) if ENGINE and TOOLS else None

    @classmethod
    def run_tool(cls, arguments):
        done = subprocess.run(arguments, capture_output=True, text=True, cwd=cls.work, timeout=180)
        if done.returncode:
            raise AssertionError(done.stdout + done.stderr)
        return done.stdout

    @classmethod
    def program(cls, name, *files, extra=()):
        target = cls.work / name
        cls.run_tool([*cls.swift, "-parse-as-library", *["-l" + n for n in cls.built], *map(str, [*SESSION, *DOUBLES, *files]), *extra,
                       "-Xlinker", "-rpath", "-Xlinker", str(cls.work), "-o", str(target)])
        return target

    def test_scenarios_with_a_double_of_the_engine(self):
        result = self.run_tool([str(self.scenarios.result())])
        self.assertIn("openvpn-session=PASS scenarios=42", result)
        print(result.strip())

    @unittest.skipUnless(ENGINE and TOOLS, "NOT RUN: needs the built engine")
    def test_the_real_engine_against_a_real_server(self):
        program = self.loopback.result()
        lab = loopback.Lab(TOOLS)
        self.addCleanup(lab.close)

        def run(server, **values):
            serving = lab.server(**server)
            self.addCleanup(serving.close)
            path = lab.directory / f"session-{serving.port}.ovpn"
            path.write_text(lab.profile(serving.port, transport=server.get("transport", "udp"), wrap=server.get("wrap", "none"))
                            .replace("remote 127.0.0.1", "remote server.invalid"))
            driver = loopback.Process([program, path, values.get("name", loopback.NAME), values.get("password", loopback.PASSWORD)])
            self.addCleanup(driver.close)
            return serving, driver

        for server in ({"transport": "udp", "wrap": "crypt"}, {"transport": "tcp", "wrap": "auth"}):
            with self.subTest(**server):
                _, driver = run(server)
                self.assertTrue(driver.until("CONNECTED", 30).startswith("CONNECTED handshake=true 198.51.100.0"))
                driver.say("send 1 1420")
                self.assertEqual(driver.until("RECEIVED"), "RECEIVED 1 same=true")
                driver.say("mixed")
                self.assertEqual(driver.until("MIXED"), "MIXED ok")
                driver.say("duplicate")
                self.assertEqual(driver.until("DUPLICATE"), "DUPLICATE ok")
                driver.say("send 3 84")
                self.assertEqual(driver.until("RECEIVED"), "RECEIVED 3 same=true")
                driver.say("send 60 1300")
                self.assertEqual(driver.until("RECEIVED"), "RECEIVED 60 same=true")
                if server["transport"] == "udp":
                    driver.say("network")
                    self.assertEqual(driver.until("RESUMED", 30), "RESUMED apply=1")
                    driver.say("send 5 200")
                    self.assertEqual(driver.until("RECEIVED"), "RECEIVED 5 same=true")
                # No IPv6 on this server: refused on the spot, and nothing of it leaves the Mac.
                driver.say("six 4")
                self.assertEqual(driver.until("RECEIVED"), "RECEIVED 4 refused=4 same=0")
                # ADR-MG-INFO-01: whole packets that passed, and the place of the server in the file.
                passed = 1420 + (83 + 1311 + 83) + (79 + 97) + 3 * 84 + 60 * 1300 + (5 * 200 if server["transport"] == "udp" else 0)
                driver.say("traffic")
                self.assertEqual(driver.until("TRAFFIC"), f"TRAFFIC server=0 sent={passed} received={passed}")
                driver.say("stop")
                self.assertEqual(driver.until("FINISHED"), "FINISHED clear=1 cancel=0")
        push = loopback.REPLY + ",ifconfig-ipv6 fd00:8::2/64 fd00:8::1,route-ipv6 2001:db8::/32"
        _, driver = run({"push": push})
        driver.until("CONNECTED", 30)
        driver.say("six 4")
        self.assertEqual(driver.until("RECEIVED"), "RECEIVED 4 refused=0 same=4")
        driver.say("short-tail")
        self.assertEqual(driver.until("SHORT"), "SHORT ok")
        driver.say("stop")
        driver.until("FINISHED")
        _, driver = run({})
        driver.until("CONNECTED", 30)
        driver.say("stop-busy")
        self.assertEqual(driver.until("FINISHED", 12), "FINISHED clear=1 cancel=0")
        _, driver = run({}, password="wrong")
        self.assertEqual(driver.until("FAILED", 30), "FAILED 11")
        self.assertEqual(driver.until("FINISHED"), "FINISHED clear=0")


if __name__ == "__main__":
    unittest.main()
