#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the restored iOS touch paths in an isolated simulator, without Wine."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import controls


def extract(app, out):
    text = (app / "ContentView.swift").read_text()

    def part(start, end):
        a = text.index(start)
        return text[a:text.index(end, a)]

    # Real visibility policy, timer callbacks, direct Windows contacts, both
    # mouse routes, and the real controls window's geometric hit test.
    gate = part("@MainActor enum TouchMouseGate {", "/// iPhone Duo's tabletop pose")
    hit = part("    @MainActor func hitsInteractive(", "\n}\n")
    window = part("    override func hitTest(_ point: CGPoint, with event: UIEvent?)", "\n}\n")
    pointer = part("    private var tmDownPoints:", "\n}\n")
    tv = part("    static func tvChanged() {", "\n    }\n") + "\n    }\n"
    observers = part("        let notifications = NotificationCenter.default", "        MetalBackedView.keyboardTarget = self")
    source = (Path(__file__).with_name("Probe.swift")).read_text()
    (out / "Probe.swift").write_text(source.replace("// TOUCH_GATE", gate)
                                    .replace("// WINDOW_HIT", hit).replace("// WINDOW_ROUTE", window)
                                    .replace("    // TV_CALLBACK", tv)
                                    .replace("        // WINDOW_OBSERVERS", observers)
                                    .replace("// POINTER_METHODS", pointer))


def project(folder, app, *, mac_session=False):
    controls.prepare(folder, folder)
    # The Mac host only needs the default controller. Exercise the other
    # built-ins from the restored app, up to the end of its layout extension.
    presets = (app / "TouchControlPresets.swift").read_text()
    end = presets.index("\n}", presets.index("    enum Arrangement:")) + 2
    (folder / "Touch/TouchControlPresets.swift").write_text(presets[:end] + "\n")
    extract(app, folder)
    files = controls.swift_files(folder) + [folder / "Probe.swift", app / "BCDTouchAcceleration.swift"]
    files.append(ROOT / "App/Integration/DeckControlViewport.swift")
    suite = "MacSessionGestures.swift" if mac_session else "Gestures.swift"
    return ui_project(folder, files, Path(__file__).with_name(suite).resolve())


def ui_project(folder, files, suite, name="Control"):
    """Build a disposable XCUITest host for a specific simulator suite."""
    items = {}

    def add(kind, **fields):
        key = f"{len(items) + 1:024X}"
        items[key] = dict(isa=kind, **fields)
        return key

    def config(**settings):
        row = add("XCBuildConfiguration", name="Debug", buildSettings=settings)
        return add("XCConfigurationList", buildConfigurations=[row], defaultConfigurationName="Debug",
                   defaultConfigurationIsVisible="0")

    products = add("PBXGroup", children=[], name="Products", sourceTree="<group>")
    group = add("PBXGroup", children=[products], sourceTree="<group>")

    def target(name, sources, host=None):
        ref = add("PBXFileReference", path=name + (".xctest" if host else ".app"), sourceTree="BUILT_PRODUCTS_DIR",
                  explicitFileType="wrapper.cfbundle" if host else "wrapper.application")
        items[products]["children"].append(ref)
        build = []
        for path in sources:
            file = add("PBXFileReference", path=str(path), sourceTree="<absolute>", lastKnownFileType="sourcecode.swift")
            items[group]["children"].append(file)
            build.append(add("PBXBuildFile", fileRef=file))
        source = add("PBXSourcesBuildPhase", files=build, buildActionMask=2147483647, runOnlyForDeploymentPostprocessing="0")
        settings = dict(PRODUCT_BUNDLE_IDENTIFIER="local.gladios." + name.lower(), PRODUCT_NAME=name, SWIFT_VERSION="5.0",
                        GENERATE_INFOPLIST_FILE="YES", TARGETED_DEVICE_FAMILY="1,2", CURRENT_PROJECT_VERSION="1",
                        MARKETING_VERSION="1.0", CODE_SIGN_IDENTITY="-")
        if host:
            settings.update(TEST_TARGET_NAME=items[host]["name"], SKIP_INSTALL="YES", ENABLE_TESTING_SEARCH_PATHS="YES")
        else:
            settings.update(SWIFT_ACTIVE_COMPILATION_CONDITIONS="IDECK_MAC_LAB",
                            SWIFT_OBJC_BRIDGING_HEADER=str(ROOT / "Runtime/MacLab/DeckInput.h"),
                            INFOPLIST_KEY_UILaunchScreen_Generation="YES",
                            INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES")
        return add("PBXNativeTarget", buildConfigurationList=config(**settings), name=name, productName=name,
                   productType="com.apple.product-type." + ("bundle.ui-testing" if host else "application"),
                   buildPhases=[source], dependencies=[add("PBXTargetDependency", target=host)] if host else [],
                   buildRules=[], productReference=ref)

    host = target(name + "Probe", files)
    tests = target(name + "Tests", [suite], host)
    settings = config(SDKROOT="iphonesimulator", SUPPORTED_PLATFORMS="iphonesimulator",
                      IPHONEOS_DEPLOYMENT_TARGET="18.0", CLANG_ENABLE_MODULES="YES", CLANG_ENABLE_OBJC_ARC="YES",
                      ONLY_ACTIVE_ARCH="YES", COMPILER_INDEX_STORE_ENABLE="NO")
    root = add("PBXProject", buildConfigurationList=settings, compatibilityVersion="Xcode 14.0", developmentRegion="en",
               knownRegions=["en", "Base"], mainGroup=group, targets=[host, tests], projectDirPath="", projectRoot="",
               attributes={"TargetAttributes": {tests: {"TestTargetID": host}}})
    project = folder / (name + "Probe.xcodeproj")
    project.mkdir()
    (project / "project.pbxproj").write_bytes(plistlib.dumps(dict(archiveVersion="1", classes={}, objectVersion="56",
                                                               objects=items, rootObject=root)))
    return project


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, required=True)
    parser.add_argument("--device", required=True, help="Booted iOS simulator only")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--mac-preview", type=Path, help="Test the integrated Mac overlay in an offline --mac-session preview")
    args = parser.parse_args()
    devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "booted", "-j"]))["devices"]
    if not any(d["udid"] == args.device and d["state"] == "Booted" for rows in devices.values() for d in rows):
        parser.error("Use a booted iOS simulator")
    with tempfile.TemporaryDirectory() as temp:
        directory = (args.out or Path(temp)).resolve()
        if args.out:
            directory.mkdir(mode=0o700)
        if args.mac_preview:
            info = plistlib.loads((args.mac_preview / "Info.plist").read_bytes())
            if info["CFBundleIdentifier"] != "local.ideck.preview":
                parser.error("Expected the offline simulator preview")
            subprocess.run(["xcrun", "simctl", "install", args.device, args.mac_preview], check=True)
        path = project(directory, args.engine.resolve() / "app/Madeira", mac_session=bool(args.mac_preview))
        # Both suites relaunch for each input scenario, including all touch profiles on both adapters.
        subprocess.run(["xcodebuild", "-quiet", "-project", path, "-scheme", "ControlProbe",
                        "-destination", "platform=iOS Simulator,id=" + args.device, "-derivedDataPath", directory / "Build",
                        "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never", "test"],
                       check=True, timeout=900)
