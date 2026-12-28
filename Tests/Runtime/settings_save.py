# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Runtime/settings_save.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(__doc__)
app = Path(sys.argv[1]).resolve() / "app/Madeira"
root = Path(__file__).resolve().parents[2]


def span(text, start, stop):
    first = text.index(start)
    return text[first:text.index(stop, first + len(start))]


def source(name):
    return (app / (name + ".swift")).read_text()


# Use the real parser and atomic writers, with a path relative to the test process.
cfg = source("MadeiraConfig")
live = source("BCDSettingsLive")
swift = cfg[:cfg.index("import Foundation")] + live[:live.index("import SwiftUI")]
swift += "import Foundation\nimport Combine\n"
swift += span(cfg, "enum MadeiraConfig {", "    static var documents:")
swift += '    static let url: URL? = URL(fileURLWithPath: "config/bcd.cfg")\n'
# Include the complete reader and its FEX-aware writer after replacing only the URL.
swift += cfg[cfg.index("    static var present:"):] + "\n"

# Keep the factory's peer routing and the three actual arguments passed to Settings.
factory = span(live, "    static func make() -> BCDSettingsBackends {", "\n    }")
swift += "enum BCDLiveKey {\n" + span(live, "    static let desktopSize =", "    static let diagnostics:") + "}\n"
swift += span(source("BCDPostFX"), "enum BCDPostFX {", "    static let presetChoices") + "}\n"
swift += span(source("BCDOrientationLive"), "enum BCDOrientationLive {", "    static var global:") + "}\n"
swift += "extension BCDSettingsBackends {\n" + span(factory, "    static func make()", "memory: BCDMemoryLive()")
swift += span(factory, "graphics: ", ",\n") + ", " + span(factory, "allSettings: ", ", about:") + ")\n    }\n}\n"
editor = span(live, "final class BCDAllSettingsLive:", "\n}")
swift += "@MainActor final class BCDAllSettingsLive {\n    let catalogKeys = ConfigCatalog.keys\n"
swift += span(editor, "    @Published private(set) var values", "    private static func entry(")
swift += editor[editor.index("    func set("):] + "\n}\n"

# Keep the button handlers, omitting only the UIKit keyboard dismissal.
page = source("BCDSettingsAll")
swift += span(source("BCDSettingsCore"), "enum BCDSettingsText {", "    static func matches(") + "}\n"
swift += span(source("BCDSettings"), "struct BCDSettingsConfirm:", "\n}") + "\n}\n"
reset = span(page, "    private func confirmReset()", "\n    }")
swift += "extension Page {\n" + "\n".join(line for line in reset.splitlines() if "UIApplication." not in line)
swift += "\n    }\n" + span(page, "    private func valid(_ key:", "\n}") + "\n}\n"
swift += Path(__file__).with_name("SettingsSave.swift").read_text()

with tempfile.TemporaryDirectory(prefix="settings-save-") as tmp:
    check, exe = Path(tmp) / "Check.swift", Path(tmp) / "check"
    check.write_text(swift)
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", check, root / "Core/DeckLanguage.swift",
                    root / "Core/DeckMetalBackend.swift",
                    root / "App/Integration/DeckFEXOptions.swift", "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=15).returncode)
