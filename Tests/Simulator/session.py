#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Drive the in-session menu on a booted GLaDiOS preview simulator."""
import argparse
import json
import plistlib
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from controller import APP_ID, sim, verify


def device_turns(device, output, language):
    """Use the simulated device sensor, without a second requestGeometryUpdate from the test."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Controls"))
    from run import ui_project

    with tempfile.TemporaryDirectory() as temporary:
        folder = Path(temporary).resolve()
        host = folder / "Host.swift"
        host.write_text("import SwiftUI\n@main struct Host: App { var body: some Scene { WindowGroup { Color.clear } } }\n")
        suite = folder / "SessionTurns.swift"
        source = Path(__file__).with_name(suite.name + ".in").read_text()
        suite.write_text(source.replace("@LANGUAGE@", language))
        project = ui_project(folder, [host], suite, "SessionTurns")
        result = output.resolve() / "SessionTurns.xcresult"
        subprocess.run(["xcodebuild", "-quiet", "-project", project, "-scheme", "SessionTurnsProbe",
                        "-destination", "platform=iOS Simulator,id=" + device, "-derivedDataPath", folder / "Build",
                        "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                        "-resultBundlePath", result, "test"], check=True, timeout=360)
        summary = json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                      "summary", "--path", result]))
        verify(summary["passedTests"] == 3 and summary["failedTests"] == 0, "Check first turn after exit")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--device", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--screens", action="store_true")
    parser.add_argument("--orientation-only", action="store_true")
    parser.add_argument("--device-turns", action="store_true",
                        help="Test the first turn after leaving a game with XCUITest")
    parser.add_argument("--system-language", choices=("zh-Hans","en"), default="zh-Hans")
    args = parser.parse_args()
    device = args.device
    booted = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    verify(any(d["udid"] == device for group in booted.values() for d in group), "Booted simulator only")
    info = plistlib.loads((args.app / "Info.plist").read_bytes())
    verify(info["CFBundleIdentifier"] == APP_ID, "Preview app only")
    args.out.mkdir(mode=0o700, parents=True, exist_ok=False)
    sim("install", device, args.app)
    file = Path(sim("get_app_container", device, APP_ID, "data")) / "Library/Caches/MenuWalk.json"

    def walk(name, keys, tab="controls", *, rapid=False, unsaved=False, portrait=False):
        file.unlink(missing_ok=True)
        sim("launch", "--terminate-running-process", device, APP_ID,
            "-BCDTab", "ingame-menu" + ("-" + tab if tab else ""),
            "-AppleLanguages", f"({args.system_language})", "-AppleLocale", "en_US" if args.system_language=="en" else "zh_CN",
            "-BCDOrientation", "portrait" if portrait else "landscape",
            "-DeckPreviewMedia", "YES" if name.startswith("media-") else "NO",
            "-DeckSessionPad", "YES", "-DeckSessionWalk", ",".join(keys.split()),
            "-DeckUnsaved", "YES" if unsaved else "NO",
            "-DeckSessionRapid", "YES" if rapid else "NO")
        until = time.monotonic() + 20 + len(keys.split()) * .5
        while time.monotonic() < until:
            if file.exists():
                events = json.loads(file.read_bytes())
                if events and events[-1]["done"]:
                    break
            time.sleep(.16)
        else:
            raise RuntimeError(name + " timed out")
        (args.out / (name + ".json")).write_text(json.dumps(events, indent=2))
        if args.screens:
            sim("io", device, "screenshot", args.out / (name + ".png"))
        print(name, "→", events[-1]["id"], flush=True)
        verify(events[-1]["active"], (name, "controller lost"))
        return events

    # Request both sides through UIKit, independently of the legacy preferences.
    turns = walk("orientation", "orientation=off wait request-portrait wait "
                 "orientation=landscape-camera-left wait request-left wait request-right wait "
                 "orientation=landscape-camera-right wait orientation=landscape wait "
                 "end-game wait request-portrait wait", "display", portrait=True)
    initial, playing, rejected, saved_left, left, right, saved_right, either, ended, released = [
        e for e in turns if e["key"] in {"initial", "wait"}]
    for event in (initial, released):
        width, height = event["window"]
        verify(event["lock"] == "off" and width < height, ("free portrait window", event))
    for event in (initial, ended, released):
        verify(event["mask"] == event["defaultMask"] and event["mask"] & (1 << 1),
               ("restore the app's portrait-capable mask", event))
    for event in (playing, rejected, saved_left, left, right, saved_right, either):
        width, height = event["window"]
        verify(width > height and event["lock"] == "landscape" and event["mask"] == (1 << 3 | 1 << 4),
               ("both landscape sides only", event))
    verify(left["orientation"] == 4 and right["orientation"] == 3, "both sides must be reachable")
    verify(saved_left["orientation"] == rejected["orientation"] == playing["orientation"] and
           saved_right["orientation"] == either["orientation"] == right["orientation"],
           "a saved side must not flip a stationary landscape window")
    if args.device_turns:
        device_turns(device, args.out, args.system_language)
    if args.orientation_only:
        return

    bar = walk("bar", "focus=menu.row.deckBar a wait a wait")
    state = [e["playBar"] for e in bar if e["key"] in {"initial", "wait"}]
    verify(state in ([1, 0, 1], [0, 1, 0]) and bar[-1]["id"] == "menu.row.deckBar", "bar switches both ways")
    if state[0] == 1:
        hidden = "a wait "
    else:
        hidden = ""
    recover = walk("recover-bar", "focus=menu.row.deckBar " + hidden + "lb lb wait focus=menu.row.deckBar a wait")
    verify(recover[-4]["playBar"] == 0 and recover[-4]["id"] == "menu.row.deckBar"
           and recover[-1]["playBar"] == 1 and recover[-1]["id"] == "menu.row.resume"
           and "menu.row.deckBar" not in recover[-1]["targets"], "restore from Quick without losing focus")
    events = walk("slider", "focus=menu.row.speed right a right right a right wait")
    verify(events[2]["speed"] == 2 and events[3]["editing"] == "menu.row.speed", "A enters edit mode")
    verify(abs(events[-1]["speed"] - 2.2) < .001 and not events[-1]["editing"], "A locks slider")
    nested = walk("nested", "focus=menu.row.binds a wait down a down b b wait")
    verify(nested[-1]["id"] == "menu.row.binds" and nested[5]["id"] != "menu.row.binds", "B restores focus")
    tabs = walk("tabs", "up right a down rb lb rb rb lb down down wait", "")
    verify(tabs[2]["id"] == "menu.tab.display" and tabs[-5]["id"] == "menu.row.deckBar"
           and tabs[-4]["id"] == "menu.row.deck.folder.shortcuts" and tabs[-1]["id"] == "menu.touch.visible",
           "tab switch, toolbar and touch controls")
    help_path = "focus=menu.row.deck.folder.shortcuts a wait focus=menu.row.mm.gest a wait "
    notes = walk("gesture-help", help_path + "a " + "down " * 16 + "wait")
    verify(notes[6]["id"] == notes[7]["id"] == "menu.read.mm.gest.0.0"
           and notes[-1]["id"] == "menu.read.mm.gest.3.0", "read to the last help line without closing")
    help_back = walk("gesture-back", help_path + "down b wait b wait")
    verify(help_back[-4]["id"] == "menu.row.mm.gest" and
           help_back[-1]["id"] == "menu.row.deck.folder.shortcuts", "return from gesture help")
    controller = walk("advanced-controller", "focus=menu.row.deck.folder.controller a wait focus=menu.row.in.players wait")
    verify("menu.row.in.players" not in controller[0]["targets"] and "menu.row.binds" in controller[0]["targets"]
           and "menu.row.pad.api.xinput" in controller[-1]["targets"] and controller[-1]["id"] == "menu.row.in.players",
           "controller API and players are grouped")
    rate = walk("quick-rate", "focus=menu.row.fps.3 a wait rb wait", "", portrait=True)
    verify(rate[0]["id"] == "menu.row.resume" and
           {"menu.row.keyboard", "menu.row.keybar", "menu.row.cloud.upload", "menu.row.quit", "menu.row.fps.3"} <= set(rate[0]["targets"])
           and rate[-1]["id"] == "menu.row.fps.3", "Quick and Display share the rate selector")
    upload = walk("upload-confirm", "focus=menu.row.cloud.upload a wait", "", portrait=True)
    verify(upload[-1]["id"] == "menu.confirm.cancel" and "menu.confirm.upload" in upload[-1]["targets"]
           and "menu.confirm.replace" not in upload[-1]["targets"], "upload and close defaults to cancel")
    cancel = walk("upload-cancel", "focus=menu.row.cloud.upload a wait b wait a a wait", "", rapid=True)
    verify(cancel[3]["id"] == "menu.confirm.cancel" and cancel[5]["id"] == cancel[-1]["id"] == "menu.row.cloud.upload",
           "B and a second A both return to Upload without closing")
    inputs = walk("advanced-input", "focus=menu.row.deck.folder.input a wait a wait b wait b wait")
    verify("menu.row.in.turbo" not in inputs[0]["targets"] and
           {"menu.row.in.turbo", "menu.row.in.radial"} <= set(inputs[3]["targets"]) and
           inputs[5]["id"] != "menu.row.in.turbo" and inputs[7]["id"] == "menu.row.in.turbo" and
           inputs[-1]["id"] == "menu.row.deck.folder.input", "nested turbo page and return")
    gestures = walk("advanced-touch", "focus=menu.row.deck.folder.touch a wait", portrait=True)
    verify("menu.row.in.pencil" not in gestures[0]["targets"] and
           {"menu.row.in.pencil", "menu.row.in.look"} <= set(gestures[-1]["targets"]), "touch options")
    tools = walk("diagnostics", "focus=menu.row.deck.folder.diagnostics a wait b wait", "tools")
    verify("menu.row.capture" not in tools[0]["targets"] and "menu.row.log" in tools[0]["targets"]
           and "menu.row.capture" in tools[3]["targets"] and tools[-1]["id"] == "menu.row.deck.folder.diagnostics",
           "advanced diagnostics and return")
    race = "focus=menu.touch.race a wait "
    standard = walk("race-standard", race + "focus=menu.touch.race.standard a wait "
                    "focus=menu.touch.race.reset a focus=menu.touch.race.lock a right a wait")
    verify(standard[-1]["raceMode"] == "standard" and standard[-1]["raceLock"] == 50 and
           "menu.touch.stick" not in standard[-1]["targets"] and "menu.touch.size" not in standard[-1]["targets"],
           "standard wheel with configurable steering lock")
    easy = walk("race-easy", race + "focus=menu.touch.race.easy a wait", portrait=True)
    verify(easy[0]["raceMode"] == "standard" and easy[-1]["raceMode"] == "easy"
           and easy[-1]["raceLock"] == 50 and "menu.touch.race.swap" not in easy[-1]["targets"],
           "easy keeps tuning and has no gas pedal to swap")
    race_off = walk("race-off", race + "focus=menu.touch.race.reset a focus=menu.touch.race.off a wait b wait")
    verify(race_off[0]["raceMode"] == "easy" and race_off[-1]["raceMode"] == "off" and
           "menu.touch.stick" in race_off[-1]["targets"] and
           race_off[-1]["raceLock"] == 45 and race_off[-1]["id"] == "menu.touch.race",
           "reset tuning, return to the original layout, collapse the wheel")
    stick = "focus=menu.touch.stick a wait "
    tuned = walk("stick", stick + "focus=menu.touch.stick.reset a focus=menu.touch.stick.swipe a "
                 "focus=menu.touch.stick.sensitivity a right right a wait")
    verify(tuned[-1]["stickMode"] == "swipe" and tuned[-1]["stickSpeed"] == 110,
           "virtual stick mode and sensitivity")
    reset = walk("stick-reset", stick + "focus=menu.touch.stick.reset a wait", portrait=True)
    verify(reset[0]["stickMode"] == "swipe" and reset[0]["stickSpeed"] == 110 and
           reset[-1]["stickMode"] == "stick" and reset[-1]["stickSpeed"] == 100,
           "profile is saved immediately and can be reset")
    quick = walk("rapid", "rb rb rb lb lb lb wait down down down down down down a a wait", "", rapid=True)
    verify(quick[-4]["id"] == "menu.confirm.cancel" and quick[-1]["id"] == "menu.row.quit",
           "second A must cancel quit")
    layout = walk("layout", "focus=menu.touch.layout a wait focus=menu.touch.layout.u1 a wait b wait b wait",
                  rapid=True, unsaved=True)
    verify(layout[6]["id"] == "menu.touch.confirm.cancel" and layout[-1]["id"] == "menu.touch.layout"
           and "menu.touch.layout.u1" not in layout[-1]["targets"], "cancel and close layout picker")
    pointer = "focus=menu.touch.pointer a wait "
    # Both panels can be left open. A focused layout, even after cancelling
    # an unsaved layout change, must collapse before the touch profile.
    layouts = "focus=menu.touch.layout a wait "
    for name, action in (("title", ""), ("new", "focus=menu.touch.layout.new wait "),
                         ("cancel", "focus=menu.touch.layout.u1 a wait b wait ")):
        path = walk("layout-profile-" + name, pointer + layouts + action + "b wait b wait", unsaved=True)
        steps = [e for e in path if e["key"] == "wait"]
        both, one, none = steps[-3:]
        if name == "cancel":
            verify(steps[-4]["id"] == "menu.touch.confirm.cancel", "unsaved layout defaults to Cancel")
        verify(both["id"] == ("menu.touch.layout.new" if name == "new" else "menu.touch.layout") and
               "menu.touch.layout.u1" in both["targets"] and "menu.touch.pointer.standard" in both["targets"] and
               one["id"] == "menu.touch.layout" and "menu.touch.layout.u1" not in one["targets"] and
               "menu.touch.pointer.standard" in one["targets"] and none["id"] == "menu.touch.pointer" and
               "menu.touch.pointer.standard" not in none["targets"], ("Back follows the layout focus", name))
    for last, first in (("layout", "pointer"), ("pointer", "layout")):
        path = walk("touch-last-" + last, f"touch=menu.touch.{first} wait touch=menu.touch.{last} wait "
                    "b wait b wait", portrait=True)
        _, both, one, none = [e for e in path if e["key"] == "wait"]
        child = {"pointer": "menu.touch.pointer.standard", "layout": "menu.touch.layout.u1"}
        verify(not both["active"] and both["id"] == one["id"] == "menu.touch." + last and
               all(key in both["targets"] for key in child.values()) and
               child[last] not in one["targets"] and child[first] in one["targets"] and
               none["id"] == "menu.touch." + first and child[first] not in none["targets"],
               ("Back follows the last panel opened by touch", last))
    heading = walk("pointer-heading", pointer + "b wait")
    opened, closed = [e for e in heading if e["key"] == "wait"]
    verify("menu.touch.pointer.standard" in opened["targets"] and
           "menu.touch.pointer.standard" not in closed["targets"] and
           opened["id"] == closed["id"] == heading[-1]["id"] == "menu.touch.pointer",
           "Back collapses a freshly opened touch profile")
    handoff = walk("pointer-handoff", "touch=menu.touch.pointer wait b wait", portrait=True)
    touched, returned = [e for e in handoff if e["key"] == "wait"]
    verify(not touched["active"] and "menu.touch.pointer.standard" in touched["targets"] and
           "menu.touch.pointer.standard" not in returned["targets"] and
           returned["id"] == handoff[-1]["id"] == "menu.touch.pointer",
           "Touch opens a profile and controller Back collapses it without leaving the menu")
    strategy = walk("pointer-rts", pointer + "focus=menu.touch.pointer.rts a wait", portrait=True)
    verify(strategy[-1]["pointerStyle"] == "rts" and strategy[-1]["pointerKeep"], "RTS preset and hot switch")
    reading = walk("pointer-novel", pointer + "focus=menu.touch.pointer.novel a wait", portrait=True)
    verify("menu.touch.pointer.up" in reading[-1]["targets"] and reading[-1]["pointerStyle"] == "novel",
           "visual novel exposes individual directions")
    # Rebuilding the menu can clear the ring or leave it on the toolbar row.
    for name, seed in (("outside", "menu.row.deckBar"), ("lost", "")):
        path = walk("pointer-" + name, pointer + "touch=menu.touch.pointer.tap wait "
                    f"focus={seed} b wait focus={seed} b wait")
        before = [e for e in path if e["key"].startswith("focus=")][1:]
        _, picker_open, picker_closed, profile_closed = [e for e in path if e["key"] == "wait"]
        verify([e["id"] for e in before] == [seed, seed] and
               "menu.touch.pointer.tap.enter" in picker_open["targets"] and
               "menu.touch.pointer.tap.enter" not in picker_closed["targets"] and
               picker_closed["id"] == "menu.touch.pointer.tap" and
               "menu.touch.pointer.standard" in picker_closed["targets"] and
               "menu.touch.pointer.standard" not in profile_closed["targets"] and
               profile_closed["id"] == path[-1]["id"] == "menu.touch.pointer",
               f"Back closes the gesture and then the touch profile with {name} focus")
    picker = walk("pointer-picker", pointer + "focus=menu.touch.pointer.tap a wait focus=menu.touch.pointer.tap.enter wait")
    verify(picker[-1]["id"] == "menu.touch.pointer.tap.enter", "open and focus a tap binding")
    rebound = walk("pointer-rebind", pointer + "focus=menu.touch.pointer.tap a wait focus=menu.touch.pointer.tap.enter a wait "
                   "focus=menu.touch.pointer.adjust a wait focus=menu.touch.pointer.holdMS a right right a wait")
    verify(rebound[9]["id"] == "menu.touch.pointer.tap" and rebound[-1]["pointerTap"] == "enter" and
           rebound[-1]["pointerHold"] == 600 and not rebound[-1]["editing"], "action, focus and tuning")
    keys = pointer + "focus=menu.touch.pointer.left a wait focus=menu.touch.pointer.left.keys a wait "
    keypad = walk("pointer-keypad", keys + "focus=menu.touch.pointer.left.modifier17 a wait "
                  "focus=menu.touch.pointer.left.key49 wait", portrait=True)
    verify("menu.touch.pointer.left.key123" in keypad[-1]["targets"] and
           keypad[-1]["id"] == "menu.touch.pointer.left.key49", "key picker includes F12 and focuses 1")
    bound = walk("pointer-keys", keys + "focus=menu.touch.pointer.left.modifier17 a wait "
                 "focus=menu.touch.pointer.left.key49 wait a wait", portrait=True)
    verify(bound[-1]["pointerLeft"] == [17, 49] and bound[-1]["id"] == "menu.touch.pointer.left",
           "custom Ctrl+1 chord and focus")
    swipe = "左划" if args.system_language == "zh-Hans" else "Swipe Left"
    verify(swipe + " · Ctrl + 1" in bound[-1]["pointerHelp"], "gesture help follows custom shortcuts")
    isolated = walk("pointer-crpg", pointer + "focus=menu.touch.pointer.crpg a wait")
    verify(isolated[0]["pointerTap"] == "enter" and isolated[0]["pointerHold"] == 600 and
           isolated[0]["pointerLeft"] == [17, 49] and not isolated[-1]["pointerLeft"] and
           isolated[-1]["pointerTap"] == "left" and isolated[-1]["pointerHold"] == 400, "relaunch and isolation")
    reset = walk("pointer-reset", pointer + "focus=menu.touch.pointer.novel a wait focus=menu.touch.pointer.reset a wait "
                 "focus=menu.touch.pointer.drag a wait focus=menu.touch.pointer.drag.scroll b wait b wait", portrait=True)
    verify(reset[9]["id"] == "menu.touch.pointer.novel" and
           reset[-1]["pointerTap"] == "left" and reset[-1]["pointerHold"] == 500 and
           reset[-4]["id"] == "menu.touch.pointer.drag" and reset[-1]["id"] == "menu.touch.pointer",
           "profile reset and Back dismisses action picker then profile")
    for style in ("cards", "builder", "adventure", "tactics", "action", "survival", "inventory", "custom", "grid"):
        game = walk("pointer-" + style, pointer + f"focus=menu.touch.pointer.{style} a wait", portrait=True)[-1]
        verify(game["pointerStyle"] == style and game["pointerHelp"], ("genre and gesture guide", style))
        if style == "tactics":
            left = "双指左划" if args.system_language == "zh-Hans" else "Two-Finger Swipe Left"
            verify(left + " · Q" in game["pointerHelp"], "the gesture guide distinguishes two-finger swipes")
        if style == "custom" and "menu.touch.pointer.reset" in game["targets"]:
            # A previous preview run may have left a different custom setup.
            walk("pointer-custom-clear", pointer + "focus=menu.touch.pointer.reset a wait", portrait=True)
    verify(game["pointerTap"] == "off" and game["pointerLeft"] == [37], "grid swipes use arrow keys")
    copied = walk("pointer-custom-copy", pointer + "focus=menu.touch.pointer.copy a wait", portrait=True)[-1]
    verify(copied["pointerStyle"] == "custom" and copied["pointerLeft"] == [37] and
           copied["id"] == "menu.touch.pointer.custom", "copy preset into Custom and retain focus")
    restored = walk("pointer-custom-return", pointer + "focus=menu.touch.pointer.grid a wait", portrait=True)
    verify(restored[0]["pointerStyle"] == "custom" and restored[-1]["pointerLeft"] == [37], "copy persists separately")
    replace = pointer + "focus=menu.touch.pointer.rts a wait focus=menu.touch.pointer.copy a wait "
    ask = walk("pointer-custom-question", replace, portrait=True)[-1]
    verify(ask["id"] == "menu.touch.pointer.confirm.cancel", "default to cancelling the replacement")
    cancel_copy = walk("pointer-custom-cancel", replace + "b wait", portrait=True)[-1]
    verify(cancel_copy["id"] == "menu.touch.pointer.copy" and cancel_copy["pointerStyle"] == "rts" and
           "menu.touch.pointer.confirm.cancel" not in cancel_copy["targets"], "Back cancels replacement")
    kept = walk("pointer-custom-kept", pointer + "focus=menu.touch.pointer.custom a wait", portrait=True)[-1]
    verify(kept["pointerLeft"] == [37], "cancellation preserves the previous custom gestures")
    changed = walk("pointer-custom-replace", replace + "right wait a wait", portrait=True)
    verify(changed[-4]["id"] == "menu.touch.pointer.confirm.replace" and
           changed[-1]["pointerStyle"] == "custom" and not changed[-1]["pointerLeft"] and
           changed[-1]["id"] == "menu.touch.pointer.custom", "explicit replacement uses the selected source")
    original = walk("pointer-original", pointer + "focus=menu.touch.pointer.standard a wait")
    verify(original[-1]["pointerStyle"] == "standard" and not original[-1]["pointerKeep"], "original policy")
    for portrait in (False, True):
        # Wrapped English choice rows, e.g. Mouse-look on portrait iPad, add stops.
        last = walk("end-portrait" if portrait else "end", "down " * 30 + "wait", rapid=True, portrait=portrait)[-1]
        verify(last["id"] == "menu.row.speed" and last["frame"][3] > 0, "end of controls")
        if args.screens:
            walk("media-portrait" if portrait else "media-landscape", "wait", "display", portrait=portrait)
    print("In-session controller tests passed")


if __name__ == "__main__":
    main()
