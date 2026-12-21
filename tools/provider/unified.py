# SPDX-License-Identifier: MIT
"""Build the matching v2 daemon before Xcode seals the containing app. No installation."""
import hashlib
import plistlib
import re
import shutil
import subprocess
import runpy

HOST = "io.github.xiaodou997.VPNSplitter"
HELPER = HOST + ".UnifiedHelper"
SERVICE = HOST + ".ExternalHelper.v2"


def build_helper(root, run, commands, signed, trial):
    if trial and not signed:
        raise ValueError("E_PRODUCT_TRIAL_REQUIRES_SIGNING")
    builder = runpy.run_path(str(root / "tools/external/helper-build.py"))
    plist = builder["launch_plist"]()
    if plist["Label"] != SERVICE or plist["BundleProgram"] != "Contents/Library/LaunchServices/VPNExternalHelper":
        raise ValueError("E_PRODUCT_SERVICE")
    (run / (SERVICE + ".plist")).write_bytes(plistlib.dumps(plist))
    arguments = ["/usr/bin/xcrun", "swift", "build", "--package-path", str(root / "Packages/ExternalExecution"),
                 "--scratch-path", str(run / "helper-build"), "-c", "release", "--product", "VPNExternalHelper",
                 "-Xswiftc", "-warnings-as-errors", "-Xswiftc", "-DVPN_UNIFIED_HELPER"]
    if trial:
        arguments += ["-Xswiftc", "-DEXTERNAL_HELPER_ROUTE_TRIAL", "-Xswiftc", "-DEXTERNAL_HELPER_SUSTAINED"]
    commands.run(arguments, timeout=900)
    source = run / "helper-build/release/VPNExternalHelper"
    if source.is_symlink() or not source.is_file() or run not in source.resolve().parents:
        raise ValueError("E_PRODUCT_HELPER")
    target = run / source.name
    shutil.copy2(source, target)
    if signed:
        commands.run(["/usr/bin/codesign", "--force", "--sign", "Apple Development",
                      "--timestamp=none", "--options", "runtime", "--identifier", HELPER, str(target)])


def verify_components(root, app, extension, commands, signed, trial):
    if signed:
        verifier = runpy.run_path(str(root / "tools/s1/verify-bundle.py"))
        try:
            verifier["verify"](app, "development")
        except Exception as error:
            raise ValueError("E_PRODUCT_PROFILES") from error
    builder = runpy.run_path(str(root / "tools/external/helper-build.py"))
    service = app / "Contents/Library/LaunchDaemons" / (SERVICE + ".plist")
    plist = plistlib.loads(service.read_bytes())
    if plist != builder["launch_plist"]():
        raise ValueError("E_PRODUCT_DAEMON")
    daemon = app / plist["BundleProgram"]
    if daemon.is_symlink() or not daemon.is_file() or commands.run(["/usr/bin/xcrun", "lipo", "-archs", str(daemon)]) != "arm64":
        raise ValueError("E_PRODUCT_DAEMON")
    marker = "P2Trial" if trial else "P2Review"
    team = None
    expected_group = None
    for bundle, identifier in ((app, HOST), (extension, HOST + ".PacketTunnel"), (daemon, HELPER)):
        if bundle != daemon:
            info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
            if (info.get("VPNUnifiedHost") != marker or info.get("CFBundleIdentifier") != identifier or
                    info.get("VPNPacketFlowRuntime") is not True or info.get("CFBundleVersion") != "7" or
                    info.get("VPNUnifiedTrial") is not trial):
                raise ValueError("E_PRODUCT_INFO")
            if signed and not (bundle / "Contents/embedded.provisionprofile").is_file():
                raise ValueError("E_PRODUCT_PROFILE")
        if not signed:
            continue
        details = commands.run(["/usr/bin/codesign", "-dv", "--verbose=4", str(bundle)])
        match = re.search(r"^TeamIdentifier=([0-9A-Z]{10})$", details, re.M)
        if not match or "(runtime)" not in details or team and team != match[1]:
            raise ValueError("E_PRODUCT_TEAM")
        team = match[1]
        req = builder["requirement"](identifier, team)
        if bundle != daemon:
            group = info.get("VPNManagedAppGroup")
            if expected_group is None:
                expected_group = group
            if (group != team + "." + HOST + ".managed" or group != expected_group or
                    info.get("VPNManagedMachService") != group + ".credentials"):
                raise ValueError("E_PRODUCT_GROUP")
            try:
                entitlements = plistlib.loads(subprocess.check_output(
                    ["/usr/bin/codesign", "-d", "--entitlements", ":-", str(bundle)], stderr=subprocess.DEVNULL, timeout=15))
            except (subprocess.SubprocessError, plistlib.InvalidFileException) as error:
                raise ValueError("E_PRODUCT_ENTITLEMENTS") from error
            if (entitlements.get("com.apple.security.application-groups") != [group] or
                    not entitlements.get("com.apple.application-identifier", "").endswith("." + identifier) or
                    info.get("VPNManagedTeamIdentifier") != team or
                    (bundle == extension and info["NetworkExtension"]["NEMachServiceName"] != group + ".credentials")):
                raise ValueError("E_PRODUCT_GROUP")
            req += f' and info[VPNUnifiedHost] = "{marker}"'
        commands.run(["/usr/bin/codesign", "--verify", "--strict", "-R", req, str(bundle)])
    return hashlib.sha256(daemon.read_bytes()).hexdigest()
