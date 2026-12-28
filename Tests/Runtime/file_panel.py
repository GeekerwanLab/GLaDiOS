# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Reappear with the same file panel after a batch completes on a different tab."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def panel_source():
    panel = (ROOT / "App/Views/DeckFilePanel.swift").read_text()
    start = panel.index("        .task")
    lifecycle = panel[start:panel.index("        .tint(DeckInk.active)", start)]
    fixture = Path(__file__).with_name("FilePanel.swift.in").read_text()
    start = panel.index("private struct FileCount {")
    count = panel[start:panel.index("\n}", start) + 2]
    return fixture.replace("        // APPEARANCE\n", lifecycle) + "\n" + count + "\n"


def check(trace):
    steps = trace.splitlines()
    visible = [line for line in steps if line.startswith("visible-again ")]
    away = [line for line in steps if line.startswith("written-while-away ")]
    if len(visible) != 1 or len(away) != 1:
        raise AssertionError(trace)
    expected = away[0].replace("written-while-away count 1 same-model true open false",
                               "visible-again count 2 same-model true open true")
    if (visible[0] != expected or "reads 3 path child feedback -" in expected or
            "reads 3 path child feedback " not in expected or
            not expected.endswith('query fresh rows ["fresh.dat"]')):
        raise AssertionError(trace)


def main():
    with tempfile.TemporaryDirectory() as directory:
        out = Path(directory)
        source = out / "FilePanel.swift"
        source.write_text(panel_source())
        files = [ROOT / "Core" / f"DeckFile{kind}.swift" for kind in ("Root", "Batch", "Changes", "Filter")]
        files += [ROOT / "App/Integration" / f"DeckFile{kind}.swift" for kind in ("Inbox", "Model")]
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-j1",
                        "-whole-module-optimization", *files, ROOT / "Core/DeckLanguage.swift", source, "-o", out / "probe"], check=True)
        for language in ("zh-Hans", "en"):
            check(subprocess.check_output([out / "probe", out, "-GLaDiOS.interfaceLanguage", language],
                                          text=True, timeout=90))


if __name__ == "__main__":
    main()
