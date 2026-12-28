# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Use the shipping Swift overlays with an offline instance of DeckInputTarget."""


def add(root, app, obj, sources, write):
    preview = obj / "BCDPreviewApp.swift"
    text = preview.read_text()
    anchor = "                    DeckFocusWalk.start(focus, store:store)"
    assert text.count(anchor) == 1
    write(preview, text.replace(anchor, anchor + "\n                    DeckMacPreview.start(store)").encode())
    for name, begin, end in (
        ("ContentView", "enum ControlAction: Codable,", "final class TouchControlsModel:"),
        ("BCDTouchLive", "extension BCDTouchAction {", "// MARK: - Input and edits"),
        ("TouchControlPresets", None, "// MARK: - More built-in layouts"),
    ):
        source = (app / (name + ".swift")).read_text()
        assert source.count(end) == 1
        source = source[:source.index(end)]
        if begin:
            assert source.count(begin) == 1
            source = source[:source.index("import ")] + "import SwiftUI\nimport UIKit\n" + source[source.index(begin):]
        out = obj / ("Mac" + name + ".swift")
        write(out, source.encode())
        sources.append(out)
    sources.append(app / "TouchGamepad.swift")
    lab = root / "Runtime/MacLab"
    sources.extend([lab / "DeckSession.swift", lab / "DeckTouch.swift"])
    header = obj / "MacSession.h"
    write(header, b'#import "Adapters/DeckLaunchScene.h"\n')
    return ["-D", "DECK_MAC_PREVIEW", "-I", lab, "-import-objc-header", header]
