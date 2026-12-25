# SPDX-License-Identifier: MIT
"""Synthetic certificates and a real OpenVPN server on 127.0.0.1. Uses no system network setting."""
import os
import pathlib
import queue
import secrets
import subprocess
import tempfile
import threading
import time

NAME = "tester"
PASSWORD = "synthetic-" + secrets.token_hex(6)
KEY_PASSWORD = "synthetic-" + secrets.token_hex(6)
REPLY = ("route-gateway 10.8.0.1,topology subnet,ping 5,ping-restart 30,ifconfig 10.8.0.2 255.255.255.0,"
         "peer-id 0,cipher AES-256-GCM,redirect-gateway def1,route 10.20.0.0 255.255.0.0,dhcp-option DNS 10.8.0.53")


def _openssl(directory, *arguments, text=None):
    subprocess.run(["/usr/bin/openssl", *arguments], cwd=directory, input=text, text=True, check=True, capture_output=True)


def _expired(directory, authority, name):
    """Signed for one day in 2020. The system's `x509` command takes no dates."""
    (directory / "index.txt").write_text("")
    (directory / "serial").write_text("1000\n")
    (directory / "ca.conf").write_text("[ca]\ndefault_ca=x\n[x]\ndatabase=index.txt\nserial=serial\nnew_certs_dir=.\n"
                                       "default_md=sha256\npolicy=p\n[p]\ncommonName=supplied\n")
    _openssl(directory, "ca", "-batch", "-notext", "-config", "ca.conf", "-cert", f"{authority}.crt", "-keyfile", f"{authority}.key",
             "-startdate", "200101000000Z", "-enddate", "200102000000Z", "-extfile", "extensions", "-in", f"{name}.csr", "-out", f"{name}.crt")


def certificates(directory):
    """One authority with a server, an expired one and a client, one stranger with the same names, two static keys."""
    usage = {"server": "serverAuth", "expired": "serverAuth", "client": "clientAuth", "stranger": "serverAuth", "outsider": "clientAuth"}
    for authority in ("ca", "other-ca"):
        _openssl(directory, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-sha256",
                 "-subj", f"/CN=Synthetic {authority}", "-keyout", f"{authority}.key", "-out", f"{authority}.crt")
    for name, extended in usage.items():
        authority = "ca" if name in ("server", "expired", "client") else "other-ca"
        _openssl(directory, "req", "-newkey", "rsa:2048", "-nodes", "-sha256", "-subj", f"/CN={name}.invalid",
                 "-keyout", f"{name}.key", "-out", f"{name}.csr")
        (directory / "extensions").write_text("basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n"
                                              f"extendedKeyUsage={extended}\n")
        if name == "expired":
            _expired(directory, authority, name)
            continue
        _openssl(directory, "x509", "-req", "-in", f"{name}.csr", "-CA", f"{authority}.crt", "-CAkey", f"{authority}.key",
                 "-CAcreateserial", "-days", "2", "-sha256", "-extfile", "extensions", "-out", f"{name}.crt")
    _openssl(directory, "pkcs8", "-topk8", "-in", "client.key", "-out", "client.locked.key", "-v2", "aes-256-cbc",
             "-passout", f"pass:{KEY_PASSWORD}")
    for name in ("ta.key", "other-ta.key"):
        lines = [secrets.token_hex(16) for _ in range(16)]
        (directory / name).write_text("-----BEGIN OpenVPN Static key V1-----\n" + "\n".join(lines)
                                      + "\n-----END OpenVPN Static key V1-----\n")


class Process:
    """Lines of a child, with a deadline on every wait."""

    def __init__(self, arguments):
        self.lines, self.seen, self.errors = queue.Queue(), [], []
        self.child = subprocess.Popen(arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, text=True, bufsize=1)
        self.readers = [threading.Thread(target=self._read, daemon=True), threading.Thread(target=self._errors, daemon=True)]
        for reader in self.readers:
            reader.start()

    def _read(self):
        for line in self.child.stdout:
            self.lines.put(line.strip())
        self.lines.put(None)

    def _errors(self):
        for line in self.child.stderr:
            self.errors.append(line.rstrip())

    def say(self, text):
        self.child.stdin.write(text + "\n")
        self.child.stdin.flush()

    def until(self, prefix, timeout=15):
        deadline = time.monotonic() + timeout
        while True:
            try:
                line = self.lines.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty:
                line = None
            if line is None:
                raise AssertionError(f"no {prefix!r} within {timeout} s, got {self.seen[-12:]}\n" + "\n".join(self.errors[-25:]))
            self.seen.append(line)
            if line.startswith(prefix):
                return line

    def quiet(self, prefix, seconds):
        """True when no such line arrives in this time."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                line = self.lines.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty:
                return True
            if line is None:
                return True
            self.seen.append(line)
            if line.startswith(prefix):
                return False
        return True

    def close(self):
        if self.child.poll() is None:
            try:
                self.child.stdin.close()
            except OSError:
                pass
            try:
                self.child.wait(10)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()
                raise AssertionError("did not end within 10 s: " + "\n".join(self.errors[-25:]))
        for reader in self.readers:
            reader.join(2)
        for stream in (self.child.stdin, self.child.stdout, self.child.stderr):
            try:
                stream.close()
            except OSError:
                pass


class Lab:
    def __init__(self, tools):
        self.tools = pathlib.Path(tools)
        self.temporary = tempfile.TemporaryDirectory(prefix="ovpn-loopback-")
        self.directory = pathlib.Path(self.temporary.name)
        os.chmod(self.directory, 0o700)
        certificates(self.directory)

    def close(self):
        self.temporary.cleanup()

    def text(self, name):
        return (self.directory / name).read_text()

    def server(self, **options):
        values = {"dir": self.directory, "user": NAME, "pass": PASSWORD, "push": REPLY, **options}
        process = Process([self.tools / "openvpn-loopback-server", *(f"{key.replace('_', '-')}={value}" for key, value in values.items())])
        process.port = int(process.until("PORT").split()[1])
        return process

    def profile(self, port, *extra, transport="udp", wrap="none", certificate="client", key=None, account=True, authority="ca", static="ta.key"):
        lines = ["client", "dev tun", f"proto {transport}", f"remote 127.0.0.1 {port}", "nobind", "persist-key",
                 "persist-tun", "remote-cert-tls server", "verb 3", *extra]
        if not any(line.startswith("auth ") for line in extra):
            lines.append("auth SHA256")
        if account:
            lines.append("auth-user-pass")
        lines.append(f"<ca>\n{self.text(authority + '.crt')}</ca>")
        if certificate:
            lines.append(f"<cert>\n{self.text(certificate + '.crt')}</cert>\n<key>\n{self.text(key or certificate + '.key')}</key>")
        if wrap == "auth":
            lines.append(f"<tls-auth>\n{self.text(static)}</tls-auth>\nkey-direction 1")
        if wrap == "crypt":
            lines.append(f"<tls-crypt>\n{self.text(static)}</tls-crypt>")
        return "\n".join(lines) + "\n"

    def client(self, profile, name=NAME, password=PASSWORD, key_password="", cbc=False):
        path = self.directory / f"profile-{secrets.token_hex(4)}.ovpn"
        path.write_text(profile)
        return Process([self.tools / "openvpn-bridge-client", path, name, password, key_password, "1" if cbc else "0"])
