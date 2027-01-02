"""Create an isolated Xcode debug target. No guest executable goes into the app."""
from __future__ import annotations

import json
from pathlib import Path
import plistlib
import subprocess

import controls
from prepare import LAB

NAME = "IDeckMacLab"
ENTITLEMENTS = tuple("com.apple.developer.kernel." + key for key in (
    "increased-memory-limit", "extended-virtual-addressing", "increased-debugging-memory-limit",
))
TYPES = {".m": "sourcecode.c.objc", ".c": "sourcecode.c.c", ".cpp": "sourcecode.cpp.cpp",
         ".S": "sourcecode.asm", ".swift": "sourcecode.swift", ".dylib": "compiled.mach-o.dylib", "": "folder"}


def display_name(bundle: str) -> str:
    return "GLaDiOS BG3" if ".ideck.maclab-bg3-" in bundle else "GLaDiOS Lab"


def standard_memory(guest: Path, bundle: str) -> bool:
    index = guest / "BG3.json"
    if not index.is_file():
        return False
    if ".ideck.maclab-bg3-" not in bundle:
        raise ValueError("博德之门测试必须使用单独的测试标识。")
    return json.loads(index.read_bytes()).get("standard") is True


def generate(out: Path, source: Path, adapters: Path, bundle: str, team: str) -> Path:
    """Use standard Xcode copy/sign phases. No plug-ins, tunnel or script phases."""
    project = out / (NAME + ".xcodeproj")
    project.mkdir(parents=True, exist_ok=True)
    objects = {}

    def add(isa, **fields):
        key = f"{len(objects) + 1:024X}"
        objects[key] = dict(isa=isa, **fields)
        return key

    def config(settings):
        item = add("XCBuildConfiguration", name="Debug", buildSettings=settings)
        return add("XCConfigurationList", buildConfigurations=[item], defaultConfigurationName="Debug",
                   defaultConfigurationIsVisible="0")

    product = add("PBXFileReference", path=NAME + ".app", sourceTree="BUILT_PRODUCTS_DIR",
                  explicitFileType="wrapper.application")
    products = add("PBXGroup", children=[product], name="Products", sourceTree="<group>")
    items = [products]

    def phase(kind, files, **fields):
        entries = []
        for file in files:
            ref = add("PBXFileReference", path=str(file), sourceTree="<absolute>",
                      lastKnownFileType=TYPES[file.suffix])
            items.append(ref)
            attrs = {"settings": {"ATTRIBUTES": ["CodeSignOnCopy"]}} if file.suffix == ".dylib" else {}
            entries.append(add("PBXBuildFile", fileRef=ref, **attrs))
        return add(kind, buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0",
                   files=entries, **fields)

    runtime = source / "runtime"
    files = sorted(file for file in runtime.iterdir() if file.suffix in (".c", ".m", ".S", ".cpp"))
    bg3 = (adapters / "Guest/BG3.json").is_file()
    files.append(LAB / "DeckLab.m")
    files.extend(controls.swift_files(out))
    if bg3:
        files.append(LAB / "DeckPacks.m")
    phases = [
        phase("PBXSourcesBuildPhase", files),
        phase("PBXResourcesBuildPhase", [adapters / "Guest"]),
        phase("PBXCopyFilesBuildPhase", sorted((adapters / "Frameworks").glob("*.dylib")),
              dstPath="", dstSubfolderSpec="10", name="Embed Frameworks"),
    ]
    settings = dict(PRODUCT_BUNDLE_IDENTIFIER=bundle, PRODUCT_NAME=NAME, TARGETED_DEVICE_FAMILY="1,2",
                    GENERATE_INFOPLIST_FILE="YES", INFOPLIST_KEY_UILaunchScreen_Generation="YES",
                    INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES",
                    INFOPLIST_KEY_CFBundleDisplayName=display_name(bundle),
                    INFOPLIST_KEY_NSMotionUsageDescription="GLaDiOS 使用设备运动控制赛车方向盘。GLaDiOS uses device motion for steering.",
                    INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone=(
                        "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight"),
                    INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad=(
                        "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight "
                        "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown"),
                    MARKETING_VERSION="1.0", CURRENT_PROJECT_VERSION="1",
                    ENABLE_DEBUG_DYLIB="NO", DEBUG_INFORMATION_FORMAT="dwarf",
                    SWIFT_VERSION="5.0", SWIFT_OPTIMIZATION_LEVEL="-O", SWIFT_ACTIVE_COMPILATION_CONDITIONS="IDECK_MAC_LAB",
                    SWIFT_OBJC_BRIDGING_HEADER=str(LAB / "DeckInput.h"),
                    LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"],
                    HEADER_SEARCH_PATHS=[f'"{p}"' for p in (runtime, source / "translation/Metal", LAB)],
                    GCC_PREPROCESSOR_DEFINITIONS=["TOLKARA_INTEGRATED_AUTH=0", f"DECK_BG3={int(bg3)}"],
                    OTHER_LDFLAGS=["-framework", "UIKit", "-framework", "Metal",
                                   "-framework", "GameController", "-framework", "Security", "-lz"])
    if team:
        rights = () if standard_memory(adapters / "Guest", bundle) else ENTITLEMENTS
        (out / "Lab.entitlements").write_bytes(plistlib.dumps(dict.fromkeys(rights, True)))
        settings.update(CODE_SIGN_STYLE="Automatic", CODE_SIGN_IDENTITY="Apple Development",
                        DEVELOPMENT_TEAM=team, CODE_SIGN_ENTITLEMENTS="Lab.entitlements")
    else:
        settings["CODE_SIGNING_ALLOWED"] = "NO"
    target = add("PBXNativeTarget", buildConfigurationList=config(settings), name=NAME, buildPhases=phases,
                 buildRules=[], dependencies=[], productName=NAME, productReference=product,
                 productType="com.apple.product-type.application")
    group = add("PBXGroup", children=items, sourceTree="<group>")
    base = dict(SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="18.0", CLANG_ENABLE_OBJC_ARC="YES",
                CLANG_ENABLE_MODULES="YES", GCC_OPTIMIZATION_LEVEL="2", GCC_C_LANGUAGE_STANDARD="gnu11",
                CLANG_CXX_LANGUAGE_STANDARD="gnu++17", ONLY_ACTIVE_ARCH="YES")
    root = add("PBXProject", buildConfigurationList=config(base), compatibilityVersion="Xcode 14.0",
               developmentRegion="en", knownRegions=["en", "Base"], mainGroup=group,
               productRefGroup=products, projectDirPath="", projectRoot="", targets=[target],
               attributes={"TargetAttributes": {target: {"ProvisioningStyle": "Automatic"}}})
    data = dict(archiveVersion="1", classes={}, objectVersion="56", objects=objects, rootObject=root)
    (project / "project.pbxproj").write_bytes(plistlib.dumps(data))
    return project


