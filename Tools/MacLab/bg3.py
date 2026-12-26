"""Steam Mac BG3 profile for the separate debug app. No Steam client launch."""
from __future__ import annotations

from contextlib import ExitStack
import ctypes
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import time

import game
import packs

GAME = "Baldurs Gate 3"
APP = "Baldur's Gate 3.app"
DEFAULT = game.DEFAULT.parent / GAME
ORIGINAL = APP + "/Contents/MacOS/Baldur's Gate 3"
FRAMEWORKS = APP + "/Contents/Frameworks/"
BUILD = "27290467"
VERSION = "4.1.1.7854485"
APPLICATION = "com.larian.bg3"
DEVELOPER = "VMNEFGE8SY"
# The English Steam language depot supplies a 574-byte preference separately
# from Larian's signed app. Only this exact data file is known for this build.
LANGUAGE = "Data/Localization/language.lsx"
LANGUAGE_SHA256 = "167a0e6d22b022cd782e11c0596867cdb2979a054cfa2b2517daae7e1dd3035f"
INDEX = "BG3.json"
DYLIBS = {"discord_game_sdk.dylib", "libBink2Mac.dylib", "libOsiris.dylib", "libsteam_api.dylib"}
BUNDLED = {"HttpClient", "PlayFabCore_macOS", "PlayFabPartyMac", "PlayFabServices_macOS"}
CHUNK_THRESHOLD = 2 << 30


def clone_app(app: Path, dest: Path) -> None:
    """APFS copy-on-write only. Never fall back to duplicating 156 GB."""
    clone = ctypes.CDLL(None, use_errno=True).clonefile
    clone.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
    clone.restype = ctypes.c_int
    if clone(os.fsencode(app), os.fsencode(dest), 1):  # CLONE_NOFOLLOW
        error = ctypes.get_errno()
        raise OSError(error, "请将游戏和临时目录放在同一 APFS 卷上。" + os.strerror(error))


def verify_signature(app: Path, steam: str) -> None:
    requirement = (f'anchor apple generic and identifier "{APPLICATION}" '
                   f'and certificate leaf[subject.OU] = "{DEVELOPER}"')
    command = ["codesign", "--verify", "--deep", "--strict", "--all-architectures", "-R=" + requirement]
    contents = app / "Contents"
    preference = contents / LANGUAGE
    seal = plistlib.loads((contents / "_CodeSignature/CodeResources").read_bytes())
    if not preference.exists() or LANGUAGE in seal["files2"]:
        subprocess.run([*command, str(app)], check=True)
        return
    if (not re.search(r'"1419661"\s*\{\s*"manifest"\s*"4191530919188121973"', steam)
            or preference.is_symlink() or not preference.is_file() or preference.stat().st_size != 574
            or game.sha256(preference) != LANGUAGE_SHA256):
        raise ValueError("未识别的 Steam 语言配置，请核对游戏版本与语言包。")
    # Validate the original signed payload independently of the Steam setting.
    # Never write to the installation. No other files may be added or changed.
    temp = Path(tempfile.gettempdir())
    if temp.stat().st_dev != app.stat().st_dev:
        temp = app.parent.parent
    with tempfile.TemporaryDirectory(dir=temp) as folder:
        root = Path(folder).resolve()
        snapshot = root / APP
        clone_app(app, snapshot)
        extra = snapshot / "Contents" / LANGUAGE
        if (extra.resolve() != extra or not extra.is_file() or extra.stat().st_nlink != 1
                or game.sha256(extra) != LANGUAGE_SHA256):
            raise ValueError("语言文件在校验时发生变化。")
        extra.rename(root / "language.lsx")
        subprocess.run([*command, str(snapshot)], check=True)


def images() -> list[Path]:
    libs = Path(FRAMEWORKS)
    return [Path(ORIGINAL), *(libs / name for name in sorted(DYLIBS)),
            *(libs / (name + ".framework") / "Versions/A" / name for name in sorted(BUNDLED))]


