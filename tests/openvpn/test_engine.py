# SPDX-License-Identifier: MIT
"""T-O01..T-O05 on the loopback: real TLS, keys and data packets, no network interface.

Run through `dev.sh openvpn-test`, after `dev.sh openvpn-engine-build --fetch`.
"""
import os
import pathlib
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import loopback  # noqa: E402

TOOLS = os.environ.get("OPENVPN_TOOLS")
RECONNECTING, ENDED = 1, 2
CONFIGURATION, CREDENTIALS, CHALLENGE, SERVER, CLIENT, REFUSED, KEY, ADDRESS, PROTOCOL = range(10, 19)


@unittest.skipUnless(TOOLS, "NOT RUN: needs the built engine")
class Engine(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.lab = loopback.Lab(TOOLS)
        cls.addClassCleanup(cls.lab.close)

    def pair(self, server=None, profile=None, client=None):
        serving = self.lab.server(**(server or {}))
        self.addCleanup(serving.close)
        arguments = {"transport": (server or {}).get("transport", "udp"), "wrap": (server or {}).get("wrap", "none"), **(profile or {})}
        extra = arguments.pop("extra", ())
        driver = self.lab.client(self.lab.profile(serving.port, *extra, **arguments), **(client or {}))
        self.addCleanup(driver.close)
        return serving, driver

    def exchange(self, driver, count=3, length=84):
        driver.say("open")
        driver.until("DONE open")
        driver.say(f"send {count} {length}")
        for _ in range(count):
            self.assertEqual(driver.until("PACKET"), f"PACKET {length} from=198.51.100.7")

    def failure(self, code, **arguments):
        _, driver = self.pair(**arguments)
        self.assertEqual(driver.until("EVENT", 25), f"EVENT {code}")
        self.assertFalse([line for line in driver.seen if line.startswith("NETWORK")])

    def test_connects_over_both_transports_with_every_key_wrapping(self):
        for transport in ("udp", "tcp"):
            for wrap in ("none", "auth", "crypt"):
                with self.subTest(transport=transport, wrap=wrap):
                    serving, driver = self.pair({"transport": transport, "wrap": wrap})
                    self.assertEqual(driver.until("NETWORK"), "NETWORK 1 10.8.0.2/24 server=127.0.0.1 mtu=0 routes=1 default=1 dns=10.8.0.53")
                    serving.until("AUTH accepted named")
                    self.exchange(driver)
                    self.exchange(driver, count=40, length=1400)
                    driver.say("stop")
                    driver.until("STOPPED")
                    self.assertIn(f"EVENT {ENDED}", driver.seen)

    def test_another_static_key_never_reaches_a_session(self):
        for wrap in ("auth", "crypt"):
            with self.subTest(wrap=wrap):
                serving, driver = self.pair({"wrap": wrap}, {"static": "other-ta.key"})
                self.assertTrue(driver.quiet("NETWORK", 4))
                self.assertTrue(serving.quiet("AUTH", 0.2))
                driver.say("stop")
                driver.until("STOPPED")

    def test_no_packet_passes_before_the_system_took_the_settings(self):
        serving, driver = self.pair()
        driver.until("NETWORK")
        driver.say("send 5")
        driver.until("DONE send")
        self.assertTrue(serving.quiet("DATA", 1))
        self.exchange(driver)

    def test_batch_handoff_checks_epoch_capacity_and_finishes_once(self):
        for transport in ("udp", "tcp"):
            with self.subTest(transport=transport):
                server, driver = self.pair({"transport": transport})
                driver.until("NETWORK 1")
                driver.say("batch 1")  # No settings yet.
                driver.until("FINISH 0")
                driver.say("open")
                driver.until("DONE open")
                driver.say("batch 0")
                driver.until("DECLINED")
                driver.say("stale")
                driver.until("FINISH 0")
                self.assertTrue(server.quiet("DATA", 0.1))
                driver.say("hold")
                driver.say("batch 6")
                driver.until("COPY waiting")
                driver.say("batch 1")
                driver.until("DECLINED")
                driver.say("release")
                driver.until("FINISH 6")
                for _ in range(2):  # Good packets on either side of four invalid slots.
                    self.assertEqual(driver.until("PACKET"), "PACKET 84 from=198.51.100.7")
                driver.say("stop")
                driver.until("STOPPED")
                self.assertEqual([s for s in driver.seen if s.startswith("FINISH")], ["FINISH 0", "FINISH 0", "FINISH 6"])
                self.assertEqual(sum(s.startswith("PACKET") for s in driver.seen), 2)

    def test_stop_finishes_an_accepted_batch_before_returning(self):
        _, driver = self.pair()
        driver.until("NETWORK")
        driver.say("open")
        driver.say("hold")
        driver.say("batch 1")
        driver.until("COPY waiting")
        driver.say("stop")
        driver.until("STOPPED", 5)
        self.assertEqual([s for s in driver.seen if s.startswith("FINISH")], ["FINISH 1"])

    def test_accounts_without_a_certificate_and_certificates_without_an_account(self):
        _, driver = self.pair({"client-cert": "none"}, {"certificate": None})
        driver.until("NETWORK")
        self.exchange(driver)
        serving, driver = self.pair({"user": "", "pass": ""}, {"account": False}, {"name": "", "password": ""})
        driver.until("NETWORK")
        serving.until("AUTH accepted anonymous")

    def test_a_locked_private_key(self):
        locked = {"key": "client.locked.key"}
        _, driver = self.pair(profile=locked, client={"key_password": loopback.KEY_PASSWORD})
        driver.until("NETWORK")
        self.failure(KEY, profile=locked, client={"key_password": "wrong"})
        self.failure(KEY, profile=locked)

    def test_a_wrong_password_is_refused_and_not_repeated(self):
        serving, driver = self.pair(client={"password": "wrong"})
        self.assertEqual(driver.until("EVENT"), f"EVENT {CREDENTIALS}")
        driver.say("batch 1")
        driver.until("DECLINED")  # The thread has ended. Ownership stays with the caller.
        serving.until("AUTH refused")
        self.assertTrue(serving.quiet("SESSION", 3))
        self.failure(CREDENTIALS, client={"name": "", "password": ""})

    def test_a_server_of_another_authority_is_never_accepted(self):
        self.failure(SERVER, server={"identity": "stranger"})
        # The same authority, but a certificate that is not a server's, and one that has expired.
        self.failure(SERVER, server={"identity": "client"})
        self.failure(SERVER, server={"identity": "expired"})

    def test_a_server_that_does_not_accept_our_certificate(self):
        self.failure(CLIENT, profile={"certificate": "outsider"})

    def test_answers_that_need_a_person_end_with_a_reason(self):
        self.failure(CHALLENGE, server={"answer": "challenge"})
        self.failure(CHALLENGE, server={"answer": "web"})
        self.failure(REFUSED, server={"answer": "halt"})

    def test_a_push_without_an_ipv4_address(self):
        self.failure(ADDRESS, server={"push": "topology subnet,ping 5,peer-id 0,cipher AES-256-GCM"})
        self.failure(ADDRESS, server={"push": "tun-ipv6,ifconfig-ipv6 fd00::2/64 fd00::1,peer-id 0,cipher AES-256-GCM"})

    def test_ipv6_of_the_server_is_reported_and_carried(self):
        address = ",ifconfig-ipv6 fd00:8::2/64 fd00:8::1"
        for extra, expected in ((address + ",route-ipv6 2001:db8::/32,route-ipv6 fd00:9::/48", " six=fd00:8::2 via=fd00:8::2/64,2001:db8::/32,fd00:9::/48"),
                                (address + ",redirect-gateway ipv6", " six=fd00:8::2 via=fd00:8::2/64,::/0"),
                                (address + ",block-ipv6", ""), (",route-ipv6 2001:db8::/32", "")):
            with self.subTest(push=extra):
                _, driver = self.pair({"push": loopback.REPLY + extra})
                self.assertEqual(driver.until("NETWORK"), "NETWORK 1 10.8.0.2/24 server=127.0.0.1 mtu=0 routes=1 default=1 dns=10.8.0.53" + expected)
                if not expected:
                    continue
                driver.say("open")
                driver.say("six 3")
                for _ in range(3):
                    self.assertEqual(driver.until("PACKET"), "PACKET 84 from=2001:db8::7")
                self.exchange(driver)

    def test_a_file_the_core_cannot_use(self):
        driver = self.lab.client("client\ndev tun\nremote 127.0.0.1 1194\n")
        self.addCleanup(driver.close)
        self.assertEqual(driver.until("EVENT"), f"EVENT {CONFIGURATION}")

    def test_older_ciphers_only_where_the_file_asks_for_them(self):
        push = loopback.REPLY.replace("AES-256-GCM", "AES-256-CBC")
        options = {"cipher": "AES-256-CBC", "push": push}
        _, driver = self.pair(options, {"extra": ["cipher AES-256-CBC"]}, {"cbc": True})
        driver.until("NETWORK")
        self.exchange(driver)
        self.failure(PROTOCOL, server=options)

    def test_a_server_cannot_turn_encryption_off(self):
        for cipher in ("none", "BF-CBC", "DES-EDE3-CBC"):
            with self.subTest(cipher=cipher):
                self.failure(PROTOCOL, server={"push": loopback.REPLY.replace("AES-256-GCM", cipher)}, client={"cbc": True})
        push = loopback.REPLY.replace("AES-256-GCM", "AES-256-CBC")
        self.failure(PROTOCOL, server={"cipher": "AES-256-CBC", "push": push},
                     profile={"extra": ["auth none"]}, client={"cbc": True})

    def test_reads_the_size_the_server_names(self):
        _, driver = self.pair({"push": loopback.REPLY + ",tun-mtu 1380"})
        self.assertIn("mtu=1380", driver.until("NETWORK"))

    def test_reconnects_after_the_server_or_the_network_went_away(self):
        for transport in ("udp", "tcp"):
            with self.subTest(transport=transport):
                serving, driver = self.pair({"transport": transport, "restart-after": 3})
                driver.until("NETWORK 1")
                driver.say("open")
                driver.until("DONE open")
                driver.say("send 3")
                driver.until(f"EVENT {RECONNECTING}")
                # Nothing leaves in between, and an old epoch opens nothing.
                driver.say("send 3")
                driver.until("NETWORK 2", 25)
                driver.say("send 3")
                driver.until("DONE send")
                self.exchange(driver)
                driver.say("stale")  # Epoch 1 must stay closed after the second opened.
                driver.until("FINISH 0")
                driver.say("reconnect")
                driver.until("NETWORK 3", 25)
                self.exchange(driver)
                driver.say("pause")
                driver.until("DONE pause")
                driver.say("send 2")
                self.assertTrue(driver.quiet("NETWORK", 3))
                driver.say("reconnect")
                driver.until("NETWORK 4", 25)
                self.exchange(driver)
                serving.until("SESSION 4")

    def test_keys_are_renewed_without_losing_the_session(self):
        serving, driver = self.pair(profile={"extra": ["reneg-sec 10"]})
        driver.until("NETWORK")
        self.exchange(driver)
        serving.until("ACTIVE 1 again", 25)
        for _ in range(4):
            time.sleep(1)
            self.exchange(driver)
        self.assertFalse([line for line in driver.seen if line.startswith("EVENT")])

    def test_stops_at_once_in_every_phase(self):
        # No server at all, a server that never answers, and right after the start.
        for wait in (0, 0.2, 2):
            driver = self.lab.client(self.lab.profile(9))
            self.addCleanup(driver.close)
            time.sleep(wait)
            begin = time.monotonic()
            driver.say("stop")
            driver.until("STOPPED", 5)
            self.assertLess(time.monotonic() - begin, 2)
        _, driver = self.pair({"answer": "silent"})
        time.sleep(1)
        driver.say("stop")
        driver.until("STOPPED", 5)
        self.assertEqual([line for line in driver.seen if line.startswith("EVENT")], [f"EVENT {ENDED}"])


if __name__ == "__main__":
    unittest.main()
