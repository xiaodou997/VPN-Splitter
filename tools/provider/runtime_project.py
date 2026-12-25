# SPDX-License-Identifier: MIT
"""Generate a separate integrated Xcode project; never rewrite the checked-in spike."""
from __future__ import annotations
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib

SOURCES = ("ManagedWireGuardNativeInput.swift", "ManagedServerNames.swift", "ManagedUnderlayMonitor.swift", "ManagedTunnelSession.swift", "ManagedSites.swift", "ManagedSiteLookup.swift", "ManagedPacketFlowSession.swift")

def load_generator(root: Path):
    spec = importlib.util.spec_from_file_location("s1_generator", root / "tools/s1/generate-project.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

def generate(root: Path, run: Path, generator=None, *, unified=False, trial=False) -> Path:
    root = root.resolve(); run = run.resolve()
    gen = generator or load_generator(root)
    project = copy.deepcopy(gen.build_project()); objects = project["objects"]
    folder = run / "runtime-project"; folder.mkdir(mode=0o700)
    project_path = folder / "VPN-Splitter.xcodeproj"; project_path.mkdir(mode=0o700)
    def ident(label): return hashlib.sha256(("runtime." + label).encode()).hexdigest()[:24].upper()
    def add(label, **value):
        key = ident(label)
        if key in objects: raise ValueError("E_RUNTIME_PROJECT_COLLISION")
        objects[key] = value; return key
    # Rebase existing source/config/package references to this isolated project root.
    for value in objects.values():
        if value["isa"] == "PBXFileReference" and value.get("path", "").startswith(("App/", "PacketTunnel/", "Config/")):
            value["path"] = str(root / "apps/macos" / value["path"]); value["sourceTree"] = "<absolute>"
        if value["isa"] == "XCLocalSwiftPackageReference":
            absolute = (root / "apps/macos" / value["relativePath"]).resolve()
            value["relativePath"] = os.path.relpath(absolute, folder)
    for role, directory in (("app", "App"), ("tunnel", "PacketTunnel")):
        info = plistlib.loads((root / "apps/macos" / directory / "Info.plist").read_bytes())
        info["VPNPacketFlowRuntime"] = True
        info["CFBundleDisplayName"] = "VPN-Splitter WireGuard 联调" if role == "app" else "VPN-Splitter Packet Tunnel"
        if unified:
            info["VPNUnifiedHost"] = "P2Trial" if trial else "P2Review"
            info["VPNUnifiedTrial"] = trial
            if role == "app":
                info["CFBundleDisplayName"] = "VPN-Splitter"
                info["NSSystemExtensionUsageDescription"] = "Enable the WireGuard packet tunnel for selected IPv4 destinations."
        info_path = folder / (role + "-Info.plist"); info_path.write_bytes(plistlib.dumps(info))
        for name in ("Debug", "Release", "DeveloperID"):
            settings = objects[gen.ident(role + "." + name)]["buildSettings"]
            settings["INFOPLIST_FILE"] = str(info_path)
            settings["CODE_SIGN_ENTITLEMENTS"] = str(root / "apps/macos" / settings["CODE_SIGN_ENTITLEMENTS"])
            settings["CODE_SIGN_INJECT_BASE_ENTITLEMENTS"] = "NO"
            if unified:
                settings["CURRENT_PROJECT_VERSION"] = "7"
                if role == "app":
                    settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = ["$(inherited)", "VPN_UNIFIED_HOST", "EXTERNAL_HELPER_SUSTAINED"]
            if role == "tunnel":
                settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = ["$(inherited)", "VPNSPLITTER_PACKET_FLOW_RUNTIME"]
                settings["OTHER_LDFLAGS"] = ["$(inherited)", "-L" + str(run / "lib"),
                    "-force_load", str(run / "lib/libwg-go.a"), "-lresolv", "-framework", "Security",
                    "-framework", "CoreFoundation", "-framework", "SystemConfiguration"]
    for filename in SOURCES:
        source = root / "integrations/wireguard" / filename
        if source.is_symlink() or not source.is_file(): raise ValueError("E_RUNTIME_SOURCE")
        ref = add(filename, isa="PBXFileReference", lastKnownFileType="sourcecode.swift", path=str(source), sourceTree="<absolute>")
        build = add(filename + ".build", isa="PBXBuildFile", fileRef=ref)
        objects[gen.ident("root")]["children"].append(ref)
        objects[gen.ident("tunnel.sources")]["files"].append(build)
    for package, path, products in [
        ("ProviderSession", root / "Packages/ProviderSession", ["ProviderSession"]),
        ("ManagedSettings", root / "Packages/ManagedSettings", ["ManagedSettings", "ManagedSettingsApple"]),
        ("WireGuardKit", run / "wireguard-apple", ["WireGuardKit"])
    ]:
        ref = add(package, isa="XCLocalSwiftPackageReference", relativePath=os.path.relpath(path, folder))
        objects[gen.ident("project")]["packageReferences"].append(ref)
        for product in products:
            dep = add(product + ".dep", isa="XCSwiftPackageProductDependency", package=ref, productName=product)
            link = add(product + ".link", isa="PBXBuildFile", productRef=dep)
            objects[gen.ident("tunnel.target")]["packageProductDependencies"].append(dep)
            objects[gen.ident("tunnel.frameworks")]["files"].append(link)
    if unified:
        # Replace the spike entry point. Share the complete P1 UI, never link
        # the legacy developer tools or a second SwiftUI App into this target.
        sources = objects[gen.ident("app.sources")]["files"]
        for item in sources:
            del objects[item]
        sources.clear()
        for source in sorted((root / "Packages/ExternalCore/Sources/ExternalPreview").glob("*.swift")):
            if source.is_symlink() or not source.is_file():
                raise ValueError("E_PRODUCT_SOURCE")
            ref = add("ui." + source.name, isa="PBXFileReference", lastKnownFileType="sourcecode.swift",
                      path=str(source), sourceTree="<absolute>")
            sources.append(add("src." + source.name, isa="PBXBuildFile", fileRef=ref))
            objects[gen.ident("root")]["children"].append(ref)
        if not sources:
            raise ValueError("E_PRODUCT_UI")
        for name in ("ExternalCore", "ExternalControl", "ExternalFlowWire", "AppCore"):
            ref = add(name, isa="XCLocalSwiftPackageReference", relativePath=os.path.relpath(root / "Packages" / name, folder))
            objects[gen.ident("project")]["packageReferences"].append(ref)
            dep = add(name + ".dep", isa="XCSwiftPackageProductDependency", package=ref, productName=name)
            objects[gen.ident("app.target")]["packageProductDependencies"].append(dep)
            objects[gen.ident("app.frameworks")]["files"].append(add(name + ".link", isa="PBXBuildFile", productRef=dep))
        for dest, source, typ in [
            ("LaunchServices", run / "VPNExternalHelper", "compiled.mach-o.executable"),
            ("LaunchDaemons", run / "io.github.xiaodou997.VPNSplitter.ExternalHelper.v2.plist", "text.plist.xml"),
            ("Resources", root / "assets/branding/mascot-owl.webp", "file")]:
            if source.is_symlink() or not source.is_file():
                raise ValueError("E_PRODUCT_COMPONENT")
            ref = add(dest, isa="PBXFileReference", lastKnownFileType=typ, path=str(source), sourceTree="<absolute>")
            objects[gen.ident("root")]["children"].append(ref)
            entry = add(dest + ".file", isa="PBXBuildFile", fileRef=ref)
            path = "Resources" if dest == "Resources" else "Library/" + dest
            phase = add(dest + ".embed", isa="PBXCopyFilesBuildPhase", buildActionMask="2147483647",
                        dstPath="$(CONTENTS_FOLDER_PATH)/" + path, dstSubfolderSpec="16", files=[entry],
                        name="Embed " + dest, runOnlyForDeploymentPostprocessing="0")
            objects[gen.ident("app.target")]["buildPhases"].append(phase)
    text = "// !$*UTF8*$!\n" + gen.serialize(project) + "\n"
    (project_path / "project.pbxproj").write_text(text, encoding="utf-8")
    (folder / "project-objects.json").write_text(json.dumps(project, indent=2) + "\n")
    return project_path
