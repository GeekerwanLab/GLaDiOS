# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Offline macOS check: python3 -B Tests/Runtime/library_focus.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(f"Usage: {sys.argv[0]} <restored-source-root>")

base = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]) / "app/Madeira"


def span(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i)]


# Use the same hardware-free registration and input paths as home_focus.py.
src = (app / "BCDFocus.swift").read_text()
focus = src[:src.index("import ")] + "import SwiftUI\n"
focus += span(src, "enum BCDMove {", "enum BCDRailPosition {")
focus += span(src, "@MainActor final class BCDFocus:", "    var enabled = true {")
focus += "    var enabled = true\n    var steer: ((BCDMove) -> Bool)?\n"
focus += span(src, "    // MARK: Registration", "    // MARK: Controllers") + "}\n"
model = (app / "BCDStore.swift").read_text().split("struct BCDDownload:")[0]
view = (base / "App/Views/DeckLibrary.swift").read_text()
check = Path(__file__).with_name("LibraryFocus.swift").read_text()
root = (base / "App/Views/DeckRoot.swift").read_text()
check += "\nextension DeckNavigation {\n"
check += span(root, "    func closeSettings(", "\n    }") + "\n    }\n}\n"
check += "\nextension LibraryFocus {\n"
check += span(view, "    @inline(never) private func gameAction(", "    private func updateSearch(")
# Extract only the grid methods, regardless of which SwiftUI view comes next.
for method in ("setGrid", "restoreGridFocus"):
    check += span(view, f"    private func {method}(", "\n    }") + "\n    }\n"
check += "}\n"

with tempfile.TemporaryDirectory() as work:
    d = Path(work)
    (d / "Focus.swift").write_text(focus)
    (d / "Model.swift").write_text(model)
    (d / "Check.swift").write_text(check)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
        "-j", "1", "-num-threads", "1", "-whole-module-optimization",
        d / "Focus.swift", d / "Model.swift", d / "Check.swift",
        base / "Core/DeckLanguage.swift", base / "Core/DeckFocusLayout.swift",
        base / "Core/DeckCatalog.swift", base / "Core/DeckCollections.swift",
        base / "App/Integration/DeckHub.swift", base / "App/Integration/DeckShellRoute.swift",
        "-o", d / "check",
    ], check=True)
    failures = [language for language in ("en", "zh-Hans")
                if subprocess.run([d / "check", "-AppleLanguages", f"({language})"]).returncode]
    if failures:
        raise SystemExit("Library focus regression: " + ", ".join(failures))
