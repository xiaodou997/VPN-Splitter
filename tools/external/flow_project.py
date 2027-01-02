# SPDX-License-Identifier: MIT
"""Generate isolated App + Transparent Proxy system extension project for FLOW-01B."""
from __future__ import annotations
import copy, hashlib, importlib.util, json, os
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import licenses
import regions
from product_version import PRODUCT_VERSION

def load_generator(root: Path):
    spec = importlib.util.spec_from_file_location("s1_generator", root / "tools/s1/generate-project.py")
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module

APP_ID = "io.github.xiaodou997.VPNSplitter.FlowProbe"
EXTENSION_ID = APP_ID + "Extension"
PROXY = "app-proxy-provider-systemextension"
TUNNEL = "packet-tunnel-provider-systemextension"
TUNNEL_SOURCES = ("apps/macos/PacketTunnel/PacketTunnelProvider.swift",
                  "integrations/wireguard/ManagedWireGuardNativeInput.swift",
                  "integrations/wireguard/ManagedServerNames.swift",
                  "integrations/wireguard/ManagedUnderlayMonitor.swift",
                  "integrations/wireguard/ManagedTunnelSession.swift",
                  "integrations/wireguard/ManagedSites.swift",
                  "integrations/wireguard/ManagedSiteLookup.swift",
                  "integrations/wireguard/ManagedNames.swift", "integrations/wireguard/ManagedTunnelPaths.swift",
                  "integrations/wireguard/ManagedPacketFlowSession.swift")
OPENVPN_SOURCES = ("integrations/openvpn/OpenVPNEngine.swift", "integrations/openvpn/ManagedOpenVPNSession.swift")

def network_extensions(wireguard, guard=False):
    return ([PROXY, TUNNEL] if wireguard else [PROXY]) + (["content-filter-provider-systemextension"] if guard else [])

def tunnel_group(team):
    """macOS groups with the team prefix need no entry in the provisioning profile."""
    return (team or "UNSIGNED") + "." + APP_ID + ".managed"

ROUTE_SERVICE = "io.github.xiaodou997.VPNSplitter.RouteService"

def service_plist():
    return {"Label": ROUTE_SERVICE, "BundleProgram": "Contents/Library/LaunchServices/VPNRouteService",
            "MachServices": {ROUTE_SERVICE: True}, "RunAtLoad": False, "KeepAlive": False,
            "ProcessType": "Interactive", "ExitTimeOut": 180, "AssociatedBundleIdentifiers":
                [APP_ID]}

