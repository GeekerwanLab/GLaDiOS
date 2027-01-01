#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check automatic selection and real controller overrides across preview relaunches."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time

from controller import APP_ID, sim, verify

CHOICES = ("system", "zh-Hans", "en")


def check_touch(device, output):
    """Tap the installed offline preview using XCUITest on the selected simulator."""
    controls = Path(__file__).resolve().parents[1] / "Controls"
    sys.path.insert(0, str(controls))
    from run import ui_project

    with tempfile.TemporaryDirectory() as temporary:
        folder = Path(temporary).resolve()
        # Xcode needs a test target. The test launches the existing preview by
        # bundle ID, so no duplicate copy of the app is built or substituted.
        host = folder / "Host.swift"
        host.write_text("import SwiftUI\n@main struct Host: App { var body: some Scene { WindowGroup { Color.clear } } }\n")
        suite = controls / "LanguageMenu.swift"
        project = ui_project(folder, [host], suite, "Language")
        result = output.resolve() / "LanguageMenu.xcresult"
        # Allow both languages and the keyboard/rotation scenarios to run
        # on an iPad as well as compact phones, including XCTest idle waits.
        subprocess.run(["xcodebuild", "-quiet", "-project", project, "-scheme", "LanguageProbe", "-jobs", "2",
                        "-destination", "platform=iOS Simulator,id=" + device, "-derivedDataPath", folder / "Build",
                        "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                        "-resultBundlePath", result, "test"], check=True, timeout=900)
        summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                      "summary", "--path", result]))
        verify(summary.get("passedTests", 0) >= 14 and summary.get("failedTests") == 0
               and summary.get("skippedTests", 0) == 0, "Check all fourteen game page, menu, battery, cloud, upscaling and language touch tests")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--device", required=True, help="UDID of a booted simulator")
    parser.add_argument("--out", type=Path, required=True, help="New directory for traces and images")
    parser.add_argument("--screens", action="store_true")
    parser.add_argument("--touch", action="store_true", help="Also test language menus, settings tabs and search with XCUITest")
    args = parser.parse_args()
    device = args.device
    booted = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    verify(any(item["udid"] == device for group in booted.values() for item in group), "Choose a booted simulator")
    verify(plistlib.loads((args.app / "Info.plist").read_bytes())["CFBundleIdentifier"] == APP_ID, "Preview app only")
    args.out.mkdir(mode=0o700, parents=True, exist_ok=False)
    sim("install", device, args.app)
    trace = Path(sim("get_app_container", device, APP_ID, "data")) / "Library/Caches/IDeckWalk.json"
    preference = None

    def launch(name, system="en", advance=0):
        nonlocal preference
        trace.unlink(missing_ok=True)
        keys = ["up", "wait"] + ["right", "wait"] * advance
        # Never pass an interface override as a launch argument. The app must
        # write the real preference and read it on the next cold launch.
        sim("launch", "--terminate-running-process", device, APP_ID, "-BCDTab", "home",
            "-AppleLanguages", f"({system})", "-AppleLocale", "zh_CN" if system.startswith("zh") else "en_US",
            "-BCDOrientation", "landscape", "-DeckSection", "memory", "-DeckWalk", ",".join(keys),
            "-DeckSeed", "settings.directory.search", "-DeckGap", "255")
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline:
            if trace.exists():
                data = json.loads(trace.read_bytes())
                if data.get("done"):
                    break
            time.sleep(.16)
        else:
            raise RuntimeError(f"No completed trace for {name}")
        (args.out / f"{name}.json").write_text(json.dumps(data, ensure_ascii=False, indent=2))
        if args.screens:
            sim("io", device, "screenshot", args.out / f"{name}.png")
        initial, last = data["steps"][0], data["steps"][-1]
        previous = preference
        preference = last["preference"]
        if previous is not None:
            verify(initial["preference"] == previous, (name, "preference lost on restart", previous, initial))
        verify(last["id"] == "settings.directory.language", (name, "lost language control", last))
        expected = CHOICES[(CHOICES.index(initial["preference"]) + advance) % len(CHOICES)]
        verify(preference == expected, (name, "controller did not select language", last))
        for step in (initial, last):
            resolved = step["preference"]
            if resolved == "system":
                resolved = "zh-Hans" if system.startswith("zh") else "en"
            verify(step["language"] == resolved, (name, resolved, step))
        select = "选择" if last["language"] == "zh-Hans" else "Select"
        verify(select in last["hints"], (name, "stale hints after switching", last))
        print("PASS", name, system, preference, last["language"])

    launch("initial")
    original = preference
    try:
        if original != "system":
            launch("reset", advance=(-CHOICES.index(original)) % 3)
        launch("system-english")
        launch("system-japanese", "ja")
        launch("system-traditional", "zh-Hant")
        launch("manual-chinese", "en", 1)
        launch("persisted-chinese", "en")
        launch("manual-english", "zh-Hans", 1)
        launch("persisted-english", "zh-Hans")
        launch("follow-system", "zh-Hans", 1)
        launch("follow-system-restart")
        if args.touch:
            try:
                check_touch(device, args.out)
            finally:
                # Even on a failed tap, read the current choice before restoring it.
                preference = None
                launch("touch-restart")
            verify(preference == "system", "Touch menu did not clear the manual override")
    finally:
        if preference is not None and preference != original:
            launch("restore", advance=(CHOICES.index(original) - CHOICES.index(preference)) % 3)


if __name__ == "__main__":
    main()
