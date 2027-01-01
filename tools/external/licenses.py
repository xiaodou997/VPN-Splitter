# SPDX-License-Identifier: MIT
"""ADR-DIST-LIC-01: the license texts of everything linked into the app, as a bundle resource.

Versions and sources come from the pinned lock files, never from a second list. The set of
components was checked against the symbols and compile dependencies of the engines.
"""
import json
from pathlib import Path

import regions

FOLDER = "Licenses"
INDEX = "components.json"


def components(root: Path, *, wireguard: bool, openvpn: bool) -> list[dict]:
    def lock(name): return json.loads((root / "third-party" / name / "build-lock.json").read_text())
    def entry(name, version, license, copyright, source, text, note=""):
        return {"name": name, "version": version, "license": license, "copyright": copyright,
                "source": source, "note": note, "text": text}
    data = regions.lock()
    result = [
        entry("VPN Splitter", "", "MIT", "Copyright (c) 2026 VPN-Splitter contributors", "", "LICENSE"),
        entry("DB-IP " + data["name"], data["month"], data["license"], data["attribution"], data["attribution_url"],
              "third-party/dbip/NOTICE.txt", "用来判断 IP 地址属于哪个国家或地区。使用时有改动。"),
    ]
    if wireguard:
        pinned = lock("wireguard-go")
        kit, engine, modules = pinned["apple"], pinned["engine"], pinned["modules"]
        used = ["golang.org/x/" + name for name in ("crypto", "net", "sys")]
        result += [
            entry("WireGuardKit", kit["revision"][:12], "MIT", "Copyright © 2018-2023 WireGuard LLC. All Rights Reserved.",
                  kit["url"], "third-party/wireguard-apple/COPYING.reference", "使用时有改动。"),
            entry("wireguard-go", engine["revision"][:12], "MIT", "Copyright (C) 2017-2025 WireGuard LLC. All Rights Reserved.",
                  engine["url"], "third-party/wireguard-go/LICENSE.reference"),
            entry("Go", "", "BSD-3-Clause", "Copyright 2009 The Go Authors.", "https://go.dev",
                  "third-party/wireguard-go/go.LICENSE.reference",
                  "包括标准库和 " + "、".join(f"{name} {modules[name]}" for name in used) + "。"),
        ]
    if openvpn:
        sources = lock("openvpn")["sources"]
        core, asio, ssl = sources["openvpn3"], sources["asio"], sources["openssl"]
        if not core["license"].startswith("MPL-2.0 "):
            raise ValueError("license-choice")
        result += [
            entry("OpenVPN 3 Core", core["version"], "MPL-2.0", "Copyright (C) 2012- OpenVPN Inc.", core["url"],
                  "third-party/openvpn/openvpn3.LICENSE.reference",
                  f"源代码没有改动，可以按 MPL-2.0 从下面的地址免费取得，提交号是 {core['revision']}。"),
            entry("Unicode 转换代码", "", "Unicode", "Copyright 2001-2004 Unicode, Inc.", core["url"],
                  "third-party/openvpn/unicode.LICENSE.reference", "包含在 OpenVPN 3 Core 里。"),
            entry("Asio", asio["version"], "BSL-1.0", "Copyright (c) 2003-2025 Christopher M. Kohlhoff (chris at kohlhoff dot com)",
                  asio["url"], "third-party/openvpn/asio.LICENSE.reference", "使用了 OpenVPN 3 Core 自带的补丁。"),
            entry("OpenSSL", ssl["version"], "Apache-2.0", "Copyright (c) 1998-2026 The OpenSSL Project Authors\nCopyright (c) 1995-1998 Eric A. Young, Tim J. Hudson",
                  ssl["url"], "third-party/openvpn/openssl.LICENSE.reference"),
        ]
    sites = lock("geosite")
    result.append(entry("V2Fly domain-list-community", sites["revision"][:12], sites["license"],
                        sites["copyright"], sites["url"], "third-party/geosite/LICENSE.reference", "使用时有改动。"))
    return result


def write(root: Path, folder: Path, *, wireguard: bool, openvpn: bool) -> Path:
    """One index with the texts inside, so that no text can go missing on its own."""
    items = components(root, wireguard=wireguard, openvpn=openvpn)
    for item in items:
        path = root / item["text"]
        if path.is_symlink() or not path.is_file():
            raise ValueError("license-text")
        item["text"] = path.read_text(encoding="utf-8").strip("\n") + "\n"
        if len(item["text"]) < 200:
            raise ValueError("license-text")
    target = folder / FOLDER
    target.mkdir(mode=0o700)
    (target / INDEX).write_text(json.dumps(items, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    return target


def check(app: Path, expected: bytes | None = None) -> None:
    """The app must carry the texts, and exactly the ones of this build."""
    path = app / "Contents/Resources" / FOLDER / INDEX
    if path.is_symlink() or not path.is_file():
        raise ValueError("license-missing")
    data = path.read_bytes()
    items = json.loads(data)
    if (expected is not None and data != expected) or not items or not all(item["name"] and item["text"] for item in items):
        raise ValueError("license-mismatch")
