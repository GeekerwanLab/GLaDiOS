"""Use GLaDiOS's existing game controls in the standalone Xcode target.

Only the platform-independent parts of the pinned touch library are needed.
Do not pull in the Windows client, engine, or a previous app installation.
"""
from pathlib import Path
import shutil
import sys
import tarfile

from game import ROOT

sys.path.insert(0, str(ROOT / "Tools/Build"))
import fetch_inputs
import touch_controls

SHARED = ("Core/DeckLanguage.swift", "Core/DeckPalette.swift", "App/Views/DeckKit.swift",
          "App/Views/DeckPlayBar.swift", "Core/DeckSessionLayout.swift", "Core/DeckPadLayout.swift",
          "Core/DeckDisplayPolicy.swift", "Core/DeckMacInput.swift", "Core/DeckStick.swift",
          "Core/DeckPointer.swift", "App/Integration/DeckPointerInput.swift", "App/Views/DeckPointerSettings.swift",
          "Core/DeckCRPG.swift", "App/Views/DeckCRPGControls.swift",
          "Core/DeckPadRoster.swift", "App/Integration/DeckPhysicalPad.swift",
          "Core/DeckRacing.swift", "Core/DeckRaceLayout.swift", "App/Integration/DeckRaceInput.swift",
          "App/Views/DeckRaceSettings.swift", "App/Views/DeckRaceOverlay.swift",
          "App/Integration/DeckPadSurface.swift", "App/Views/DeckStickSettings.swift")

# Preserve each source's notices. Exact boundary checks are intentional:
# never ship the desktop play bar or a second controls window in this app.
SECTIONS = {
    "TouchGamepad": (None, None),
    "BCDFloatingStick": (None, None),
    "BCDTouchCore": (None, None),
    "BCDTouchLook": (None, None),
    "BCDTouchLookViews": (None, "@MainActor final class BCDTouchLookModel:"),
    "BCDTouchControls": (None, "// MARK: - The bar over a game outside the library"),
    "BCDTouchLayouts": ("enum BCDTouchHaptic {", "struct BCDTouchPanelBackground:"),
    "TouchControlPresets": (None, "// MARK: - More built-in layouts"),
    "BCDTouchLive": ("extension BCDTouchAction {", "// MARK: - Input and edits"),
    "ContentView": ("enum ControlAction: Codable,", "final class TouchControlsModel:"),
}


def swift_files(out: Path) -> list[Path]:
    return ([ROOT / f for f in SHARED] +
            [out / "Touch" / f"{name}.swift" for name in SECTIONS] +
            [ROOT / "Runtime/MacLab" / f for f in ("DeckSession.swift", "DeckTouch.swift")])


def extract(name: str, code: str) -> str:
    begin, end = SECTIONS[name]
    if any(marker and code.count(marker) != 1 for marker in (begin, end)):
        raise ValueError(f"{name} 的控件接口已变化。")
    if end:
        code = code[:code.index(end)]
    if begin:
        notices = code[:code.index("import ")]
        code = notices + "import SwiftUI\nimport UIKit\n\n" + code[code.index(begin):]
    if name == "TouchGamepad":
        code = touch_controls.pad_state(code)
    if name == "TouchControlPresets":
        code = touch_controls.controller_preset(code)
    if name == "BCDTouchControls":
        code = touch_controls.layer(code)
    if name == "BCDTouchLookViews":
        code = touch_controls.paint(code)
    return "// GLaDiOS, 2026-12-24. Shared play controls, isolated from the Windows host.\n" + code.rstrip() + "\n"


def prepare(out: Path, guest: Path, cache: Path = fetch_inputs.CACHE) -> None:
    path = cache / fetch_inputs.SOURCE
    if not path.exists() and not path.is_symlink():
        cache.mkdir(parents=True, exist_ok=True, mode=0o700)
        fetch_inputs._fetch(path, fetch_inputs.SOURCE_SHA256, False)
    fetch_inputs._verify(path, fetch_inputs.SOURCE_SHA256)
    touch = out / "Touch"
    touch.mkdir()
    names = {f"bcd-0.1.1023/app/Madeira/{name}.swift": name for name in SECTIONS}
    with tarfile.open(path, "r|xz") as archive:
        for item in archive:
            if item.name not in names:
                continue
            if not item.isfile() or not 0 < item.size < 2 << 20:
                raise ValueError("无效的控件源文件。")
            name = names.pop(item.name)
            with archive.extractfile(item) as source:
                code = extract(name, source.read().decode())
            (touch / f"{name}.swift").write_text(code)
            if not names:
                break
    if names:
        raise ValueError("控件源码不完整，未生成测试应用。")
    for name in ("LICENSE", "LICENSE-BCD.md", "LICENSE-EXCEPTION.md", "THIRD-PARTY-NOTICES.md"):
        src = ROOT / name if (ROOT / name).is_file() else ROOT / "legal" / name
        shutil.copyfile(src, guest / name)