def verify_install(folder: Path) -> None:
    manifest = folder.parent.parent / "appmanifest_1086940.acf"
    if folder.name != GAME or folder.parent.name != "common" or manifest.is_symlink():
        raise ValueError("请指定已安装完成的 Steam Mac 游戏目录。")
    fields = {}
    steam = manifest.read_text()
    for key, value in re.findall(r'^\s*"([^"]+)"\s+"([^"]*)"\s*$', steam, re.M):
        if key in {"appid", "StateFlags", "installdir", "buildid"} and key not in fields:
            fields[key] = value
    if fields != dict(appid="1086940", StateFlags="4", installdir=GAME, buildid=BUILD):
        raise ValueError(f"等待 Steam 完成《博德之门 3》Mac 构建 {BUILD} 的安装和校验。")
    app = folder / APP
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info.get("CFBundleExecutable") != Path(ORIGINAL).name or info.get("CFBundleIdentifier") != APPLICATION
            or info.get("CFBundleVersion") != VERSION or info.get("CFBundleShortVersionString") != VERSION):
        raise ValueError("游戏程序或版本与安装记录不一致。")
    print("正在核验 Larian 原版签名、嵌套框架及 Steam 语言文件。", flush=True)
    verify_signature(app, steam)
    sdk = Path(game.mac_game.xcode("--sdk", "iphoneos", "--show-sdk-path")) / "System/Library/Frameworks"
    libs = folder / FRAMEWORKS
    expected = DYLIBS | {item + ".framework" for item in BUNDLED}
    if {file.name for file in libs.iterdir()} != expected:
        raise ValueError("游戏随附的动态库或框架清单不符。")
    for image in images():
        binary = folder / image
        if not game.mac_game.image(binary, sdk, "EXECUTE" if image == Path(ORIGINAL) else "DYLIB")["armMac"]:
            raise ValueError("游戏缺少 macOS arm64 版本。" + binary.name)


def framework_link(folder: Path, name: str) -> str:
    if not name.startswith(FRAMEWORKS):
        raise ValueError("游戏目录中有非框架链接。")
    library, _, child = name[len(FRAMEWORKS):].partition("/")
    stem = library.removesuffix(".framework")
    if library != stem + ".framework" or stem not in BUNDLED:
        raise ValueError("未知的框架链接。")
    allowed = {"Versions/Current": "A", **{part: "Versions/Current/" + part
                                          for part in (stem, "Resources", "Headers", "Modules")}}
    item = folder / name
    dest = os.readlink(item)
    versions = folder / FRAMEWORKS / library / "Versions"
    active = versions / "Current"
    base = versions / "A"
    canonical = base if child == "Versions/Current" else base / child
    if (allowed.get(child) != dest or versions.is_symlink() or base.is_symlink()
            or not active.is_symlink() or os.readlink(active) != "A"
            or canonical.is_symlink() or not canonical.exists()):
        raise ValueError("游戏框架包含失效或指向外部的链接。")
    return dest


def inventory(folder: Path):
    app = folder / APP
    if folder.is_symlink() or app.is_symlink() or not app.is_dir():
        raise ValueError("需要未搬移的 Steam 原始安装。")
    sizes, links = {}, {}
    for path in sorted(app.rglob("*")):
        name = path.relative_to(folder).as_posix()
        if any(ord(c) < 32 for c in name):
            raise ValueError("游戏文件名包含控制字符。")
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            links[name] = framework_link(folder, name)
        elif stat.S_ISREG(info.st_mode):
            sizes[name] = info.st_size
        elif not stat.S_ISDIR(info.st_mode):
            raise ValueError("游戏中存在特殊文件。")
    return sizes, links


