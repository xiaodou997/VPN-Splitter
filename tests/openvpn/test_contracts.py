# SPDX-License-Identifier: MIT
"""What has to hold in the sources, without the built engine or a Mac."""
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile
import shutil
import unittest

ROOT = Path(__file__).resolve().parents[2]
read = lambda name: (ROOT / name).read_text()


class Contracts(unittest.TestCase):
    def test_every_download_is_pinned_and_its_licence_is_kept(self):
        lock = json.loads(read("third-party/openvpn/build-lock.json"))
        self.assertEqual(set(lock["sources"]), {"openvpn3", "asio", "openssl"})
        for name, source in lock["sources"].items():
            self.assertRegex(source["sha256"], r"^[0-9a-f]{64}$")
            self.assertTrue(source["url"].startswith("https://"))
            self.assertIn(source.get("revision", source["version"]), source["url"])
            self.assertTrue(list((ROOT / "third-party/openvpn").glob(f"*{name}*LICENSE*")), name)
        self.assertIn("MPL-2.0", lock["sources"]["openvpn3"]["license"])
        self.assertIn("OpenVPN 2.x", lock["not_built"])

    def test_the_bridge_never_hands_text_of_the_server_or_the_file_to_swift(self):
        header = read("tools/openvpn/bridge/splitter-openvpn.h")
        self.assertEqual(re.findall(r"const char \*text", header), ["const char *text"])  # The log of the tests.
        engine = read("integrations/openvpn/OpenVPNEngine.swift")
        self.assertIn("log: nil", engine)
        for text in (engine, read("integrations/openvpn/ManagedOpenVPNSession.swift")):
            for token in ("print(", "NSLog", "Logger(", "UserDefaults", "SecItem"):
                self.assertNotIn(token, text)
        session = read("integrations/openvpn/ManagedOpenVPNSession.swift")
        for event in re.findall(r"event\((\".*?\")[ )]", session):
            for secret in ("server)", "address)", "username", "password", "names"):
                self.assertNotIn(secret, event)

    def test_one_tunnel_one_stop_order(self):
        session = read("integrations/openvpn/ManagedOpenVPNSession.swift")
        for token in ("ProviderSessionController(", "PreparedOpenVPNPlan.prepare(", "setTunnelNetworkSettings(nil)", "ManagedSessionSlot.take"):
            self.assertIn(token, session)
        stop = session.split("func stop(completion: @escaping @Sendable")[1].split("func discard")[0]
        self.assertLess(stop.index("engine.stop"), stop.index("settings.remove"))
        engine = read("integrations/openvpn/OpenVPNEngine.swift")
        close = engine.split("private func close()")[1].split("/// The next batch")[0]
        self.assertLess(close.index("sending.wait()"), close.index("splitter_ovpn_stop"))
        self.assertLess(close.index("splitter_ovpn_stop"), close.index("release()"))

    def test_the_account_is_saved_by_the_app_and_not_in_the_keychain(self):
        folder = "Packages/ProviderConfiguration/Sources/ProviderConfiguration/"
        self.assertNotIn("SecItem", read(folder + "ManagedPrivateFiles.swift"))
        self.assertIn("hasPrefix(ManagedCredentialHandle.openVPN) ? files : keychain", read(folder + "ManagedPrivateFiles.swift"))
        self.assertIn("new.profile.kind == .wireGuard ? new.persistentReference : nil", read(folder + "ManagedNativeApp.swift"))

    def test_the_cache_is_never_rebuilt_behind_a_test(self):
        spec = importlib.util.spec_from_file_location("openvpn_engine", ROOT / "tools/openvpn/engine.py")
        engine = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(engine)
        with tempfile.TemporaryDirectory() as folder:
            engine.OUTPUT = Path(folder)
            lock = json.loads(read("third-party/openvpn/build-lock.json"))
            with self.assertRaisesRegex(engine.BuildError, "E_NOT_BUILT"):
                engine.openssl(None, lock, {"compiler": "synthetic"}, False, make=False)
            with self.assertRaisesRegex(engine.BuildError, "E_CACHE"):
                engine.archive(None, "asio", lock["sources"]["asio"], False)

    def test_the_commands_are_routed(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            shutil.copyfile(ROOT / "dev.sh", root / "dev.sh")
            for name in ("tools/openvpn/engine.py", "tests/openvpn/parallel.py"):
                (root / name).parent.mkdir(parents=True)
                (root / name).write_text("import sys\nprint(sys.argv[1:])\n")
            for arguments, expected in ((["openvpn-engine-build", "--fetch"], "['--tests', '--fetch']"), (["openvpn-test"], "[]")):
                done = subprocess.run(["/bin/bash", str(root / "dev.sh"), *arguments], capture_output=True, text=True, timeout=20)
                self.assertEqual((done.returncode, done.stdout.strip()), (0, expected), done.stderr)
            self.assertEqual(subprocess.run(["/bin/bash", str(root / "dev.sh"), "openvpn-engine-build", "--sign"], capture_output=True).returncode, 2)


if __name__ == "__main__":
    unittest.main()