def generate(root: Path, run: Path, generator=None, *, applications=False, signed=False,
             wireguard=False, openvpn=False, team=None, guard=False) -> Path:
    if guard and not wireguard: raise ValueError("E_GUARD_NEEDS_MANAGED_XPC")
    if wireguard and not applications:
        raise ValueError("E_FLOW_WIREGUARD_NEEDS_APPLICATIONS")
    if openvpn and not wireguard: # Both protocols share one provider and its delivery.
        raise ValueError("E_FLOW_OPENVPN_NEEDS_WIREGUARD")
    root = root.resolve(); run = run.resolve(); gen = generator or load_generator(root)
    project = copy.deepcopy(gen.build_project()); objects = project["objects"]
    folder = run / "flow-project"; folder.mkdir(mode=0o700)
    xcode = folder / "VPN-Splitter-FlowProbe.xcodeproj"; xcode.mkdir(mode=0o700)
    def ident(label): return hashlib.sha256(("flow." + label).encode()).hexdigest()[:24].upper()
    def add(label, **value):
        key = ident(label)
        if key in objects: raise ValueError("E_FLOW_PROJECT_COLLISION")
        objects[key] = value; return key

    # The base project lives under apps/macos; this generated project does not.
    for value in objects.values():
        if value.get("isa") == "PBXFileReference" and value.get("path", "").startswith("Config/"):
            value["path"] = str(root / "apps/macos" / value["path"])
            value["sourceTree"] = "<absolute>"

    # Generated build owns its Info/entitlement files; source files stay in repo.
    # CFBundleVersion must increase on every build: OSSystemExtensionRequest
    # .replace silently keeps the old binary when versions do not advance.
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d.%H%M")
    app_info = {
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleName": "$(PRODUCT_NAME)", "CFBundleDisplayName": "VPN-Splitter Flow Probe",
        "CFBundlePackageType": "APPL", "CFBundleVersion": stamp, "CFBundleShortVersionString": "0.1+" + stamp,
        "LSMinimumSystemVersion": "26.0", "NSPrincipalClass": "NSApplication",
        "NSSystemExtensionUsageDescription": "Validate the VPN-Splitter transparent proxy capability probe."
    }
    ext_info = {
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)", "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleName": "$(PRODUCT_NAME)", "CFBundleDisplayName": "VPN-Splitter Flow Probe Extension",
        "CFBundlePackageType": "SYSX", "CFBundleVersion": stamp, "CFBundleShortVersionString": "0.1+" + stamp,
        "LSMinimumSystemVersion": "26.0",
        "NSSystemExtensionUsageDescription": "Validate the VPN-Splitter transparent proxy capability probe.",
        "NetworkExtension": {"NEProviderClasses": {
            "com.apple.networkextension.app-proxy": "ExternalFlowProvider.ExternalTransparentProbeProvider"
        }}
    }
    if applications:
        for info in (app_info, ext_info):
            info["CFBundleShortVersionString"] = PRODUCT_VERSION
            info["VPNApplicationSplit"] = "Product1" if signed else "Unsigned"
            info["NSSystemExtensionUsageDescription"] = "识别所选应用的新连接，让它们通过本机网络直连。"
        objects[gen.ident("project")].update(developmentRegion="zh-Hans", knownRegions=["zh-Hans", "en", "Base"])
        app_info.update(CFBundleDevelopmentRegion="zh-Hans", CFBundleLocalizations=["zh-Hans", "en"])
        app_info["CFBundleDisplayName"] = "VPN Splitter"
        app_info["CFBundleName"] = "VPN Splitter"
        ext_info["CFBundleDisplayName"] = "VPN Splitter · 应用代理"
    if wireguard:
        group = tunnel_group(team)
        for info in (app_info, ext_info):
            info.update(VPNPacketFlowRuntime=True, VPNManagedAppIdentifier=APP_ID,
                        VPNManagedProviderIdentifier=EXTENSION_ID, VPNManagedTeamIdentifier=team or "",
                        VPNManagedAppGroup=group, VPNManagedMachService=group + ".credentials")
            info["NSSystemExtensionUsageDescription"] = "让你选择的应用和网站走指定的网络，并连接你导入的 VPN。"
            if openvpn: info["VPNOpenVPNRuntime"] = True
        # One system extension holds both providers; the system runs them in one process.
        ext_info["NetworkExtension"]["NEProviderClasses"]["com.apple.networkextension.packet-tunnel"] = \
            "ExternalFlowProbe.PacketTunnelProvider"
        ext_info["NetworkExtension"]["NEMachServiceName"] = group + ".credentials"
    if guard:
        for info in (app_info, ext_info):
            info["VPNGuardCandidate"] = True
            info["NSSystemExtensionUsageDescription"] = "让所选流量通过 VPN，并在 VPN 断开时试验阻止直连。"
        ext_info["NetworkExtension"]["NEProviderClasses"].update({
            "com.apple.networkextension.filter-data": "GuardPrototype.GuardDataProvider",
            "com.apple.networkextension.filter-packet": "GuardPrototype.GuardPacketProvider"})
    app_plist = folder / "app-Info.plist"; app_plist.write_bytes(plistlib.dumps(app_info))
    ext_plist = folder / "extension-Info.plist"; ext_plist.write_bytes(plistlib.dumps(ext_info))
    app_rights = {"com.apple.developer.networking.networkextension": network_extensions(wireguard, guard),
                  "com.apple.developer.system-extension.install": True}
    ext_rights = {"com.apple.developer.networking.networkextension": network_extensions(wireguard, guard),
                  "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True}
    if wireguard:
        for rights in (app_rights, ext_rights):
            rights["com.apple.security.application-groups"] = [group]
        # Both protocols use a local UDP port, which the sandbox counts as a server.
        ext_rights["com.apple.security.network.server"] = True
    app_ent = folder / "app.entitlements"; app_ent.write_bytes(plistlib.dumps(app_rights))
    ext_ent = folder / "extension.entitlements"; ext_ent.write_bytes(plistlib.dumps(ext_rights))

    # Remove original WG/ProviderConfiguration package graph and source files.
    objects[gen.ident("project")]["packageReferences"] = []
    for role in ("app", "tunnel"):
        objects[gen.ident(role + ".sources")]["files"] = []
        objects[gen.ident(role + ".frameworks")]["files"] = []
        objects[gen.ident(role + ".target")]["packageProductDependencies"] = []

    base = root / "integrations/external-flow"
    app_sources = [base / name for name in ("FlowProbeApp.swift", "FlowProbeController.swift", "FlowProbeGuard.swift")]
    if applications:
        app_sources = sorted((root / "Packages/ExternalCore/Sources/ExternalPreview").glob("*.swift"))
        app_sources.append(base / "NativeApplicationProxy.swift")
        service_info = folder / (ROUTE_SERVICE + ".plist")
        service_info.write_bytes(plistlib.dumps(service_plist()))
        for item, source, destination, kind in [
                ("daemon", service_info, "LaunchDaemons", "text.plist.xml"),
                ("route", run / "VPNRouteService", "LaunchServices", "compiled.mach-o.executable")]:
            ref = add(item + ".file", isa="PBXFileReference", lastKnownFileType=kind,
                      path=str(source), sourceTree="<absolute>")
            objects[gen.ident("root")]["children"].append(ref)
            build = add(item + ".copy", isa="PBXBuildFile", fileRef=ref)
            phase = add(item + ".phase", isa="PBXCopyFilesBuildPhase", buildActionMask="2147483647",
                        dstPath="$(CONTENTS_FOLDER_PATH)/Library/" + destination, dstSubfolderSpec="16",
                        files=[build], name="Embed " + destination, runOnlyForDeploymentPostprocessing="0")
            objects[gen.ident("app.target")]["buildPhases"].append(phase)
        icon = objects[gen.ident("app.Assets.xcassets")]
        icon.update(path=str(root / "apps/macos/App/Assets.xcassets"), sourceTree="<absolute>")
        brand = add("owl", isa="PBXFileReference", lastKnownFileType="file",
                    path=str(root / "assets/branding/mascot-owl.webp"), sourceTree="<absolute>")
        objects[gen.ident("root")]["children"].append(brand)
        objects[gen.ident("app.resources")]["files"].append(add("owl.build", isa="PBXBuildFile", fileRef=brand))
        for language in app_info["CFBundleLocalizations"]:
            folder_name = language + ".lproj"
            directory = root / "apps/macos/Localization" / folder_name
            ref = add(folder_name, isa="PBXFileReference", lastKnownFileType="folder",
                      path=str(directory), sourceTree="<absolute>")
            objects[gen.ident("root")]["children"].append(ref)
            objects[gen.ident("app.resources")]["files"].append(add(folder_name + ".build", isa="PBXBuildFile", fileRef=ref))
        texts = licenses.write(root, folder, wireguard=wireguard, openvpn=openvpn)
        notices = add("licenses", isa="PBXFileReference", lastKnownFileType="folder", path=str(texts), sourceTree="<absolute>")
        objects[gen.ident("root")]["children"].append(notices)
        objects[gen.ident("app.resources")]["files"].append(add("licenses.build", isa="PBXBuildFile", fileRef=notices))
        # ADR-RULE-GEO-01: the extension decides with it, and the app reads the same file.
        table = add("regions", isa="PBXFileReference", lastKnownFileType="file", path=str(regions.checked()), sourceTree="<absolute>")
        objects[gen.ident("root")]["children"].append(table)
        objects[gen.ident("tunnel.target")]["buildPhases"].append(add(
            "tunnel.resources", isa="PBXResourcesBuildPhase", buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0",
            files=[add("regions.build", isa="PBXBuildFile", fileRef=table)]))
    tunnel_sources = [base / "main.swift"]
    if wireguard: tunnel_sources += [root / name for name in TUNNEL_SOURCES]
    if openvpn: tunnel_sources += [root / name for name in OPENVPN_SOURCES]
    for role, sources in (("app", app_sources), ("tunnel", tunnel_sources)):
        for source in sources:
            if source.is_symlink() or not source.is_file(): raise ValueError("E_FLOW_SOURCE")
            source_name = source.name
            ref = add(role + "." + source_name + ".source", isa="PBXFileReference",
                      lastKnownFileType="sourcecode.swift", path=str(source), sourceTree="<absolute>")
            build = add(role + "." + source_name + ".source.build", isa="PBXBuildFile", fileRef=ref)
            objects[gen.ident("root")]["children"].append(ref)
            objects[gen.ident(role + ".sources")]["files"].append(build)

    package = add("ExternalFlow.package", isa="XCLocalSwiftPackageReference",
                  relativePath=os.path.relpath(root / "Packages/ExternalFlow", folder))
    objects[gen.ident("project")]["packageReferences"].append(package)
    dep = add("ExternalFlowProvider.dep", isa="XCSwiftPackageProductDependency",
              package=package, productName="ExternalFlowProvider")
    link = add("ExternalFlowProvider.link", isa="PBXBuildFile", productRef=dep)
    objects[gen.ident("tunnel.target")]["packageProductDependencies"].append(dep)
    objects[gen.ident("tunnel.frameworks")]["files"].append(link)

    wire_package = add("ExternalFlowWire.package", isa="XCLocalSwiftPackageReference",
                       relativePath=os.path.relpath(root / "Packages/ExternalFlowWire", folder))
    objects[gen.ident("project")]["packageReferences"].append(wire_package)
    wire_dep = add("ExternalFlowWire.dep", isa="XCSwiftPackageProductDependency",
                   package=wire_package, productName="ExternalFlowWire")
    wire_link = add("ExternalFlowWire.link", isa="PBXBuildFile", productRef=wire_dep)
    objects[gen.ident("app.target")]["packageProductDependencies"].append(wire_dep)
    objects[gen.ident("app.frameworks")]["files"].append(wire_link)

    flow_core_dep = add("ExternalFlowCore.dep", isa="XCSwiftPackageProductDependency",
                        package=package, productName="ExternalFlowCore")
    flow_core_link = add("ExternalFlowCore.link", isa="PBXBuildFile", productRef=flow_core_dep)
    objects[gen.ident("app.target")]["packageProductDependencies"].append(flow_core_dep)
    objects[gen.ident("app.frameworks")]["files"].append(flow_core_link)

    packages = ["ExternalCore", "PolicyCore"]
    if applications:
        packages.extend(["ExternalControl", "AppCore", "ProviderConfiguration"])
    for package_name in packages:
        package_ref = add(package_name + ".package", isa="XCLocalSwiftPackageReference",
                          relativePath=os.path.relpath(root / "Packages" / package_name, folder))
        objects[gen.ident("project")]["packageReferences"].append(package_ref)
        package_dep = add(package_name + ".dep", isa="XCSwiftPackageProductDependency",
                          package=package_ref, productName=package_name)
        package_link = add(package_name + ".link", isa="PBXBuildFile", productRef=package_dep)
        objects[gen.ident("app.target")]["packageProductDependencies"].append(package_dep)
        objects[gen.ident("app.frameworks")]["files"].append(package_link)

    if wireguard:
        for name, path, products in [
                ("PolicyCore", None, ["PolicyCore"]), ("ProviderConfiguration", None, ["ProviderConfiguration"]),
                ("ProviderSession", root / "Packages/ProviderSession", ["ProviderSession"]),
                ("ManagedSettings", root / "Packages/ManagedSettings", ["ManagedSettings", "ManagedSettingsApple"]),
                ("WireGuardKit", run / "wireguard-apple", ["WireGuardKit"])]:
            package_ref = ident(name + ".package")
            if path is not None:
                package_ref = add(name + ".package", isa="XCLocalSwiftPackageReference", relativePath=os.path.relpath(path, folder))
                objects[gen.ident("project")]["packageReferences"].append(package_ref)
            for product in products:
                dep = add("tunnel." + product + ".dep", isa="XCSwiftPackageProductDependency", package=package_ref, productName=product)
                objects[gen.ident("tunnel.target")]["packageProductDependencies"].append(dep)
                objects[gen.ident("tunnel.frameworks")]["files"].append(
                    add("tunnel." + product + ".link", isa="PBXBuildFile", productRef=dep))

    if guard:
        dep = add("guard.dep", isa="XCSwiftPackageProductDependency",
                  package=ident("ExternalCore.package"), productName="GuardPrototype")
        objects[gen.ident("tunnel.target")]["packageProductDependencies"].append(dep)
        objects[gen.ident("tunnel.frameworks")]["files"].append(add("guard.link", isa="PBXBuildFile", productRef=dep))
    app_product = objects[gen.ident("app.product")]
    app_product["path"] = "VPN-Splitter-FlowProbe.app"
    ext_product = objects[gen.ident("tunnel.product")]
    ext_product["path"] = EXTENSION_ID + ".systemextension"

    for name in ("Debug", "Release", "DeveloperID"):
        app = objects[gen.ident("app." + name)]["buildSettings"]
        app.update({
            "PRODUCT_BUNDLE_IDENTIFIER": APP_ID,
            "PRODUCT_NAME": "VPN-Splitter-FlowProbe", "PRODUCT_MODULE_NAME": "ExternalFlowProbeApp",
            "EXECUTABLE_NAME": "VPN-Splitter-FlowProbe", "INFOPLIST_FILE": str(app_plist),
            "CODE_SIGN_ENTITLEMENTS": str(app_ent), "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO",
            "ENABLE_APP_SANDBOX": "NO"
        })
        if applications:
            app["COPY_PHASE_STRIP"] = "NO"
            app["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = ["$(inherited)", "VPN_APPLICATION_HOST"]
        if name == "DeveloperID":
            app.update({
                "CODE_SIGN_STYLE": "Manual",
                "DEVELOPMENT_TEAM": "$(FLOW_DEVELOPMENT_TEAM)",
                "CODE_SIGN_IDENTITY": "$(FLOW_DEVELOPER_ID_IDENTITY)",
                "OTHER_CODE_SIGN_FLAGS": "--timestamp",
                "PROVISIONING_PROFILE_SPECIFIER": "$(FLOW_APP_PROFILE_SPECIFIER)"
            })
        ext = objects[gen.ident("tunnel." + name)]["buildSettings"]
        ext.update({
            "PRODUCT_BUNDLE_IDENTIFIER": EXTENSION_ID,
            "PRODUCT_NAME": EXTENSION_ID,
            "PRODUCT_MODULE_NAME": "ExternalFlowProbe", "EXECUTABLE_NAME": "ExternalFlowProbe",
            "INFOPLIST_FILE": str(ext_plist), "CODE_SIGN_ENTITLEMENTS": str(ext_ent),
            "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO", "ENABLE_APP_SANDBOX": "YES",
            "WRAPPER_EXTENSION": "systemextension", "SKIP_INSTALL": "YES"
        })
        if wireguard:
            ext["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = ["$(inherited)", "VPNSPLITTER_PACKET_FLOW_RUNTIME"]
            ext["OTHER_LDFLAGS"] = ["$(inherited)", "-L" + str(run / "lib"), "-force_load", str(run / "lib/libwg-go.a"),
                                    "-lresolv", "-framework", "Security", "-framework", "CoreFoundation",
                                    "-framework", "SystemConfiguration"]
        if guard:
            ext["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].append("VPN_GUARD_CANDIDATE")
        if openvpn:
            ext["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].append("VPNSPLITTER_OPENVPN_RUNTIME")
            ext["SWIFT_INCLUDE_PATHS"] = ["$(inherited)", str(run / "openvpn")]
            ext["OTHER_LDFLAGS"] += [str(run / "openvpn/libsplitter-openvpn.a"), "-lc++",
                                     "-framework", "IOKit", "-framework", "CoreServices"]
        if name == "DeveloperID":
            ext.update({
                "CODE_SIGN_STYLE": "Manual",
                "DEVELOPMENT_TEAM": "$(FLOW_DEVELOPMENT_TEAM)",
                "CODE_SIGN_IDENTITY": "$(FLOW_DEVELOPER_ID_IDENTITY)",
                "OTHER_CODE_SIGN_FLAGS": "--timestamp",
                "PROVISIONING_PROFILE_SPECIFIER": "$(FLOW_EXTENSION_PROFILE_SPECIFIER)"
            })
        if name != "DeveloperID":
            app.pop("PROVISIONING_PROFILE_SPECIFIER", None)
            ext.pop("PROVISIONING_PROFILE_SPECIFIER", None)

    objects[gen.ident("app.target")]["name"] = "VPN-Splitter-FlowProbe"
    objects[gen.ident("app.target")]["productName"] = "VPN-Splitter-FlowProbe"
    objects[gen.ident("tunnel.target")]["name"] = "FlowProbeExtension"
    objects[gen.ident("tunnel.target")]["productName"] = "FlowProbeExtension"

    text = "// !$*UTF8*$!\n" + gen.serialize(project) + "\n"
    (xcode / "project.pbxproj").write_text(text, encoding="utf-8")
    (folder / "project-objects.json").write_text(json.dumps(project, indent=2) + "\n")
    return xcode
