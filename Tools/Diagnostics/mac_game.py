#!/usr/bin/env python3
"""Read the Mac game's load commands with Xcode. Never open the app or load its libraries."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess


def xcode(*args):
    return subprocess.run(["/usr/bin/xcrun", *args], check=True, capture_output=True,
                          text=True, errors="replace", timeout=45).stdout.strip()


def executable(bundle):
    root = bundle.resolve(strict=True)
    folder = root / "Contents"
    info = folder / "Info.plist"
    if root.suffix.lower() != ".app" or info.resolve() != info or not info.is_file() or info.stat().st_size > 1 << 20:
        raise ValueError("请指定完整的 Mac .app。")
    data = plistlib.loads(info.read_bytes())
    name = data.get("CFBundleExecutable") if isinstance(data, dict) else None
    if not isinstance(name, str) or not name or re.search(r"[/\\:\x00-\x1f]", name) or name in (".", ".."):
        raise ValueError("无效的 Mac 可执行文件名。")
    path = folder / "MacOS" / name
    if path.resolve() != path or not path.is_file():
        raise ValueError("未找到应用包内的主程序。")
    return path


def load_commands(path, arch, kind):
    text = xcode("otool", "-arch", arch, "-hv", "-l", str(path))
    header = re.search(r"^MH_MAGIC(?:_64)?\s+\S+\s+\S+\s+\S+\s+(\w+)\b", text, re.M)
    if not header or header[1] != kind:
        raise ValueError("Mach-O 文件类型与用途不符。")
    platforms, links = [], []
    for command in re.split(r"^Load command \d+$", text, flags=re.M)[1:]:
        kind = re.search(r"^\s*cmd (\w+)", command, re.M)
        if not kind:
            continue
        kind = kind[1]
        if kind == "LC_BUILD_VERSION":
            target = re.search(r"\bplatform\s+(\w+)\s+minos\s+([\d.]+)", command)
            if target:
                name = {"1": "macOS", "2": "iOS", "6": "Mac Catalyst", "7": "iOS Simulator",
                        "MACOS": "macOS", "IOS": "iOS", "MACCATALYST": "Mac Catalyst", "IOSSIMULATOR": "iOS Simulator"}
                platforms.append({"platform": name.get(target[1], target[1]), "minimum": target[2]})
        elif kind == "LC_VERSION_MIN_MACOSX":
            version = re.search(r"\bversion\s+([\d.]+)", command)
            if version:
                platforms.append({"platform": "macOS", "minimum": version[1]})
        elif kind in {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"}:
            name = re.search(r"^\s*name (.+) \(offset \d+\)$", command, re.M)
            if name:
                links.append((name[1], kind == "LC_LOAD_WEAK_DYLIB"))
    if not platforms:
        raise ValueError("无法确认 Mach-O 目标平台，请检查游戏是否下载完整。")
    return platforms, links


def image(program, sdk, kind):
    arches = xcode("lipo", "-archs", str(program)).split()
    if not arches:
        raise ValueError("无法确定主程序架构。")
    arch = "arm64" if "arm64" in arches else arches[0]
    platforms, links = load_commands(program, arch, kind)
    missing, optional, local = set(), set(), set()
    for path, weak in links:
        framework = re.fullmatch(r"/System/Library/Frameworks/([^/]+)\.framework/(?:Versions/[^/]+/)?\1", path)
        if framework:
            name = framework[1]
            if not (sdk / (name + ".framework") / (name + ".tbd")).is_file():
                (optional if weak else missing).add(name)
        elif not path.startswith(("/System/", "/usr/lib/")):
            # Report basenames only. Do not follow arbitrary paths from a binary.
            local.add(Path(path).name)
    return dict(architectures=arches, inspected=arch, targets=platforms,
                armMac=arch == "arm64" and any(p["platform"] == "macOS" for p in platforms),
                missingFrameworks=sorted(missing), weakMissingFrameworks=sorted(optional - missing),
                nonSystemLibraries=sorted(local))


def inspect(bundle):
    program = executable(bundle)
    sdk = Path(xcode("--sdk", "iphoneos", "--show-sdk-path")) / "System/Library/Frameworks"
    report = image(program, sdk, "EXECUTE")
    report["iPhoneSDK"] = xcode("--sdk", "iphoneos", "--show-sdk-version")
    # Check the conventional Frameworks directory only. Avoid resolving
    # arbitrary rpaths or walking a large game directory recursively.
    frameworks = program.parent.parent / "Frameworks"
    embedded = {}
    for name in report["nonSystemLibraries"][:32]:
        if not name or name in (".", ".."):
            continue
        path = frameworks / name if name.endswith(".dylib") else frameworks / (name + ".framework") / name
        try:
            if path.is_file() and path.resolve().is_relative_to(program.parent.parent):
                embedded[name] = image(path, sdk, "DYLIB")
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
            embedded[name] = {"unverified": True}
    report["embedded"] = embedded
    return report


def main():
    parser = argparse.ArgumentParser(description="只读检查 Mac 游戏的架构、目标平台和直接依赖。")
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        report = inspect(args.app)
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        parser.error(str(error) if type(error) is ValueError else "检查失败。请确认游戏已完整安装且本机已选择 Xcode。")
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
