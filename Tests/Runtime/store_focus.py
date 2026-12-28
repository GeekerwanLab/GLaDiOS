# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Offline macOS check: python3 -B Tests/Runtime/store_focus.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(f"Usage: {sys.argv[0]} <restored-source-root>")

base = Path(__file__).resolve().parents[2]
ref = Path(sys.argv[1]) / "app/Madeira/BCDFocus.swift"


def span(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i)]


# Same hardware-free focus implementation and shell fixtures as home_focus.py.
src = ref.read_text()
focus = src[:src.index("import ")] + "import SwiftUI\n"
focus += span(src, "enum BCDMove {", "enum BCDRailPosition {")
focus += span(src, "@MainActor final class BCDFocus:", "    var enabled = true {")
focus += "    var enabled = true\n    var steer: ((BCDMove) -> Bool)?\n"
focus += span(src, "    // MARK: Registration", "    // MARK: Controllers") + "}\n"
focus += span(src, "private struct DeckFocusPlacement:", "    /// A scroll target for the controller") + "}\n"
support = Path(__file__).with_name("HomeFocus.swift").read_text().split("struct DeckAction: View {")[0]

# Mount the actual store, including its task and navigation lifecycle. Replace
# iOS-only presentation, artwork and all requests with controlled local events.
view = (base / "App/Views/DeckStore.swift").read_text()
view = view.replace(".textInputAutocapitalization(.never)", "")
view = view.replace("DeckShopClient.shared.load", "Replies.load")
view = view.replace(".scrollDismissesKeyboard(.interactively)",
                    ".background(PullProbe().equatable()).scrollDismissesKeyboard(.interactively)")
assert "DeckShopClient" not in view
view = view.replace(span(view, "        .bcdGamePage(", "        #if IDECK_PREVIEW"),
                    "        .onAppear { Self.live = self }\n")
row = (base / "App/Views/DeckShopRow.swift").read_text()
kit = (base / "App/Views/DeckKit.swift").read_text()
for declaration in ("enum DeckInk {", "struct DeckFilterLabel: View {"):
    view += span(kit, declaration, "\n}") + "\n}\n"
view += row[row.index("struct DeckShopRow: View {"):]
view += Path(__file__).with_name("StoreFocus.swift").read_text()

with tempfile.TemporaryDirectory() as work:
    d = Path(work)
    (d / "Focus.swift").write_text(focus)
    (d / "Support.swift").write_text(support)
    (d / "Store.swift").write_text(view)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
        "-j", "1", "-num-threads", "1", "-whole-module-optimization",
        d / "Focus.swift", d / "Support.swift", d / "Store.swift", base / "Core/DeckFocusLayout.swift",
        base / "App/Integration/DeckShellRoute.swift", base / "Core/DeckPalette.swift",
        base / "Core/DeckLanguage.swift", base / "Core/DeckShop.swift", "-o", d / "check",
    ], check=True)
    sys.exit(subprocess.run([d / "check"]).returncode)
