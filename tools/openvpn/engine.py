#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""OV-INT-01: compile the pinned OpenVPN 3 Core, OpenSSL and our C bridge into one static library.

--fetch explicitly permits the three pinned public downloads. Without it only files that
already passed their checksum are used. --tests also builds the loopback server and client;
neither is part of the app. Nothing is installed and no network setting is touched.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/wireguard"))
from build import BuildError, Commands, build_lock, clean_environment, private_directory  # noqa: E402

LOCK_PATH = ROOT / "third-party/openvpn/build-lock.json"
OUTPUT = ROOT / ".local/openvpn-engine"
BRIDGE = ROOT / "tools/openvpn/bridge"
TARGET = ["-arch", "arm64", "-mmacosx-version-min=26.0"]
FRAMEWORKS = [part for name in ("CoreFoundation", "CoreServices", "IOKit", "SystemConfiguration") for part in ("-framework", name)]
SYMBOLS = {"_splitter_ovpn_" + name for name in ("start", "open", "send", "submit", "reconnect", "pause", "stop", "version")}
# The core can also run as a command-line client that edits routes itself. That code must not be here.
FORBIDDEN = (b"/sbin/route", b"/sbin/ifconfig", b"networksetup", b"com.apple.net.utun_control")


NOT_BUILT = "E_NOT_BUILT: run dev.sh openvpn-engine-build --fetch first"


