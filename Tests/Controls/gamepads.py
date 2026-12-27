#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the restored controller publisher against an iOS virtual gamepad."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import controls


def build(app, work, bundle):
    controls.prepare(work, work)
    sources = controls.swift_files(work)
    sources.extend(app / (name + ".swift") for name in
                   ("GamepadInput", "BCDControllerHub", "MadeiraConfig", "BCDPlayers", "BCDInputPrefs", "PadKeyboardMouse"))
    # Retain the real assignment, config and settings code without the unrelated
    # SwiftUI screens. A missing switch case after integration fails this test.
    for name, end, suffix in [
        ("BCDPlayersViews", "struct BCDPlayersCard:", ""),
        ("BCDPlayersLive", "/// The in-game menu's rows", ""),
        ("GameProfiles", "// MARK: The curated switches", "}"),
    ]:
        text = (app / (name + ".swift")).read_text()
        sources.append(work / (name + ".swift"))
        sources[-1].write_text(text[:text.index(end)] + suffix + "\n")
    inputs = ["import UIKit\nimport Combine\nimport GameController\n"]
    for name, declarations in [
        ("Library", ("final class LibraryController:",)),
        ("HardwareInput", ("struct MotionCarry {", "enum StickVelocity {")),
        ("BCDSessionFeel", ("struct BCDFeelChoice:", "enum BCDMenuChord:", "struct BCDChordTracker {", "enum BCDChordSetting {")),
        ("SystemGestures", ("enum SystemGestures {",)),
    ]:
        text = (app / (name + ".swift")).read_text()
        for decl in declarations:
            start = text.index(decl)
            inputs.append(text[start:text.index("\n}", start) + 2])
    sources.append(work / "Input.swift")
    sources[-1].write_text("\n".join(inputs))
    page = (app / "BCDGamePageLive.swift").read_text()
    settings = ["""func update(_ setting: String, _ game: GameProfile, _ on: Bool) {
    func setLine(_ profile: GameProfile, _ key: String, _ value: String) { profile.set(key, value.isEmpty ? nil : value) }
    func appID(_ profile: GameProfile) -> Int? { 1145350 }
    switch setting {"""]
    for key, row in (("deckEarlyPad", 'Self.toggle("deckEarlyPad"'),
                     ("deckMacPadKeys", "DeckGameOptions.macControls(gameID)")):
        case = f'        case "{key}":'
        if page.count(case) != 1 or row not in page:
            raise ValueError(f"Missing or ambiguous game setting: {key}")
        start = page.index(case)
        settings.append(page[start:page.index('        case "', start + 1)])
    settings.append('    default: preconditionFailure()\n    }\n}\n')
    sources.append(work / "Settings.swift")
    sources[-1].write_text("\n".join(settings))
    sources.append(Path(__file__).with_name("Gamepads.swift"))

    header = work / "Bridge.h"
    header.write_text('#import "DeckInput.h"\n#import "PadOutput.h"\n#import "Winios/WiniosGamepad.h"\n')
    sim = ["xcrun", "--sdk", "iphonesimulator"]
    target = ["-target", "arm64-apple-ios18.0-simulator"]
    sdk = subprocess.check_output(sim + ["--show-sdk-path"], text=True).strip()
    objects = []
    for name in ("Winios/WiniosGamepad.c", "PadOutput.m", "BCDPhoneRumble.m"):
        obj = work / (Path(name).stem + ".o")
        subprocess.run([*sim, "clang", *target, "-isysroot", sdk, "-fobjc-arc", "-c", app / name, "-o", obj], check=True)
        objects.append(obj)
    out = work / "Gamepads.app"
    out.mkdir()
    (out / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=bundle, CFBundleName="Gamepads", CFBundleExecutable="Gamepads", CFBundleVersion="1",
        CFBundleShortVersionString="1", CFBundlePackageType="APPL", MinimumOSVersion="18.0", UIDeviceFamily=[1, 2],
        UILaunchScreen={}, UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False})))
    subprocess.run([*sim, "swiftc", *target, "-sdk", sdk, "-parse-as-library", "-swift-version", "5",
                    "-whole-module-optimization", "-D", "IDECK_MAC_LAB", "-import-objc-header", header, "-I", ROOT / "Runtime/MacLab",
                    "-I", app, *sources, *objects, "-framework", "CoreHaptics", "-o", out / "Gamepads"], check=True)
    subprocess.run(["codesign", "-s", "-", out], check=True)
    return out


def test(device, bundle, app):
    def simctl(command, *args):
        return subprocess.check_output(["xcrun", "simctl", command, device, *args], text=True).strip()

    simctl("install", app)
    try:
        report = Path(simctl("get_app_container", bundle, "data")) / "Documents/report"
        simctl("launch", bundle)
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline:
            text = report.read_text() if report.exists() else ""
            if text.endswith("DONE") or "FAIL" in text:
                print(text, flush=True)
                if text.endswith("DONE"):
                    return
                raise SystemExit(1)
            time.sleep(0.2)
        raise SystemExit("Timed out\n" + text)
    finally:
        simctl("uninstall", bundle)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, required=True)
    parser.add_argument("--device", action="append", required=True, help="booted simulator UDID (repeatable)")
    args = parser.parse_args()
    bundle = "org.gladios.tests.pads-" + uuid.uuid4().hex
    with tempfile.TemporaryDirectory() as temp:
        app = build(args.engine.resolve() / "app/Madeira", Path(temp), bundle)
        for device in args.device:
            test(device, bundle, app)
