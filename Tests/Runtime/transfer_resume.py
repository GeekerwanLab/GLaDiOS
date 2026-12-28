#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the download confirmation handlers with a deliberately stale panel and in-memory queues."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]) / "app/Madeira"


def block(unit, start, end="\n}"):
    source = (app / (unit + ".swift")).read_text()
    first = source.index(start)
    return source[first:source.index(end, first) + len(end)] + "\n"


# Exercise the same row shape, command and storefront ID parsers as the app.
model = "import Foundation\n"
model += block("BCDStore", "struct BCDDownload:")
model += block("BCDDownloadsView", "enum BCDDownloadButton:")
model += block("BCDLiveStore", "enum BCDLiveID {")
model += "enum BCDLiveStore {\n"
for store, parser in [("EA", "eaGame"), ("Amazon", "amazonGame"), ("GOG", "gogProduct")]:
    model += block(f"BCD{store}/BCDLiveStore{store}", f"    static func {parser}(", "\n    }")
model += "}\nenum BCDGOGCatalog {\n"
model += block("BCDGOG/BCDGOGCatalog", "    static func validID(", "\n")
model += "}\nenum BCDEpicCatalog {\n"
model += block("BCDEpic/BCDEpicCatalog", "    private static func isName(", "\n    }")
model += block("BCDEpic/BCDEpicCatalog", "    static func validAppName(", "\n")
model += "}\nenum BCDEpicRules {\n"
model += block("BCDEpic/BCDEpicRules", "    static func claimedApp(", "\n    }")
model += "}\n"

view = (root / "App/Views/DeckTransfers.swift").read_text()
row = view[view.index("private struct DeckTransferRow:"):]
command = next(line for line in row.splitlines() if "private var command:" in line)
handlers = row[row.index("    private func ask()"):]
fixture = Path(__file__).with_name("TransferResume.swift").read_text()
with tempfile.TemporaryDirectory(prefix="deck-resume-") as tmp:
    tests, exe = Path(tmp) / "Actions.swift", Path(tmp) / "resume"
    tests.write_text(model + fixture + "\nextension Row {\n" + command + "\n" + handlers)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", tests,
                    root / "Core/DeckLanguage.swift", root / "App/Integration/DeckTransferQueue.swift", "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=30)