def digest(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def key(*parts) -> str:
    return hashlib.sha256(json.dumps(parts, sort_keys=True).encode()).hexdigest()[:16]


def archive(commands: Commands, name: str, source: dict, fetch: bool) -> Path:
    downloads = OUTPUT / "downloads"
    private_directory(downloads)
    path = downloads / f"{name}-{source['version']}.tar.gz"
    if path.is_symlink():
        raise BuildError("E_SOURCE: symlink refused")
    if not path.exists():
        if not fetch:
            raise BuildError("E_CACHE: source not cached; rerun with --fetch for the pinned public downloads")
        partial = path.with_suffix(".partial")
        commands.run(["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error", "--proto", "=https", "--proto-redir", "=https",
                      "--retry", "3", "--continue-at", "-", "--max-filesize", str(source["size"]), "--output", str(partial), source["url"]],
                     timeout=1800)
        if digest(partial) != source["sha256"]:
            raise BuildError(f"E_SOURCE: {partial.name} does not have the locked checksum")
        partial.rename(path)
    if path.stat().st_size != source["size"] or digest(path) != source["sha256"]:
        raise BuildError(f"E_SOURCE: {path.name} does not have the locked checksum")
    return path


def unpack(path: Path, target: Path) -> None:
    """Drops the one directory every release wraps its files in."""
    target.mkdir(mode=0o700)
    with tarfile.open(path, "r:gz") as source:
        members = []
        for item in source:
            name = item.name.split("/", 1)
            if len(name) == 2 and name[1]:
                members.append(item.replace(name=name[1], deep=False) if not item.islnk()
                               else item.replace(name=name[1], linkname=item.linkname.split("/", 1)[-1], deep=False))
        source.extractall(target, members=members, filter="data")


def published(folder: Path) -> bool:
    """A finished folder whose files are still the ones that were built."""
    try:
        manifest = json.loads((folder / "manifest.json").read_text())
        return not folder.is_symlink() and all(digest(folder / name) == value for name, value in manifest["files"].items())
    except (OSError, ValueError, KeyError):
        return False


def publish(work: Path, target: Path, files: list[str], **facts) -> Path:
    (work / "manifest.json").write_text(json.dumps({**facts, "files": {name: digest(work / name) for name in files}}, indent=2) + "\n")
    if target.exists():  # Incomplete or changed: keep it aside, never mix.
        target.rename(Path(tempfile.mkdtemp(prefix=target.name + ".stale.", dir=OUTPUT)) / "folder")
    work.rename(target)
    return target


def openssl(commands: Commands, lock: dict, tools: dict, fetch: bool, make: bool) -> Path:
    source = lock["sources"]["openssl"]
    target = OUTPUT / ("openssl-" + key(source, lock["openssl_options"], TARGET, tools["compiler"]))
    if published(target):
        return target
    if not make:
        raise BuildError(NOT_BUILT)
    tarball = archive(commands, "openssl", source, fetch)
    with tempfile.TemporaryDirectory(prefix="openssl.work.", dir=OUTPUT) as temporary:
        work = Path(temporary)
        unpack(tarball, work / "source")
        (work / "build").mkdir()
        compiler = f"{tools['clang']} -isysroot {tools['sdk']}"
        commands.run(["/usr/bin/perl", str(work / "source/Configure"), *lock["openssl_options"], "--prefix=" + str(work / "prefix"),
                      "--libdir=lib", "--openssldir=/var/empty/vpnsplitter-openssl", TARGET[-1]],
                     cwd=work / "build", extra={"CC": compiler}, timeout=300)
        jobs = str(max(2, (os.cpu_count() or 4) - 2))
        commands.run(["/usr/bin/make", "-j" + jobs, "build_libs"], cwd=work / "build", timeout=1200)
        commands.run(["/usr/bin/make", "install_dev"], cwd=work / "build", timeout=300)
        return publish(work / "prefix", target, ["lib/libssl.a", "lib/libcrypto.a"], version=source["version"])


def sources(commands: Commands, lock: dict, work: Path, fetch: bool) -> list[str]:
    """Unpacks core and asio, applies the core's own asio patches, returns the include options."""
    for name in ("openvpn3", "asio"):
        unpack(archive(commands, name, lock["sources"][name], fetch), work / name)
    patches = sorted((work / "openvpn3/deps/asio/patches").glob("*.patch"))
    if not patches:
        raise BuildError("E_SOURCE: asio patches missing")
    for patch in patches:
        commands.run(["/usr/bin/patch", "-d", str(work / "asio"), "-p1", "-s", "-i", str(patch)])
    return ["-isystem", str(work / "openvpn3"), "-isystem", str(work / "asio/asio/include")]


def toolchain(commands: Commands) -> dict:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise BuildError("E_PLATFORM: requires an Apple Silicon Mac, macOS 26+ and full Xcode")
    xcrun = "/usr/bin/xcrun"
    clang = commands.run([xcrun, "--find", "clang"])
    return dict(clang=clang, cxx=commands.run([xcrun, "--find", "clang++"]), sdk=commands.run([xcrun, "--sdk", "macosx", "--show-sdk-path"]),
                compiler=commands.run([clang, "--version"]) + commands.run([xcrun, "--sdk", "macosx", "--show-sdk-version"]))


def check(commands: Commands, library: Path) -> None:
    defined = {line.split()[-1] for line in commands.run(["/usr/bin/xcrun", "nm", "-gU", str(library)]).splitlines() if " T " in line}
    if not SYMBOLS <= defined:
        raise BuildError("E_LINK_SYMBOLS: missing " + ", ".join(sorted(SYMBOLS - defined)))
    if commands.run(["/usr/bin/xcrun", "lipo", "-archs", str(library)]) != "arm64":
        raise BuildError("E_ARCH: expected arm64 static archive")
    data = library.read_bytes()
    if found := [text.decode() for text in FORBIDDEN if text in data]:
        raise BuildError("E_SYSTEM_ACCESS: the engine must not contain " + ", ".join(found))


def build(commands: Commands, fetch: bool, tests: bool = False, make: bool = True) -> dict[str, Path]:
    lock = json.loads(LOCK_PATH.read_text())
    tools = toolchain(commands)
    crypto = openssl(commands, lock, tools, fetch, make)
    bridge = sorted(BRIDGE.glob("splitter-openvpn.*"))
    test_sources = [ROOT / "tests/openvpn" / name for name in ("loopback-server.cpp", "bridge-client.c")]
    stamp = [lock["sources"], lock["defines"], crypto.name, tools["compiler"]] + [digest(path) for path in bridge]
    engine = OUTPUT / ("engine-" + key(*stamp))
    harness = OUTPUT / ("tests-" + key(*stamp, *(digest(path) for path in test_sources)))
    needed = [name for name, folder in (("engine", engine), ("tests", harness)) if not published(folder) and (name == "engine" or tests)]
    if needed and not make:
        raise BuildError(NOT_BUILT)
    if needed:
        with tempfile.TemporaryDirectory(prefix="engine.work.", dir=OUTPUT) as temporary:
            work = Path(temporary)
            includes = sources(commands, lock, work, fetch) + ["-isystem", str(crypto / "include"), "-I" + str(BRIDGE)]
            flags = ["-isysroot", tools["sdk"], *TARGET, "-std=c++20", "-O2", "-fvisibility=hidden", "-fvisibility-inlines-hidden",
                     "-Wall", "-Wextra", "-Werror", "-ffile-prefix-map=" + str(work) + "=."]
            libraries = [str(crypto / "lib/libssl.a"), str(crypto / "lib/libcrypto.a")]
            defines = ["-D" + name for name in lock["defines"]]
            if "engine" in needed:
                folder = work / "engine"
                folder.mkdir()
                commands.run([tools["cxx"], *flags, *defines, *includes, "-c", str(BRIDGE / "splitter-openvpn.cpp"),
                              "-o", str(work / "bridge.o")], timeout=600)
                commands.run(["/usr/bin/xcrun", "libtool", "-static", "-no_warning_for_no_symbols", "-o",
                              str(folder / "libsplitter-openvpn.a"), str(work / "bridge.o"), *libraries], timeout=300)
                check(commands, folder / "libsplitter-openvpn.a")
                shutil.copyfile(BRIDGE / "splitter-openvpn.h", folder / "splitter-openvpn.h")
                (folder / "module.modulemap").write_text('module SplitterOpenVPN {\n    header "splitter-openvpn.h"\n    export *\n}\n')
                publish(folder, engine, ["libsplitter-openvpn.a", "splitter-openvpn.h", "module.modulemap"],
                        versions={name: source["version"] for name, source in lock["sources"].items()})
            if "tests" in needed:
                folder = work / "tests"
                folder.mkdir()
                commands.run([tools["cxx"], *flags, "-O1", *defines[:3], "-DOPENVPN_FORCE_TUN_NULL", *includes, str(test_sources[0]),
                              *libraries, *FRAMEWORKS, "-o", str(folder / "openvpn-loopback-server")], timeout=600)
                commands.run([tools["clang"], "-isysroot", tools["sdk"], *TARGET, "-std=c17", "-Wall", "-Wextra", "-Werror", "-I" + str(BRIDGE),
                              "-c", str(test_sources[1]), "-o", str(work / "client.o")])
                commands.run([tools["cxx"], "-isysroot", tools["sdk"], *TARGET, str(work / "client.o"), str(engine / "libsplitter-openvpn.a"),
                              *FRAMEWORKS, "-o", str(folder / "openvpn-bridge-client")])
                publish(folder, harness, ["openvpn-loopback-server", "openvpn-bridge-client"])
    return {"engine": engine, "openssl": crypto, **({"tests": harness} if tests else {})}


def prepare(fetch: bool, tests: bool = False, log: Path | None = None, make: bool = True) -> dict[str, Path]:
    """The folders that belong to the current sources. With make=False only if they are there."""
    private_directory(ROOT / ".local")
    private_directory(OUTPUT)
    with build_lock(OUTPUT / "build.lock"):
        return build(Commands(clean_environment(), log or OUTPUT / "build.log"), fetch, tests, make)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fetch", action="store_true", help="allow the pinned public downloads")
    parser.add_argument("--tests", action="store_true", help="also build the loopback test tools")
    options = parser.parse_args()
    if os.geteuid() == 0:
        print("E_BUILD_AS_ROOT: ordinary user required", file=sys.stderr)
        return 77
    try:
        for name, folder in prepare(options.fetch, options.tests).items():
            print(f"{name}={folder}")
        return 0
    except (BuildError, OSError, tarfile.TarError) as error:
        print(f"OpenVPN engine: {error}", file=sys.stderr)
        print(f"Local build log: {OUTPUT / 'build.log'}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    os.umask(0o077)
    raise SystemExit(main())
