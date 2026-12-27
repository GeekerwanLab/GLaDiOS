# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Start one read-only MacLab SDK session over an already-paired USB cable."""
from __future__ import annotations

import argparse
import asyncio
from contextlib import asynccontextmanager, suppress
import hashlib
import logging
import os
from pathlib import Path
import platform
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time

from steam_usb_host import GAMES, PLAN, Session, USBError, handshake, require, sdk_library, ticket

ROOT = Path(__file__).resolve().parents[2]
APPS = "Documents/wine/drive_c/Program Files (x86)/Steam/steamapps"
CACHE = "Library/Caches"
REQUEST = "GLaDiOS-Mac-USB.plan"
LOCK = "GLaDiOS-Mac-USB.lock"
SUPPORT = "Library/Application Support"


def desktop_idle():
    result = subprocess.run(["ps", "-ax", "-o", "uid=,comm="], check=True, text=True, capture_output=True)
    names = [row.strip().split(None, 1) for row in result.stdout.splitlines()]
    programs = [row[1] for row in names if len(row) == 2 and row[0] == str(os.getuid())]
    require(sum(x.endswith("/steam_osx") for x in programs) == 1, "请先打开本机官方 Steam 客户端。")
    require(not any("/steamapps/common/" in x.lower() and "common/steamworks shared/" not in x.lower()
                    for x in programs), "电脑已有游戏进程，请结束后再测试。")


def target(build, device_id=None):
    sys.path.insert(0, str(ROOT / "Tools/Deploy/gladios-deploy/scripts"))
    import device_check as dc
    devices = [d for d in dc.connected() if d.transport == "wired" and d.paired
               and (not device_id or d.udid == device_id)]
    require(len(devices) == 1, "请用 --device 指定唯一的已信任 USB 设备。")
    device = devices[0]
    snapshot = dc.inspect_device(device, "auto", usb=True)
    require(len(snapshot.apps) == 1, "无法唯一确定 GLaDiOS 安装。")
    app = snapshot.apps[0]
    require(app.name in dc.DISPLAY_NAMES and app.profile_validated and app.build == build,
            "请检查安装的本机 USB 测试构建和签名。")
    return device.udid, app.bundle


@asynccontextmanager
async def connection(device, bundle):
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.house_arrest import HouseArrestService
    async with await create_using_usbmux(serial=device, connection_type="USB", autopair=False) as connection:
        require(connection.paired, "USB 配对不可用。")
        async with await HouseArrestService.create(connection, bundle, documents_only=False) as app:
            yield app


@asynccontextmanager
async def container(device, bundle):
    """Serialize publication and cleanup with the app's one-shot reader.

    Keep the empty lock file so two peers cannot lock different inodes.
    Closing the handle or losing the AFC connection releases the lock.
    Never hold it while waiting for the user or the desktop client.
    """
    from pymobiledevice3.services.afc import AFC_LOCK_EX
    async with connection(device, bundle) as files:
        path = CACHE + "/" + LOCK
        if LOCK in await files.listdir(CACHE):
            info = await files.stat(path)
            require(info["st_ifmt"] == "S_IFREG" and int(info["st_size"]) == 0, "USB 请求锁无效。")
        handle = await files.fopen(path, "a")
        try:
            await files.lock(handle, AFC_LOCK_EX)
            yield files
        finally:
            with suppress(Exception):
                await files.fclose(handle)


async def read_file(app, path, cap=2 << 20):
    info = await app.stat(path)
    require(info["st_ifmt"] == "S_IFREG" and 0 < int(info["st_size"]) <= cap, "游戏 SDK 或安装清单格式不符。")
    data = await app.get_file_contents(path)
    require(len(data) == int(info["st_size"]), "USB 数据读取中断。")
    return data


def manifest(data, app_id):
    fields = {}
    for field in ("appid", "buildid", "StateFlags", "iDeckPlatform", "installdir", "LastOwner"):
        values = re.findall(r'(?m)^\s*"' + field + r'"\s*"([^"\r\n]+)"\s*$', data.decode())
        require(len(values) == 1, "安装清单缺少必要记录。")
        fields[field] = values[0]
    build, _ = GAMES[app_id]
    require((fields["appid"], fields["buildid"], fields["StateFlags"], fields["iDeckPlatform"]) ==
            (str(app_id), str(build), "4", "macos"), "游戏版本、平台或安装状态不匹配。")
    directory = fields["installdir"]
    require(safe_leaf(directory) and re.fullmatch(r"[0-9]{17}", fields["LastOwner"]),
            "安装目录或所有者记录无效。")
    return directory, int(fields["LastOwner"])


