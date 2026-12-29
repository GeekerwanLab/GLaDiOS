#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Test file filtering on one booted iOS simulator with the offline preview."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

from controller import APP_ID, sim, verify


def project(out, language):
    # simulator.py compiles every .swift under Tests/Simulator into the preview.
    # Only the standalone UI test target should link XCTest.
    source = "FileFilterTests.swift"
    template = Path(__file__).with_name(source + ".in").read_text()
    (out / source).write_text(template.replace("@LANGUAGE@", language))
    objects = {}

    def add(kind, **fields):
        key = f"{len(objects) + 1:024X}"
        objects[key] = dict(isa=kind, **fields)
        return key

    def config(**settings):
        debug = add("XCBuildConfiguration", name="Debug", buildSettings=settings)
        return add("XCConfigurationList", buildConfigurations=[debug], defaultConfigurationName="Debug")

    name = "FileFilterTests"
    file = add("PBXFileReference", path=source, sourceTree="<group>", lastKnownFileType="sourcecode.swift")
    product = add("PBXFileReference", path=name + ".xctest", sourceTree="BUILT_PRODUCTS_DIR",
                  explicitFileType="wrapper.cfbundle")
    group = add("PBXGroup", children=[file, product], sourceTree="<group>")
    sources = add("PBXSourcesBuildPhase", files=[add("PBXBuildFile", fileRef=file)])
    settings = config(PRODUCT_BUNDLE_IDENTIFIER="local.gladios.filefiltertests", PRODUCT_NAME=name,
                      SWIFT_VERSION="5.0", GENERATE_INFOPLIST_FILE="YES", ENABLE_TESTING_SEARCH_PATHS="YES",
                      SKIP_INSTALL="YES", CODE_SIGN_IDENTITY="-")
    target = add("PBXNativeTarget", name=name, productName=name, buildConfigurationList=settings,
                 productType="com.apple.product-type.bundle.ui-testing", productReference=product,
                 buildPhases=[sources], buildRules=[], dependencies=[])
    root = add("PBXProject", mainGroup=group, targets=[target], compatibilityVersion="Xcode 14.0",
               projectDirPath="", projectRoot="", developmentRegion="en", knownRegions=["en", "Base"],
               buildConfigurationList=config(SDKROOT="iphonesimulator", SUPPORTED_PLATFORMS="iphonesimulator",
                                             IPHONEOS_DEPLOYMENT_TARGET="18.0", CLANG_ENABLE_MODULES="YES",
                                             ONLY_ACTIVE_ARCH="YES", COMPILER_INDEX_STORE_ENABLE="NO"))
    path = out / (name + ".xcodeproj")
    path.mkdir()
    (path / "project.pbxproj").write_bytes(plistlib.dumps(dict(archiveVersion="1", classes={}, objectVersion="56",
                                                              objects=objects, rootObject=root)))
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--language", choices=("zh-Hans", "en"), default="zh-Hans",
                        help="Preview language. Use en only with a preview that includes English.")
    args = parser.parse_args()
    info = plistlib.loads((args.app / "Info.plist").read_bytes())
    verify(info["CFBundleIdentifier"] == APP_ID and info["CFBundleExecutable"] == "GLaDiOSPreview"
           and info["CFBundleSupportedPlatforms"] == ["iPhoneSimulator"], "Offline simulator preview only")
    languages = info.get("CFBundleLocalizations", [info.get("CFBundleDevelopmentRegion")])
    if args.language not in languages:
        parser.error(f"Preview does not support --language {args.language}. Choose a matching preview or language.")
    devices = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    verify(any(d["udid"] == args.device for group in devices.values() for d in group), "Booted simulator only")
    sim("install", args.device, args.app)
    data = Path(sim("get_app_container", args.device, APP_ID, "data")).resolve(strict=True)
    root = data / "Documents/Preview"
    verify(args.device in data.parts and root.resolve() == root, "Unexpected preview container")
    with tempfile.TemporaryDirectory() as temp, ExitStack() as cleanup:
        out = Path(temp).resolve()
        path = project(out, args.language)
        if not root.exists():
            root.mkdir()
            cleanup.callback(root.rmdir)
        verify(not any(root.iterdir()), "Use a simulator with an empty preview folder")
        folder = root / "AAA_Directory"
        folder.mkdir()
        cleanup.callback(folder.rmdir)
        # Keep 4,097 entries, including enough folders for a return well off screen.
        long_folder = root / ("Mod1205-" + "测" * 80 + "-zzz999")
        for i in range(1001, 1513):
            mod = long_folder if i == 1205 else root / f"Mod{i}-模组"
            mod.mkdir()
            cleanup.callback(mod.rmdir)
        for file in [folder / "NestedOnly.dat", long_folder / "Nested.dat", root / "ZZ_Needle42.dat",
                     *(root / f"Item{i:05}.dat" for i in range(4095 - 512))]:
            file.touch(exist_ok=False)
            cleanup.callback(file.unlink)
        # Keep these in the existing 4,097 entries and make the metadata
        # unambiguous even on a filesystem with coarse timestamps.
        (root / "Item00011.dat").write_bytes(b"large")
        (root / "Item00012.dat").write_bytes(b"s")
        later = (root / "Item00012.dat").stat().st_mtime + 60
        os.utime(root / "Item00013.dat", (later, later))
        subprocess.run(["xcodebuild", "-project", path, "-scheme", path.stem, "-jobs", "1",
                        "-destination", "platform=iOS Simulator,id=" + args.device, "-derivedDataPath", out / "Build",
                        "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never", "test"],
                       check=True, timeout=360)


if __name__ == "__main__":
    main()
