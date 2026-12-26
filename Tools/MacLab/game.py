"""Read and fingerprint one installed Steam game. No client or user data."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/Diagnostics"))
import mac_game

GAME = "Cyberpunk 2077"
APP = "Cyberpunk2077.app"
ORIGINAL = Path(APP) / "Contents/MacOS/Cyberpunk2077"
FRAMEWORKS = Path(APP) / "Contents/Frameworks"
LIBRARIES = frozenset((
    "libBink2MacArm64.dylib", "libREDGalaxy64.dylib",
    "libGameServicesSteam.dylib", "libsteam_api.dylib",
))
SECTIONS = (APP, "engine", "r6", "archive")
DEFAULT = Path.home() / "Library/Application Support/Steam/steamapps/common" / GAME


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(4 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def check_game(folder: Path) -> None:
    app = folder / APP
    for path in (folder, app, app / "Contents", folder / FRAMEWORKS, folder / ORIGINAL):
        if path.is_symlink() or not path.resolve().is_relative_to(folder.resolve()):
            raise ValueError("游戏目录含外部链接。")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleIdentifier") != "com.cdprojektred.cyberpunk.steam"
            or info.get("CFBundleExecutable") != ORIGINAL.name
            or info.get("CFBundleVersion") != "5832355"):
        raise ValueError("此测试仅适用于已验证的 Mac Steam 版 2.5.1 (5832355)。")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    report = mac_game.inspect(app)
    if not report["armMac"]:
        raise ValueError("主程序必须是 Apple 芯片版 macOS 程序。")
    libraries = {item.name for item in (folder / FRAMEWORKS).iterdir()}
    if libraries != LIBRARIES:
        raise ValueError("游戏动态库清单不匹配，请在 Steam 中检查安装。")
    sdk = Path(mac_game.xcode("--sdk", "iphoneos", "--show-sdk-path")) / "System/Library/Frameworks"
    for name in sorted(libraries):
        if not mac_game.image(folder / FRAMEWORKS / name, sdk, "DYLIB")["armMac"]:
            raise ValueError("缺少 ARM64 动态库 " + name)


def enumerate_files(folder: Path) -> dict[str, int]:
    sizes = {}
    for section in SECTIONS:
        root = folder / section
        if root.is_symlink() or not root.is_dir():
            raise ValueError("目录缺失或为链接 " + section)
        for path in sorted(root.rglob("*")):
            if path.is_symlink():
                raise ValueError("游戏中发现符号链接，已停止传输。")
            if path.is_dir():
                continue
            if not path.is_file():
                raise ValueError("游戏中发现特殊文件。")
            name = path.relative_to(folder).as_posix()
            if any(ord(c) < 32 for c in name):
                raise ValueError("文件名包含控制字符。")
            sizes[name] = path.stat().st_size
    return sizes


def manifest(folder: Path) -> dict:
    sizes = enumerate_files(folder)
    check_game(folder)
    for required in (ORIGINAL.as_posix(), "archive/Mac/content/basegame_2_mainmenu.archive"):
        if not sizes.get(required):
            raise ValueError("缺少文件 " + required)
    print(f"核验本地安装，共 {len(sizes)} 个文件，{sum(sizes.values()) / 1e9:.2f} GB。", flush=True)
    result = {}
    for name, size in sizes.items():
        path = folder / name
        before = path.stat()
        digest = sha256(path)
        after = path.stat()
        if size != before.st_size or before.st_size != after.st_size or before.st_mtime_ns != after.st_mtime_ns:
            raise ValueError("生成摘要期间游戏文件发生变化。")
        result[name] = {"size": size, "sha256": digest}
    if enumerate_files(folder) != sizes:
        raise ValueError("生成摘要期间安装清单发生变化。")
    check_game(folder)
    return result


def write_manifest(folder: Path, dest: Path) -> None:
    result = manifest(folder)
    temp = dest.with_suffix(".tmp")
    temp.write_text(json.dumps(result, sort_keys=True, ensure_ascii=False), encoding="utf-8")
    os.replace(temp, dest)
