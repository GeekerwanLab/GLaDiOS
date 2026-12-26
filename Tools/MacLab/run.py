#!/usr/bin/env python3
"""Build and test the Mac Steam binary in an isolated development host."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import bg3
import game
from phone import Phone, check_bundle, dc
import xcode_profiles
import prepare
import xcode

WORK = Path.home() / "Library/Caches/GeekerwanLab/iDeck/MacLab"
INPUTS = ("space", "return", "up", "down", "escape", "scroll-up", "scroll-down")
ACTIONS = ("build", "install", "copy", "verify", "play", "log", "frame", "window", "click", *INPUTS)


def default_bundle(team, work):
    # Preserve the test container across tool upgrades. Never select the
    # player's GLaDiOS installation or guess between multiple lab targets.
    candidates = []
    for current in work.glob("*/current"):
        name = current.parent.name
        if ".ideck.maclab-bg3-" in name:
            continue
        try:
            check_bundle(name)
        except ValueError:
            continue
        build_name = current.read_text().strip()
        if not re.fullmatch(r"build-[\w-]+", build_name):
            continue
        app = xcode.product(current.parent / build_name, False)
        if not app.is_dir():
            continue
        try:
            xcode.verify_signature(app, team, name)
        except (ValueError, subprocess.SubprocessError):
            continue
        candidates.append(name)
    if len(candidates) > 1:
        raise ValueError("此团队有多个测试应用，请用 --bundle 选择。")
    if candidates:
        return candidates[0]
    suffix = hashlib.sha256(team.encode("ascii")).hexdigest()[:12]
    return "com.geekerwanlab.ideck.maclab-" + suffix


def choose_bundle(team, selected, use_bg3):
    if not selected:
        if use_bg3:
            suffix = hashlib.sha256(team.encode("ascii")).hexdigest()[:12]
            selected = "com.geekerwanlab.ideck.maclab-bg3-" + suffix
        else:
            selected = default_bundle(team, WORK)
    check_bundle(selected)
    if (".ideck.maclab-bg3-" in selected) != use_bg3:
        raise ValueError("两个游戏的真机测试应用必须分开。《博德之门 3》请使用 .ideck.maclab-bg3- 前缀。")
    return selected


def build(folder, target, team, source, use_bg3=False, standard=False):
    src = folder / "upstream"
    adapters = folder / "Adapters"
    prepare.sources(WORK / "archives", src)
    if use_bg3:
        prepare.configure_bg3(src)
    prepare.build_adapters(src, adapters, False)
    if use_bg3:
        bg3.write_manifest(source, adapters / "Guest/Source.json", standard)
    else:
        game.write_manifest(source, adapters / "Guest/Source.json")
    xcode.build(folder, src, adapters, target.bundle, team, target.target.udid)
    if standard:
        print("测试应用已签名，使用系统默认内存上限。")
    else:
        print("独立测试应用已签名，已核对调试权限和三项内存权限。")


def summarize(log):
    """Use only runtime milestones. A service status string cannot verify a menu."""
    messages = []
    if "[native] arena ready " in log:
        messages.append("运行时内存已就绪。")
    initializers = re.search(r"\[native\] all (\d+) initializers returned; entering original main=", log)
    if initializers:
        messages.append(f"已完成 {initializers[1]} 个初始化函数，准备进入原程序。")
    if "GameServicesSteam: Failed to initialize Steam" in log:
        messages.append("原版 Steam 接口未连接到桌面客户端。")
    elif "SteamAPI_Init() failed" in log:
        messages.append("Steam 接口初始化失败，详情请查阅本机启动日志。")
    if "[ak] Modal window ready: LariWindow" in log:
        messages.append("已创建 Larian 启动器窗口，游戏画面仍需单独核对。")
    libraries = re.findall(r"^\[ak\] Metal file (\w+\.metallib) \(mapped\): (loaded|failed),", log, re.M)
    if libraries:
        live = dict(libraries)
        messages.append(f"已加载 {list(live.values()).count('loaded')}/{len(live)} 个已请求的 Metal 文件库。")
    states = re.findall(r"^\[deck\] (active scene|inactive scene|launch scene=-?\d+ active=[01])$", log, re.M)
    if states and (states[-1] == "inactive scene" or states[-1].endswith("active=0")):
        messages.append("测试应用未处于活跃状态，请检查手机上是否有系统提示。")
    if "[ak] GPU frame readback saved: 1" in log:
        messages.append("已读回 Metal 画面，请检查实际内容。")
    elif "[ak] Metal drawable " in log:
        messages.append("已取得 Metal 绘制目标。")
    if "startup_return=FAIL" in log or "[deck] game returned ok=0" in log:
        messages.append("本次启动已停止。")
    return messages


def request_once(target, action):
    # The protocol is deliberately single-flight. Never retry an input after
    # copy errors. The guest may already have received and handled the event.
    stamp = str(time.time_ns())
    with tempfile.TemporaryDirectory() as tmp:
        request = Path(tmp) / "Lab.request"
        request.write_text(f"{stamp}:{action}\n", encoding="ascii")
        try:
            target.upload(request, request.name)
        except dc.Problem:
            pass  # An exact receipt below is authoritative.
    for _ in range(12):
        time.sleep(0.25)
        try:
            reply = target.read_file("Lab.reply")
        except dc.Problem:
            continue
        if reply == f"{stamp}:ok".encode("ascii"):
            return stamp
        if reply == f"{stamp}:inactive".encode("ascii"):
            raise RuntimeError("测试应用未激活，本次没有执行操作。请先在手机上处理系统提示，返回前台后重新取图。")
        if reply == f"{stamp}:unavailable".encode("ascii"):
            raise RuntimeError("真机游戏窗口尚未就绪，或已离开前台。")
    raise RuntimeError("未收到本次操作回执。请确认已启用 --diagnostic 并查看当前画面，避免重复输入。")


def click_request(folder, at):
    match = re.fullmatch(r"window-([1-9]\d{18})\.png:(\d{1,5}):(\d{1,5})", at or "", re.ASCII)
    if not match:
        raise ValueError("请按 window-编号.png:X:Y 指定刚取回的窗口图和要点击的像素位置。")
    stamp, x, y = match.groups()
    file = folder / f"window-{stamp}.png"
    if file.is_symlink() or not file.is_file():
        raise ValueError("在当前构建中找不到该窗口图。")
    with file.open("rb") as image:
        header = image.read(24)
    if (len(header) != 24 or not header.startswith(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR") or
            int(x) >= int.from_bytes(header[16:20], "big") or int(y) >= int.from_bytes(header[20:24], "big")):
        raise ValueError("图像格式或点击位置无效。")
    return f"click:{stamp}:{x}:{y}"


def diagnostic(target, action, folder, at=None):
    target.require_install()
    if action == "log":
        path = folder / "Session.log"
        target.download("Session.log", path)
        for line in summarize(path.read_text(errors="replace")):
            print(line)
        print("启动日志保存在 " + str(path))
        return
    if action == "click":
        request_once(target, click_request(folder, at))
        print("已向测试应用的窗口发送一次点击，请取回新画面核对。")
        return
    if action not in (*INPUTS, "frame", "window"):
        raise ValueError("不支持的测试操作。")
    stamp = request_once(target, action)
    if action in INPUTS:
        print("真机窗口已接收单次输入，请在游戏画面核对结果。")
        return
    for _ in range(15):
        try:
            data = target.read_file(f"native-{action}-{stamp}.png")
        except dc.Problem:
            data = b""
        if data.startswith(b"\x89PNG\r\n\x1a\n") and data.endswith(b"IEND\xaeB\x60\x82"):
            path = folder / f"{action}-{stamp}.png"
            path.write_bytes(data)
            print(("真机 Metal 帧保存在 " if action == "frame" else "真机应用窗口保存在 ") + str(path))
            return
        time.sleep(0.5)
    raise RuntimeError("没有收到本次请求对应的完整画面。请检查游戏是否已出帧。")


def main():
    parser = argparse.ArgumentParser(description="仅用于已授权的 Mac Steam 版游戏开发测试。")
    parser.add_argument("action", nargs="+", choices=ACTIONS)
    parser.add_argument("--game", choices=("2077", "bg3"), default="2077", help="默认为《赛博朋克 2077》")
    parser.add_argument("--source", type=Path, help="本机 Steam 游戏根目录")
    parser.add_argument("--standard-memory", action="store_true", help="仅用于 bg3 build，使用默认内存上限")
    parser.add_argument("--device", default="auto")
    parser.add_argument("--team", default=os.environ.get("DEVELOPMENT_TEAM"))
    parser.add_argument("--bundle", default=os.environ.get("IDECK_MAC_LAB_BUNDLE"))
    parser.add_argument("--diagnostic", action="store_true", help="允许本次运行采样游戏画面和接收测试按键")
    parser.add_argument("--launcher", action="store_true", help="本次 bg3 play 显示原版 Larian 启动器")
    parser.add_argument("--at", help="click 使用的窗口图和像素位置，格式为 window-编号.png:X:Y")
    args = parser.parse_args()
    if sys.platform != "darwin" or os.uname().machine != "arm64":
        parser.error("需要 Apple 芯片 Mac 和完整 Xcode。")
    os.umask(0o077)
    args.team = args.team or xcode_profiles.unique_team()
    if not re.fullmatch("[A-Z0-9]{10}", args.team):
        parser.error("开发团队编号需要 10 位大写字母或数字。")
    use_bg3 = args.game == "bg3"
    if args.launcher and (not use_bg3 or "play" not in args.action):
        parser.error("--launcher 只供 --game bg3 的 play 操作使用。")
    if ("window" in args.action or "click" in args.action) and not use_bg3:
        parser.error("应用窗口诊断仅供 --game bg3 使用。游戏 Metal 画面请用 frame。")
    if "click" in args.action or args.at is not None:
        if args.action != ["click"] or not args.at:
            parser.error("一次只能执行一条 click --at window-编号.png:X:Y。")
    if args.standard_memory and (not use_bg3 or "build" not in args.action):
        parser.error("--standard-memory 只供 --game bg3 的 build 操作使用。")
    args.source = args.source or (bg3.DEFAULT if use_bg3 else game.DEFAULT)
    args.bundle = choose_bundle(args.team, args.bundle, use_bg3)
    target = Phone(args.device, args.bundle)
    base = WORK / args.bundle
    base.mkdir(exist_ok=True, parents=True)
    current = base / "current"
    for action in args.action:
        if action == "build":
            folder = Path(tempfile.mkdtemp(dir=base, prefix="build-"))
            build(folder, target, args.team, args.source, use_bg3, args.standard_memory)
            temp = base / f"current.{os.getpid()}"
            temp.write_text(folder.name)
            os.replace(temp, current)
            continue
        if not current.is_file() or not re.fullmatch(r"build-[\w-]+", current.read_text()):
            raise ValueError("需要先成功执行一次 build。")
        folder = base / current.read_text()
        app = xcode.product(folder, False)
        xcode.verify_signature(app, args.team, args.bundle)
        if use_bg3 != (app / "Guest/BG3.json").is_file():
            raise ValueError("测试应用与本次游戏不匹配。")
        files = json.loads((app / "Guest/Source.json").read_text())
        if action == "install":
            target.install(app, args.team)
            print(f"真机已安装 {xcode.display_name(target.bundle)}。")
        elif action == "copy":
            if use_bg3:
                bg3.copy(target, args.source, app, files)
            else:
                target.copy(args.source, files)
        elif action == "verify":
            target.verify(files)
        elif action == "play":
            if use_bg3:
                bg3.play(target, args.source, app, files, folder, args.diagnostic, launcher=args.launcher)
            else:
                target.play(app, folder / "upstream", folder / "debugger.log", args.diagnostic)
        else:
            diagnostic(target, action, folder, args.at)


if __name__ == "__main__":
    try:
        main()
    except (dc.Problem, ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
        message = "外部构建工具执行失败。" if isinstance(exc, subprocess.SubprocessError) else str(exc)
        sys.exit("测试停止。" + message)