def product(folder: Path, simulator: bool) -> Path:
    sdk = "iphonesimulator" if simulator else "iphoneos"
    return folder / f"Derived/Build/Products/Debug-{sdk}/{NAME}.app"


def build(folder: Path, source: Path, adapters: Path, bundle: str, team: str, udid: str) -> Path:
    simulator = not team
    controls.prepare(folder, adapters / "Guest")
    project = generate(folder, source, adapters, bundle, team)
    args = ["xcodebuild", "-quiet", "-project", str(project), "-scheme", NAME, "-configuration", "Debug",
            "-derivedDataPath", str(folder / "Derived")]
    if simulator:
        args += ["-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator", "ARCHS=arm64"]
    else:
        args += ["-destination", "platform=iOS,id=" + udid,
                 "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration"]
    with (folder / "xcodebuild.log").open("wb") as log:
        result = subprocess.run(args + ["build"], stdout=log, stderr=log, timeout=1200)
    if result.returncode:
        raise RuntimeError("Xcode 编译失败，详见构建目录的 xcodebuild.log。")
    app = product(folder, simulator)
    if plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"] != bundle:
        raise ValueError("应用标识与测试目标不一致。")
    if not simulator:
        verify_signature(app, team, bundle)
    return app


def verify_signature(app: Path, team: str, bundle: str) -> None:
    subprocess.run(["codesign", "--verify", "--strict", "--deep", str(app)], check=True)
    data = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(app)], stderr=subprocess.DEVNULL)
    ent = plistlib.loads(data)
    rights = () if standard_memory(app / "Guest", bundle) else ENTITLEMENTS
    if (ent.get("com.apple.developer.team-identifier") != team
            or not ent.get("application-identifier", "").endswith("." + bundle)
            or not all(ent.get(key) is True for key in (*rights, "get-task-allow"))):
        raise ValueError("调试签名或内存权限未获批准。")
