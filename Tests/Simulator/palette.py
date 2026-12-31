#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check the stock UI in real simulator frames, without game or shop artwork."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
import uuid

from brand import PAGE_TIMEOUT, settled, sim
from controller import GAME, PANEL


DARK = ["-bcd.interface.edition", "YES", "-bcd.interface.arcade.dark", "YES"]
LIGHT = ["-bcd.interface.edition", "YES", "-bcd.interface.arcade.dark", "NO"]
# Inject an existing v1 selection through the argument domain only. The
# simulator keeps its actual saved profiles after the test process exits.
LEGACY = ["-bcd.interface.edition", "YES", "-bcd.interface.arcade.dark", "YES",
          "-bcd.appearance.useEditionPalette", "NO", "-bcd.appearance.v1",
          "<" + json.dumps({"version": 1, "selected": "bcd-violet", "saved": []}).encode().hex() + ">"]
CASES = {
    "launch": ("starting", "launch", []),
    "launch-light": ("starting", "launch", LIGHT),
    "launch-dark": ("starting", "launch", DARK),
    "launch-classic": ("starting", "launch", ["-bcd.interface.edition", "NO"]),
    "launch-with-saved-profile": ("starting", "launch", LEGACY),
    "log-with-saved-profile": ("starting-log", "launch", LEGACY),
    "log": ("starting-log", "launch", LIGHT),
    "failure": ("starting-failed", "stopped", LIGHT),
    "home": ("home", "dark", []),
    "library": ("library", "dark", []),
    "store": ("store", "dark", ["-DeckShopSynthetic", "YES"]),
    "memory": ("home", "dark", ["-DeckMemoryStartup", "YES", "-DeckMemoryProfile", "unknown",
                                "-ideck.memoryGuide.shownBuild", "previous"]),
    "downloads": ("downloads", "dark", []),
    "menu": ("ingame-menu-display", "dark", []),
    "settings": ("home", "dark", DARK + ["-DeckSettings", "YES"]),
    "settings-light": ("home", "light", LIGHT + ["-DeckSettings", "YES"]),
    "options-light": ("home", "light", LIGHT + ["-DeckOpenID", GAME]),
    "options-dark": ("home", "dark", DARK + ["-DeckOpenID", GAME]),
    "options-upscaling-light": ("home", "light", LIGHT + ["-DeckOpenID", GAME]),
    "options-upscaling-dark": ("home", "dark", DARK + ["-DeckOpenID", GAME, "-DeckFactSample", "automatic"]),
    "files-from-light": ("home", "dark", LIGHT + ["-DeckOpenID", GAME, "-DeckFiles", "YES"]),
    "files-from-dark": ("home", "dark", DARK + ["-DeckOpenID", GAME, "-DeckFiles", "YES"]),
    "fx-from-light": ("home", "dark", LIGHT + ["-DeckOpenID", GAME, "-DeckFX", "YES"]),
    "fx-from-dark": ("home", "dark", DARK + ["-DeckOpenID", GAME, "-DeckFX", "YES"]),
    "welcome": ("setup", "light", LIGHT),
    "welcome-dark": ("setup", "dark", DARK),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--system-language", choices=("zh-Hans", "en"), required=True)
    args = parser.parse_args()
    info = plistlib.loads((args.app / "Info.plist").read_bytes())
    app = info["CFBundleIdentifier"]
    if app != "local.ideck.preview" or info["CFBundleExecutable"] != "GLaDiOSPreview":
        raise ValueError("Use only the offline preview")
    devices = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    if not any(item["udid"] == args.device for group in devices.values() for item in group):
        raise ValueError("Choose one booted simulator")
    args.out.mkdir(parents=True, exist_ok=False)
    sim("install", args.device, args.app)
    trace = Path(sim("get_app_container", args.device, app, "data")) / "Library/Caches/IDeckWalk.json"
    locale = "zh_CN" if args.system_language == "zh-Hans" else "en_US"
    failed = []
    with tempfile.TemporaryDirectory() as folder:
        checker = Path(folder) / "CheckMark"
        swift = Path(__file__).resolve().parents[2] / "Tools/Localization/CheckMark.swift"
        subprocess.run(["xcrun", "swiftc", "-O", swift, "-o", checker], check=True, timeout=60)
        for name, (tab, mode, flags) in CASES.items():
            token = "palette-" + uuid.uuid4().hex
            print(name, flush=True)
            palette = [] if "-bcd.appearance.useEditionPalette" in flags else ["-bcd.appearance.useEditionPalette", "YES"]
            # Open the actual Options panel over the navy library. Inspecting
            # the selected profile alone misses inherited color-scheme issues.
            options = name.startswith("options-")
            sheet = name.startswith(("files-", "fx-"))
            upright = tab == "setup" or name == "memory" or options or sheet
            walk = ["-DeckWalk", token]
            if sheet:
                walk = ["-DeckWalk", "wait,wait,wait," + token, "-DeckGap", "300"]
            if options:
                upscaling = name.startswith("options-upscaling-")
                target = "bcd-fx-mode" if upscaling else "cloud"
                path = "down," * 3 + "a," if upscaling else "down," * 7
                walk = ["-DeckWalk", "x,wait," + path + "wait," + token,
                        "-DeckSeed", "game.main", "-DeckGap", "255"]
            sim("launch", "--terminate-running-process", args.device, app,
                "-AppleLanguages", f"({args.system_language})", "-AppleLocale", locale,
                "-BCDOrientation", "portrait" if upright else "landscape",
                "-BCDTab", tab, *walk, "-DeckNoArtwork", "YES",
                *palette, *flags)
            deadline = time.monotonic() + PAGE_TIMEOUT
            while not settled(trace, token):
                if time.monotonic() > deadline:
                    raise TimeoutError(name)
                time.sleep(.15)
            step = json.loads(trace.read_bytes())["steps"][-1]
            if step["language"] != args.system_language:
                raise RuntimeError("Check the preview language override")
            if options and step["id"] != PANEL + target:
                raise RuntimeError(f"Options did not focus {target} in {name}")
            if name.startswith("files-") and not step["filesOpen"]:
                raise RuntimeError("File manager did not open")
            if name.startswith("fx-") and not step["id"].startswith("ideck.fx."):
                raise RuntimeError("MetalFX did not open")
            screenshot = args.out / (name + ".png")
            sim("io", args.device, "screenshot", screenshot)
            check = subprocess.run([checker, "--palette", mode, screenshot], timeout=30)
            if check.returncode:
                failed.append(name)
    if failed:
        raise RuntimeError("Check colors in " + ", ".join(failed))
    print(f"{args.system_language} · {len(CASES)} palette checks passed")


if __name__ == "__main__":
    main()
