# SPDX-License-Identifier: MIT
"""Generate isolated App + Transparent Proxy system extension project for FLOW-01B."""
from __future__ import annotations
import copy, hashlib, importlib.util, json, os
from datetime import datetime, timezone
from pathlib import Path
import plistlib

def load_generator(root: Path):
    spec = importlib.util.spec_from_file_location("s1_generator", root / "tools/s1/generate-project.py")
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module

ROUTE_SERVICE = "io.github.xiaodou997.VPNSplitter.RouteService"

def service_plist():
    return {"Label": ROUTE_SERVICE, "BundleProgram": "Contents/Library/LaunchServices/VPNRouteService",
            "MachServices": {ROUTE_SERVICE: True}, "RunAtLoad": False, "KeepAlive": False,
            "ProcessType": "Interactive", "ExitTimeOut": 180, "AssociatedBundleIdentifiers":
                ["io.github.xiaodou997.VPNSplitter.FlowProbe"]}

def generate(root: Path, run: Path, generator=None, *, applications=False, signed=False) -> Path:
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
            info["VPNApplicationSplit"] = "Product1" if signed else "Unsigned"
            info["NSSystemExtensionUsageDescription"] = "识别所选应用的新连接，让它们通过本机网络直连。"
        app_info["CFBundleDisplayName"] = "VPN Splitter"
        app_info["CFBundleName"] = "VPN Splitter"
        app_info["CFBundleShortVersionString"] = "1.0.0"
        ext_info["CFBundleShortVersionString"] = "1.0.0"
        ext_info["CFBundleDisplayName"] = "VPN Splitter · 应用代理"
    app_plist = folder / "app-Info.plist"; app_plist.write_bytes(plistlib.dumps(app_info))
    ext_plist = folder / "extension-Info.plist"; ext_plist.write_bytes(plistlib.dumps(ext_info))
    app_ent = folder / "app.entitlements"; app_ent.write_bytes(plistlib.dumps({
        "com.apple.developer.networking.networkextension": ["app-proxy-provider-systemextension"],
        "com.apple.developer.system-extension.install": True
    }))
    ext_ent = folder / "extension.entitlements"; ext_ent.write_bytes(plistlib.dumps({
        "com.apple.developer.networking.networkextension": ["app-proxy-provider-systemextension"],
        "com.apple.security.app-sandbox": True,
        "com.apple.security.network.client": True
    }))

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
    for role, sources in (("app", app_sources), ("tunnel", [base / "main.swift"])):
        for source in sources:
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

    app_product = objects[gen.ident("app.product")]
    app_product["path"] = "VPN-Splitter-FlowProbe.app"
    ext_product = objects[gen.ident("tunnel.product")]
    ext_product["path"] = "io.github.xiaodou997.VPNSplitter.FlowProbeExtension.systemextension"

    for name in ("Debug", "Release", "DeveloperID"):
        app = objects[gen.ident("app." + name)]["buildSettings"]
        app.update({
            "PRODUCT_BUNDLE_IDENTIFIER": "io.github.xiaodou997.VPNSplitter.FlowProbe",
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
            "PRODUCT_BUNDLE_IDENTIFIER": "io.github.xiaodou997.VPNSplitter.FlowProbeExtension",
            "PRODUCT_NAME": "io.github.xiaodou997.VPNSplitter.FlowProbeExtension",
            "PRODUCT_MODULE_NAME": "ExternalFlowProbe", "EXECUTABLE_NAME": "ExternalFlowProbe",
            "INFOPLIST_FILE": str(ext_plist), "CODE_SIGN_ENTITLEMENTS": str(ext_ent),
            "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO", "ENABLE_APP_SANDBOX": "YES",
            "WRAPPER_EXTENSION": "systemextension", "SKIP_INSTALL": "YES"
        })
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