def safe_leaf(name):
    return name and not name.startswith((".", "~")) and not re.search(r"[/\\:\x00-\x1f]", name)


async def stage(app, app_id, private):
    require("bcd-session-open.json" not in await app.listdir(SUPPORT) and
            not await app.listdir(APPS + "/downloading"), "请先结束游戏和下载。")
    acf = APPS + f"/appmanifest_{app_id}.acf"
    install, owner = manifest(await read_file(app, acf), app_id)
    folder = APPS + "/common/" + install
    names = [s for s in await app.listdir(folder) if safe_leaf(s) and s.lower().endswith(".app")]
    require(len(names) == 1, "不能唯一确定 Mac 游戏入口。")
    base = folder + "/" + names[0] + "/Contents/"
    plugin = "PlugIns/steam_api.bundle/Contents/"
    relative = {48000: "Frameworks/", 2868840: "Resources/data_sts2_macos_arm64/"}.get(app_id, plugin + "MacOS/")
    sdk = relative + "libsteam_api.dylib"
    files = [sdk]
    if sdk.startswith(plugin):
        files.extend([plugin + "Info.plist", plugin + "_CodeSignature/CodeResources"])
    for path in files:
        target_file = private / path
        target_file.parent.mkdir(parents=True, exist_ok=True)
        data = await read_file(app, base + path)
        if path == sdk:
            require(hashlib.sha256(data).hexdigest() == GAMES[app_id][1], "游戏 SDK 与已验证版本不匹配。")
        with target_file.open("xb") as output:
            output.write(data)
    return owner, private / sdk


async def current_request(app):
    if REQUEST not in await app.listdir(CACHE):
        return None
    return await read_file(app, CACHE + "/" + REQUEST, PLAN.size)


def expired_request(data, now):
    if len(data) != PLAN.size:
        return False
    version, game, port, expires, digest, _ = PLAN.unpack(data)
    return (version == 1 and game in GAMES and game != 48000 and 49152 <= port <= 65535 and
            digest.hex() == GAMES[game][1] and 0 < expires < now)


async def remove_unchanged(app, expected):
    # All writers and the device reader hold the same lock. Recheck the
    # exact record as well, in case an older helper replaced the file.
    if await current_request(app) != expected:
        return False
    await app.rm(CACHE + "/" + REQUEST)
    return True


async def arm(app, plan):
    """Publish while holding the request lock. Unknown records fail closed."""
    previous = await current_request(app)
    require(previous is None or expired_request(previous, int(time.time())),
            "已有待处理的 USB 请求。若上次连接中断，请等请求过期后再试。")
    pending = CACHE + "/" + REQUEST + "." + os.urandom(16).hex()
    try:
        await app.set_file_contents(pending, plan)
        require(await read_file(app, pending, PLAN.size) == plan, "USB 请求回读失败。")
        # Compare again immediately before replacing a stale request.
        # A live or different request belongs to another launch.
        if previous is not None:
            require(expired_request(previous, int(time.time())), "USB 请求仍有效。")
            require(await remove_unchanged(app, previous), "USB 请求已变化，请稍后重试。")
        require(REQUEST not in await app.listdir(CACHE), "已有待处理的 USB 请求。")
        await app.rename(pending, CACHE + "/" + REQUEST)
    finally:
        # AFC can leave a short file even when the initial write raises.
        # Attempt only our random temporary name and keep the original error.
        with suppress(Exception):
            if pending.split("/")[-1] in await app.listdir(CACHE):
                await app.rm(pending)


async def disarm(device, bundle, plan):
    async with container(device, bundle) as app:
        if await current_request(app) == plan:
            await remove_unchanged(app, plan)


async def connect(device, plan):
    from packs import connect as usb_connect
    _, _, port, expires, _, _ = PLAN.unpack(plan)
    from pymobiledevice3.exceptions import ConnectionFailedError
    while time.time() < expires:
        try:
            return await asyncio.wait_for(usb_connect(device, port), timeout=3)
        except (ConnectionFailedError, ConnectionRefusedError, TimeoutError):
            await asyncio.sleep(0.25)
    raise USBError("等待 iPad 发起本次游戏会话超时。")