def write_manifest(folder: Path, destination: Path, standard: bool) -> None:
    sizes, links = inventory(folder)
    verify_install(folder)
    if not all(sizes.get(key) for key in (ORIGINAL, packs.DATA + "Game.pak", packs.DATA + "Gustav.pak")):
        raise ValueError("缺少程序或必需资源。")
    local, remote = {}, []
    print(f"正在校验 Mac 版《博德之门 3》，共 {sum(sizes.values()) / 1e9:.1f} GB。", flush=True)
    for name, size in sizes.items():
        path = folder / name
        before = path.stat()
        if size > CHUNK_THRESHOLD and packs.PACK.fullmatch(name):
            remote.append(packs.record(path, name))
        else:
            local[name] = dict(size=size, sha256=game.sha256(path))
        after = path.stat()
        if ((before.st_dev, before.st_ino, before.st_mtime_ns, before.st_size)
                != (after.st_dev, after.st_ino, after.st_mtime_ns, size) or after.st_size != size):
            raise ValueError("校验期间游戏文件有变化，请等待 Steam 完成更新。")
    if inventory(folder) != (sizes, links):
        raise ValueError("生成清单时游戏安装发生了变化。")
    verify_install(folder)
    index = destination.with_name(INDEX)
    index.write_text(json.dumps(dict(packs=remote, links=links, standard=standard), sort_keys=True))
    local[ORIGINAL]["index"] = game.sha256(index)
    destination.write_text(json.dumps(local, sort_keys=True, ensure_ascii=False), encoding="utf-8")
    size = sum(x["size"] for x in local.values())
    print(f"需传输 {size / 1e9:.2f} GB，另有 {len(remote)} 个大资源包在运行时通过 USB 按块校验。")


def check_source(folder: Path, app: Path, files: dict) -> dict:
    index = app / "Guest" / INDEX
    if files.get(ORIGINAL, {}).get("index") != game.sha256(index):
        raise ValueError("资源索引与本次程序清单不一致。")
    profile = json.loads(index.read_bytes())
    sizes = {key: record["size"] for key, record in files.items()}
    for entry in profile["packs"]:
        if entry["name"] in sizes or not packs.PACK.fullmatch(entry["name"]):
            raise ValueError("资源清单含重复或无效文件。")
        sizes[entry["name"]] = entry["size"]
    if inventory(folder) != (sizes, profile["links"]):
        raise ValueError("游戏文件或框架链接已变化，请重新构建。")
    verify_install(folder)
    return profile


def capacity(target) -> int:
    """Never use a stale capacity report left by a previous installation."""
    from phone import dc
    pid = target.launch()
    for _ in range(12):
        try:
            state = json.loads(target.read_file("Capacity.json"))
        except (dc.Problem, ValueError):
            state = None
        if isinstance(state, dict) and state.get("pid") == pid:
            if state.get("excluded") is not True:
                raise ValueError("未能排除测试目录的系统备份，停止复制。")
            free = state.get("free")
            if type(free) is not int or free < 0:
                raise ValueError("真机可用空间数据无效。")
            return free
        time.sleep(0.5)
    raise ValueError("未收到本次启动的真机存储报告，请确认测试应用已更新并能正常启动。")


def copy(target, folder: Path, app: Path, files: dict) -> None:
    check_source(folder, app, files)
    if sum(row["size"] for row in files.values()) + (10 << 30) > capacity(target):
        raise ValueError("需要为系统和按需读取的资源多留至少 10 GiB 可用空间。")
    with tempfile.TemporaryDirectory() as temp:
        staging = Path(temp)
        for name, record in files.items():
            path = staging / name
            path.parent.mkdir(exist_ok=True, parents=True)
            with os.fdopen(packs.open_local(folder, name), "rb") as source, path.open("xb") as dest:
                shutil.copyfileobj(source, dest, 4 << 20)
            if game.sha256(path) != record["sha256"]:
                raise ValueError("复制时原游戏有变化。")
        print("正在通过 USB 传输本地文件。", flush=True)
        target.upload(staging / APP, GAME + "/" + APP, timeout=7200)
    target.verify(files)


def play(target, folder: Path, app: Path, files: dict, build: Path, diagnostic: bool, *, launcher=False) -> None:
    from phone import manifest_digest
    profile = check_source(folder, app, files)
    with ExitStack() as stack:
        if profile["packs"]:
            packs.require_usb()
            reader = stack.enter_context(packs.Reader(folder, profile["packs"]))
        pid = target.play(app, build / "upstream", build / "debugger.log", diagnostic, direct_bg3=not launcher)
        if profile["packs"]:
            packs.serve(reader, target, pid, manifest_digest(files))
