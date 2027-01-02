#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the FLOW-01E App + Transparent Proxy system-extension candidate.
Default is unsigned compile/link only. --sign requires explicit Developer ID
identity, Team ID and separate provisioning profiles. Never install, copy to
/Applications, open, activate, save Network Extension preferences or change networking.
"""
from __future__ import annotations
import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/external"))
import licenses
import regions
from product_version import PRODUCT_VERSION
from flow_project import generate, network_extensions, tunnel_group, APP_ID, EXTENSION_ID as EXT_ID, ROUTE_SERVICE, service_plist


def bounded_text(value: str | None, label: str) -> str:
    if value is None or not (1 <= len(value) <= 256) or any(ord(ch) < 32 or ord(ch) == 127 for ch in value):
        raise ValueError(label)
    return value

def parse_args(argv: list[str] | None = None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--applications", action="store_true",
                        help="Build the shared SwiftUI application-split integration target")
    parser.add_argument("--wireguard", action="store_true",
                        help="Also build the WireGuard packet tunnel into the extension (needs Go, see tools/wireguard)")
    parser.add_argument("--openvpn", action="store_true",
                        help="Also build the OpenVPN core into the packet tunnel (see tools/openvpn)")
    parser.add_argument("--fetch", action="store_true", help="Allow the pinned WireGuard and OpenVPN downloads")
    parser.add_argument("--guard", action="store_true", help="Opt in to the experimental socket and packet filters")
    parser.add_argument("--sign", action="store_true")
    parser.add_argument("--identity")
    parser.add_argument("--team-id")
    parser.add_argument("--app-profile")
    parser.add_argument("--extension-profile")
    args = parser.parse_args(argv)
    if args.guard and not args.wireguard: parser.error("--guard requires --wireguard")
    if args.wireguard and not args.applications: parser.error("--wireguard requires --applications")
    if args.openvpn and not args.wireguard: parser.error("--openvpn requires --wireguard")
    if args.fetch and not args.wireguard: parser.error("--fetch requires --wireguard")
    supplied = [args.identity, args.team_id, args.app_profile, args.extension_profile]
    if args.sign:
        if any(value is None for value in supplied):
            parser.error("--sign requires --identity, --team-id, --app-profile and --extension-profile")
        try:
            bounded_text(args.identity, "identity")
            bounded_text(args.app_profile, "app-profile")
            bounded_text(args.extension_profile, "extension-profile")
        except ValueError as error:
            parser.error(str(error) + " contains invalid characters or length")
        if not re.fullmatch(r"[A-Z0-9]{10}", args.team_id or ""):
            parser.error("--team-id must be exactly 10 uppercase letters/digits")
    elif any(value is not None for value in supplied):
        parser.error("signing arguments require --sign")
    return args

def run_checked(command: list[str], *, timeout: int = 60, text: bool = True):
    return subprocess.run(command, check=True, timeout=timeout, capture_output=True, text=text)

def codesign_fields(path: Path) -> dict[str, str]:
    result = run_checked(["/usr/bin/codesign", "-d", "--verbose=4", str(path)])
    text = (result.stdout or "") + "\n" + (result.stderr or "")
    values = {}
    for line in text.splitlines():
        if line.startswith("CodeDirectory ") and "(runtime)" in line: values["runtime"] = "yes"
        if line.startswith("Authority=Developer ID Application:"): values["developer_id"] = "yes"
        if line.startswith("Identifier="): values["identifier"] = line.split("=", 1)[1].strip()
        elif line.startswith("TeamIdentifier="): values["team"] = line.split("=", 1)[1].strip()
        elif line.startswith("Timestamp="): values["timestamp"] = line.split("=", 1)[1].strip()
    if "identifier" not in values or "team" not in values:
        raise ValueError("codesign-metadata")
    return values

def codesign_entitlements(path: Path) -> dict:
    result = run_checked(["/usr/bin/codesign", "-d", "--entitlements", ":-", str(path)], text=False)
    candidates = [result.stdout or b"", result.stderr or b"", (result.stdout or b"") + (result.stderr or b"")]
    for data in candidates:
        start = data.find(b"<?xml")
        end = data.rfind(b"</plist>")
        if start >= 0 and end >= start:
            return plistlib.loads(data[start:end + len(b"</plist>")])
    raise ValueError("codesign-entitlements")

def verify_signed(path: Path, *, identifier: str, team: str, app: bool, wireguard: bool = False, guard: bool = False) -> None:
    run_checked(["/usr/bin/codesign", "--verify", "--strict", "--verbose=2", str(path)])
    fields = codesign_fields(path)
    if fields["identifier"] != identifier or fields["team"] != team:
        raise ValueError("codesign-identity")
    if not all(fields.get(key) for key in ("timestamp", "runtime", "developer_id")):
        raise ValueError("developer-id-runtime-timestamp")
    entitlements = codesign_entitlements(path)
    values = entitlements.get("com.apple.developer.networking.networkextension")
    expected = network_extensions(wireguard, guard)
    if values != expected or entitlements.get("com.apple.security.get-task-allow"):
        raise ValueError("networkextension-entitlement")
    profile = path / "Contents/embedded.provisionprofile"
    if profile.is_symlink() or not profile.is_file():
        raise ValueError("missing-profile")
    decoded = plistlib.loads(run_checked(["/usr/bin/security", "cms", "-D", "-i", str(profile)], text=False).stdout)
    permitted = decoded.get("Entitlements", {})
    key = "com.apple.application-identifier"
    if (team not in decoded.get("TeamIdentifier", []) or
            not entitlements.get(key, "").endswith("." + identifier) or entitlements[key] != permitted.get(key) or
            not set(expected) <= set(permitted.get("com.apple.developer.networking.networkextension", [])) or
            (app and permitted.get("com.apple.developer.system-extension.install") is not True)):
        raise ValueError("profile-mismatch")
    if not app and not all(entitlements.get(key) is True for key in
                           ["com.apple.security.app-sandbox", "com.apple.security.network.client"]):
        raise ValueError("extension-sandbox")
    if entitlements.get("com.apple.security.application-groups") != ([tunnel_group(team)] if wireguard else None):
        raise ValueError("application-group")
    if not app and entitlements.get("com.apple.security.network.server") is not (True if wireguard else None):
        raise ValueError("extension-sandbox-server")
    if app and entitlements.get("com.apple.developer.system-extension.install") is not True:
        raise ValueError("systemextension-install-entitlement")
    if not app and entitlements.get("com.apple.developer.system-extension.install") is True:
        raise ValueError("extension-unexpected-install-entitlement")

def build_engine(run: Path, fetch: bool):
    """The pinned Go library and Swift module, compiled into this run only."""
    sys.path.insert(0, str(ROOT / "tools/wireguard"))
    import json
    import build as engine
    lock = json.loads(engine.LOCK_PATH.read_text())
    env = engine.clean_environment()
    tools = engine.preflight(engine.Commands(env), lock)
    output = ROOT / ".local/wireguard-engine"; engine.private_directory(output)
    with engine.build_lock(output / "build.lock"):
        for name in ("gopath", "gocache", "gomodcache"): engine.private_directory(output / name)
        env.update(GOPATH=str(output / "gopath"), GOCACHE=str(output / "gocache"),
                   GOMODCACHE=str(output / "gomodcache"), GIT_CEILING_DIRECTORIES=str(output))
        engine.build(engine.Commands(env, run / "build.log"), lock, tools, output, run, fetch, packet_flow=True)

def build_openvpn(run: Path, fetch: bool):
    """The pinned OpenVPN core with our C bridge: built once, then copied from its checked cache."""
    sys.path.insert(0, str(ROOT / "tools/openvpn"))
    import engine
    shutil.copytree(engine.prepare(fetch)["engine"], run / "openvpn")

def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        print("E_PLATFORM: FLOW-01E requires macOS 26+ Apple Silicon; execution=NOT_RUN", file=sys.stderr)
        return 69
    if os.getuid() == 0 or os.geteuid() == 0:
        print("E_BUILD_AS_ROOT: ordinary user required", file=sys.stderr); return 77
    run = None; lock = None
    try:
        def output(command): return subprocess.check_output(command, text=True, timeout=30).strip()
        if int(output(["/usr/bin/sw_vers", "-productVersion"]).split(".")[0]) < 26: raise ValueError("OS")
        if int(output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-version"]).split(".")[0]) < 26: raise ValueError("SDK")
        for folder in (ROOT / ".local", ROOT / ".local/external"):
            if folder.is_symlink(): raise ValueError("path")
            folder.mkdir(mode=0o700, exist_ok=True)
        lock = os.open(ROOT / ".local/external/build.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run = Path(tempfile.mkdtemp(prefix="flow.", dir=ROOT / ".local/external"))
        if args.wireguard: build_engine(run, args.fetch)
        if args.openvpn: build_openvpn(run, args.fetch)
        project = generate(ROOT, run, applications=args.applications, signed=args.sign,
                           wireguard=args.wireguard, openvpn=args.openvpn, team=args.team_id, guard=args.guard)
        configuration = "DeveloperID" if args.sign else "Release"
        log_path = run / "build.log"
        command = ["/usr/bin/xcodebuild", "-project", str(project), "-target", "VPN-Splitter-FlowProbe",
                   "-configuration", configuration, "-sdk", "macosx", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO",
                   "SYMROOT=" + str(run / "Products"), "OBJROOT=" + str(run / "Intermediates"),
                   "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO"]
        if args.sign:
            command += [
                "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES",
                "FLOW_DEVELOPMENT_TEAM=" + args.team_id,
                "FLOW_DEVELOPER_ID_IDENTITY=" + args.identity,
                "FLOW_APP_PROFILE_SPECIFIER=" + args.app_profile,
                "FLOW_EXTENSION_PROFILE_SPECIFIER=" + args.extension_profile,
            ]
        else:
            command += ["CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO"]
        if args.applications:
            build = ["/usr/bin/xcrun", "swift", "build", "--package-path", str(ROOT / "Packages/ExternalExecution"),
                     "--scratch-path", str(run / "scope-build"), "--product", "VPNRouteService", "-c", "release",
                     "-Xswiftc", "-warnings-as-errors", "-Xcc", "-Wall", "-Xcc", "-Wextra", "-Xcc", "-Werror"]
            with log_path.open("ab") as log:
                subprocess.run(build, stdout=log, stderr=subprocess.STDOUT, timeout=600, check=True)
            agent = run / "VPNRouteService"
            shutil.copyfile(Path(output(build + ["--show-bin-path"]).splitlines()[-1]) / agent.name, agent)
            agent.chmod(0o755)
            if args.sign:
                run_checked(["/usr/bin/codesign", "--force", "--sign", args.identity, "--options", "runtime",
                             "--timestamp", "--identifier", ROUTE_SERVICE, str(agent)])
        with log_path.open("ab") as log:
            result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=1200)
        if result.returncode:
            raise subprocess.CalledProcessError(result.returncode, command)

        app = run / "Products" / configuration / "VPN-Splitter-FlowProbe.app"
        extensions = list((app / "Contents/Library/SystemExtensions").glob("*.systemextension"))
        if len(extensions) != 1 or extensions[0].is_symlink(): raise ValueError("extension")
        extension = extensions[0]
        if extension.name != EXT_ID + ".systemextension": raise ValueError("extension-filename")
        info = plistlib.loads((extension / "Contents/Info.plist").read_bytes())
        if info.get("CFBundleIdentifier") != EXT_ID: raise ValueError("extension-bundle-id")
        usage = info.get("NSSystemExtensionUsageDescription")
        if not isinstance(usage, str) or not usage.strip(): raise ValueError("extension-usage-description")
        classes = info.get("NetworkExtension", {}).get("NEProviderClasses", {})
        if classes.get("com.apple.networkextension.app-proxy") != "ExternalFlowProvider.ExternalTransparentProbeProvider":
            raise ValueError("provider-class")
        if ("ExternalFlowProbe.PacketTunnelProvider" if args.wireguard else None) != \
                classes.get("com.apple.networkextension.packet-tunnel"):
            raise ValueError("tunnel-provider-class")
        for suffix, symbol in [("data", "GuardDataProvider"), ("packet", "GuardPacketProvider")]:
            if classes.get("com.apple.networkextension.filter-" + suffix) != ("GuardPrototype." + symbol if args.guard else None):
                raise ValueError("guard-provider-class")
        executable = info.get("CFBundleExecutable")
        if not isinstance(executable, str) or Path(executable).name != executable: raise ValueError("executable")
        binary = extension / "Contents/MacOS" / executable
        if binary.is_symlink() or not binary.is_file(): raise ValueError("binary")
        if output(["/usr/bin/xcrun", "lipo", "-archs", str(binary)]) != "arm64": raise ValueError("arch")

        if args.guard:
            symbols = output(["/usr/bin/xcrun", "nm", "-U", str(binary)])
            if not all(item in symbols for item in ("GuardDataProvider", "GuardPacketProvider")):
                raise ValueError("guard-provider-symbol")
        if args.wireguard:
            from packet_flow_assets import require_packet_flow_symbols
            require_packet_flow_symbols(output(["/usr/bin/xcrun", "nm", "-gU", str(binary)]))
        if args.openvpn:
            defined = {line.split()[-1] for line in output(["/usr/bin/xcrun", "nm", "-U", str(binary)]).splitlines() if line}
            if not {"_splitter_ovpn_" + name for name in ("start", "open", "send", "submit", "stop")} <= defined: raise ValueError("openvpn-core")
        app_info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if app_info.get("CFBundleIdentifier") != APP_ID: raise ValueError("app-bundle-id")
        if any(p.get("VPNGuardCandidate") != (True if args.guard else None) for p in (app_info, info)):
            raise ValueError("guard-mode")
        marker = ("Product1" if args.sign else "Unsigned") if args.applications else None
        if any(p.get("VPNApplicationSplit") != marker for p in (app_info, info)):
            raise ValueError("application-mode")
        if args.applications:
            if (any(p.get("CFBundleShortVersionString") != PRODUCT_VERSION for p in (app_info, info)) or
                    not app_info.get("CFBundleVersion") or app_info["CFBundleVersion"] != info.get("CFBundleVersion")):
                raise ValueError("application-version-mismatch")
            for language in ("zh-Hans", "en"):
                resources = app / "Contents/Resources" / (language + ".lproj")
                if not all((resources / name).is_file() for name in ("Localizable.strings", "InfoPlist.strings")):
                    raise ValueError("application-localizations")
            if not (app / "Contents/Resources/mascot-owl.webp").is_file():
                raise ValueError("application-assets")
            licenses.check(app, (project.parent / licenses.FOLDER / licenses.INDEX).read_bytes())
            regions.check(app)
            daemon = app / "Contents/Library/LaunchDaemons" / (ROUTE_SERVICE + ".plist")
            embedded = app / "Contents/Library/LaunchServices/VPNRouteService"
            if (daemon.is_symlink() or plistlib.loads(daemon.read_bytes()) != service_plist() or
                    embedded.is_symlink() or not os.access(embedded, os.X_OK) or embedded.read_bytes() != agent.read_bytes()):
                raise ValueError("application-service-mismatch")
        if args.sign:
            verify_signed(extension, identifier=EXT_ID, team=args.team_id, app=False, wireguard=args.wireguard, guard=args.guard)
            verify_signed(app, identifier=APP_ID, team=args.team_id, app=True, wireguard=args.wireguard, guard=args.guard)

        if args.applications:
            if args.sign:
                fields = codesign_fields(embedded)
                if (fields.get("identifier") != ROUTE_SERVICE or fields.get("team") != args.team_id or
                        fields.get("developer_id") != "yes" or fields.get("runtime") != "yes" or not fields.get("timestamp")):
                    raise ValueError("route-service-signature")
                run_checked(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)])
            destination = app.parent / "VPN Splitter.app"
            app.rename(destination)
            binary = destination / binary.relative_to(app)
            app = destination

        digest = hashlib.sha256(binary.read_bytes()).hexdigest()
        signing = "LOCAL_DEVELOPER_ID_VERIFIED" if args.sign else "UNSIGNED"
        result_text = (
            "schema=external-flow-build-v5\n"
            f"application_host={marker or 'NO'}\n"
            "compile_link=PASS\n"
            "execution=NOT_RUN\n"
            "network_settings=NOT_APPLIED\n"
            "extension_activation=NOT_REQUESTED\n"
            f"signing={signing}\n"
            "system_acceptance=NOT_RUN\n"
            "provider_roundtrip=NOT_RUN\n"
            f"flow_copying={'TCP_UDP_APPLICATION' if args.applications else 'TCP_UDP_TRIAL'}\n"
            f"guard={'CANDIDATE_NOT_ACTIVATED' if args.guard else 'NOT_BUILT'}\n"
            f"wireguard={'COMPILED' if args.wireguard else 'NOT_BUILT'}\n"
            f"openvpn={'COMPILED' if args.openvpn else 'NOT_BUILT'}\n"
            f"extension_sha256={digest}\n"
        )
        (run / "result.txt").write_text(result_text)
        print(result_text, end="")
        print("App: " + str(app))
        print("Local results: " + str(run))
        return 0
    except Exception as error:
        # Engine errors are its own fixed messages. Other text may hold local paths.
        engine_error = type(error).__name__ == "BuildError"
        if not engine_error and not isinstance(error, (OSError, ValueError, subprocess.SubprocessError)): raise
        if engine_error: print("VPN engine: " + str(error), file=sys.stderr)
        elif type(error) is ValueError: print("Check: " + str(error), file=sys.stderr)
        print("E_EXTERNAL_FLOW_BUILD: build/sign verification failed; no provider was installed or activated", file=sys.stderr)
        if run: print("Local build log: " + str(run / "build.log"), file=sys.stderr)
        return 2
    finally:
        if lock is not None: os.close(lock)

if __name__ == "__main__":
    os.umask(0o077)
    raise SystemExit(main())