def launcher_ready(log, *, isolated):
    # Only check the current launcher's own status. Never return or log
    # paths, account details, raw lines, or the contents of its settings.
    require(b"[mac] starting app=" not in log and b"[mac] preparing JIT" not in log,
            "请退出先前打开的游戏，再重新打开 GLaDiOS。")
    if isolated:
        require(b"[steam-cloud] off (setting)" in log and b"[steam-cloud] sync" not in log
                and b"[steam-cloud] app=" not in log, "隔离测试需要先关闭设备端的 Steam 云存档，再重新打开应用。")


async def play(device, bundle, args, root, report):
    app_id = args.app
    from jit_check import read_tail
    async with connection(device, bundle) as files:
        launcher_ready(await read_tail(files), isolated=args.isolated_menu)
        owner, sdk = await stage(files, app_id, root)
    desktop_idle()
    # Steamworks development launch, in an empty working directory.
    # Never create or update anything in a Steam or game install directory.
    with (root / "steam_appid.txt").open("x") as output:
        output.write(str(app_id) + "\n")
    lib = sdk_library(sdk, app_id)
    plan = ticket(app_id)
    try:
        async with container(device, bundle) as files:
            launcher_ready(await read_tail(files), isolated=args.isolated_menu)
            await arm(files, plan)
        report(f"USB ready for {app_id}. Start the game in GLaDiOS within 150 seconds.")
        with await connect(device, plan) as wire:
            wire.settimeout(8)
            desktop_idle()
            handshake(wire, plan)
            wire.settimeout(120)
            report("Authenticated one USB session.")
            session = Session(lib, app_id, owner, report, isolate=args.isolated_menu)
            session.serve(wire)
            require(session.steam_id and session.count > 0, "本次连接未完成 Steam 初始化。")
    finally:
        try:
            await asyncio.wait_for(disarm(device, bundle, plan), timeout=10)
        except Exception:
            report("无法确认 USB 请求清理结果。重新连接后，有效请求会保留，过期请求可在下次准备时回收。")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    # Native C++ interfaces are not transferable as C# opaque handles.
    parser.add_argument("--app", type=int, choices=sorted(set(GAMES) - {48000}), required=True)
    parser.add_argument("--build", required=True, help="Exact installed --mac-steam-usb development build")
    parser.add_argument("--device", help="Exact paired device UDID when multiple devices are connected")
    parser.add_argument("--isolated-menu", action="store_true",
                        help="Allow a different licensed desktop account for isolated menu-only tests.")
    parser.add_argument("--methods", action="store_true", help="Show method names only. No arguments.")
    args = parser.parse_args()
    if sys.platform != "darwin" or platform.machine() != "arm64":
        parser.error("需要 Apple 芯片 Mac。")
    if not re.fullmatch("[a-z][a-z0-9]{1,11}", args.build):
        parser.error("测试构建号无效。")
    os.umask(0o077)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    logging.disable(logging.CRITICAL)
    with os.fdopen(os.dup(1), "w", encoding="utf-8") as console:
        # Suppress third-party diagnostics that may contain local details.
        def report(message):
            if args.methods or not message.startswith(("SDK ", "Unavailable ")):
                print(message, file=console, flush=True)
        report("本机 Steam 可能显示游戏中并记录时长。此测试不转发存档、成就写入或登录凭据。")
        if args.app == 457140:
            report("仅检查当前账号对本游戏及其 DLC 的许可。会话票据不可用，游戏可能限制部分功能。")
        if args.isolated_menu:
            report("允许使用电脑上的另一个授权账号。原版游戏可读取该账号的游戏身份并生成本地设置。仅测试到主菜单。")
        previous = Path.cwd()
        try:
            desktop_idle()
            device, bundle = target(args.build, args.device)
            with tempfile.TemporaryDirectory(prefix="gladios-mac-sdk-") as temp:
                root = Path(temp).resolve()
                os.chdir(root)
                with open(os.devnull, "wb") as sink:
                    os.dup2(sink.fileno(), 1)
                    os.dup2(sink.fileno(), 2)
                try:
                    asyncio.run(play(device, bundle, args, root, report))
                finally:
                    os.chdir(previous)
        except USBError as error:
            report(str(error))
            return 1
        except KeyboardInterrupt:
            report("USB 测试已停止。")
            return 130
        except Exception as error:
            report("USB 测试未完成，错误类型为 " + type(error).__name__)
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
