# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Runtime/menu_save.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(__doc__)
app = Path(sys.argv[1]) / "app/Madeira"
library, view, session, hud, values = ((app / f"{name}.swift").read_text() for name in
                                      ("Library", "ContentView", "BCDSessionLive", "BCDHUDLive", "BCDHUDCore"))


def span(src, start, stop):
    i = src.index(start)
    return src[i:src.index(stop, i + len(start))]


def method(src, name):
    return span(src, "    " + name, "\n    }") + "\n    }\n"


# Use the actual entry fields, menu close, profile updates and atomic writer.
swift = "".join(src.partition("\nimport ")[0] + "\n" for src in (library, view, session, hud, values))
swift += "import Foundation\nimport Combine\n"
swift += span(view, "enum ControlAction:", "    /// The four keys") + "}\n"
swift += span(view, "struct TouchControl: Codable", "final class TouchControlsModel:")
swift += span(values, "enum BCDHUDLayout:", "// MARK: - An old setting carries over")
swift += span(library, "struct LibraryEntry: Codable", "    /// What MadeiraConfig.applyGame writes") + "}\n"
swift += "".join(line + "\n" for line in library.splitlines() if line.startswith("extension LibraryEntry: Equatable"))
swift += """
enum ResolutionChoices { static let defaultValue = "1280x720" }
enum DeckDisplayPolicy { static let followPanel = "auto" }
enum DisplayMode: String { case fit }
enum MadeiraConfig { static func flag(_ key: String) -> Bool { true } }
enum GamepadInput { static let keyboardMouseAvailable = true }
enum ControlPresetsModel { static let enabled = true }
@MainActor enum BCDDuoFeatures { static var active = false }
struct Bar { var override: Bool? }
struct Menu { var menu: Int?; func dispose() {} }
struct LibraryController { static let shared = Self(); func configure(enabled: Bool, ownsInput: Bool) {} }
@MainActor final class TouchControlsModel {
    static let shared = TouchControlsModel()
    var controls = [TouchControl](), layoutID: String?, visible = true, sizeScale = 1.0
    // Supply a window change, but use the shipping persistence decisions.
    var deckUsesPreset = false, editing = false, editBaseline = [TouchControl]()
    var deckFit: (stored: [TouchControl], drawn: [TouchControl])?
""" + span(view, "    var deckStoredControls:", "    func deckFitController(") + """
}
@MainActor final class BCDHUDState {
    static let shared = BCDHUDState()
    var setup = BCDHUDSetup(), dirty = false
""" + method(hud, "func save(into entry:") + """
}
@MainActor enum GameRecommendations {
    static var calls = 0, due = false, inserted = false
    static func prepare(_ entry: inout LibraryEntry, new: Bool) {
        if new { inserted = true }
        calls += 1
        if due { entry.fastSync = true; due = false }
    }
}
@main @MainActor final class LibraryModel {
    @Published var entries = [LibraryEntry]()
    var model: LibraryModel { self }
    var menuSource: Menu?, hud = Menu(), desktopHome = false
    var current: UUID?, deckTool: Int?, error: String?, controllerMode: String?, savedLayout: String?
    var controllerBinds = [String: ControlAction](), savedControls = [TouchControl](), deckBar = Bar()
    var performance = false, overlayFields = ["FPS"], fpsMode = 1, opacity = 0.7, padMouseVertical = 1.0
    let displayMode = DisplayMode.fit, url = URL(fileURLWithPath: "library.json")
    var writes = 0, readOnly = false, fail = false
    var file: URL { writes += 1; return fail ? url.appendingPathComponent("child") : url }
""" + span(library, "    private struct Document:", "\n") + "\n"
swift += "".join(line + "\n" for line in library.splitlines() if line.startswith("    private var savedMenu"))
swift += method(session, "private func closeMenuModel(save:")
swift += method(library, "func saveCurrentProfile()")
swift += span(library, "    func save(_ entry: LibraryEntry)", "    func remove(_ id: UUID)")
swift += method(library, "@discardableResult\n    private func persist(")
swift += r"""
    func disk() throws -> LibraryEntry {
        try JSONDecoder().decode(Document.self, from: Data(contentsOf: url)).entries[0]
    }
    func close() { hud.menu = 1; closeMenuModel(save: true) }
    static func main() throws { try LibraryModel().run() }

    func run() throws {
        let nfc = "Caf\u{e9}", nfd = "Cafe\u{301}"
        let controls = TouchControlsModel.shared
        controls.controls = [TouchControl(face: .init(text: nfc))]
        var row = LibraryEntry(title: nfc, relativePath: "Game/A.exe", bits: 64)
        row.metadataChecked = Date(timeIntervalSince1970: 100); row.folderBytes = 456
        entries = [row]; current = row.id
        var publications = 0, errors = 0
        let watch = $entries.dropFirst().sink { _ in publications += 1 }
        defer { watch.cancel() }
        func check(_ name: String, _ w: Int, _ p: Int, _ valid: Bool, calls: Int = 1) {
            let ok = writes == w && publications == p && valid
                && GameRecommendations.calls == calls && !GameRecommendations.inserted
            print(ok ? "PASS" : "FAIL", name, "writes", writes, "published", publications)
            if !ok { errors += 1 }
            writes = 0; publications = 0; GameRecommendations.calls = 0
        }
        close()
        check("first save", 1, 1, try disk().touchControls)
        let before = try Data(contentsOf: url)
        close(); close()
        check("unchanged", 0, 0, try Data(contentsOf: url) == before, calls: 2)
        fpsMode = 3; fail = true; close()
        check("failed write", 1, 0, try disk().fpsMode == 1 && entries[0].fpsMode == 1 && error != nil)
        fail = false; error = nil; close()
        check("retry", 1, 1, try disk().fpsMode == 3)
        GameRecommendations.due = true; close()
        check("recommendation", 1, 1, try disk().fastSync == true)
        row = entries[0]; row.title = nfd; row.folderBytes = 1; row.metadataChecked = nil
        save(row)
        let renamed = try disk()
        check("explicit rename", 1, 1, renamed.title.utf8.elementsEqual(nfd.utf8) && renamed.folderBytes == 456)
        // Clear the old label before pasting its decomposed spelling.
        controls.controls[0].face = nil
        controls.controls[0].face = .init(text: nfd)
        close()
        let edited = try disk()
        check("label spelling", 1, 1, edited.controls?[0].face?.text?.utf8.elementsEqual(nfd.utf8) == true)
        row = edited; row.bits = 32; row.folderBytes = 789; row.graphicsAPI = "D3D11"
        save(row)
        check("metadata refresh", 1, 1, try disk().bits == 32)
        fpsMode = 4; close()
        let fresh = try disk()
        check("current row", 1, 1, fresh.fpsMode == 4 && fresh.bits == 32 && fresh.folderBytes == 789
              && fresh.graphicsAPI == "D3D11" && fresh.title.utf8.elementsEqual(nfd.utf8))
        readOnly = true; close()
        check("read only", 0, 0, error != nil, calls: 0)
        readOnly = false; BCDDuoFeatures.active = true; close()
        check("Duo refresh", 1, 1, try disk().title.utf8.elementsEqual(nfd.utf8))
        BCDDuoFeatures.active = false
        let original = [TouchControl(nx: 0.8, ny: 0.6, action: .pad("A"))]
        controls.deckUsesPreset = true
        controls.layoutID = "builtin.xbox"
        controls.controls = original
        controls.controls[0].ny = 0.75
        controls.deckFit = (original, controls.controls)
        close()
        var fitted = try disk()
        check("preset keeps stored position", 1, 1, fitted.controls == original && fitted.controlLayout == controls.layoutID)
        fitted.controls = nil; fitted.controlLayout = nil
        save(fitted)
        check("back to shared controls", 1, 1, try disk().controls == nil)
        savedControls = original; savedLayout = controls.layoutID
        close()
        check("resize creates no per-game override", 0, 0, try disk().controls == nil)
        controls.editing = true; controls.editBaseline = controls.controls
        controls.controls[0].nx = 0.55
        close()
        let manual = try disk()
        check("manual position detaches preset", 1, 1, manual.controls == controls.controls && manual.controlLayout == nil)
        if errors > 0 { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    source, exe = Path(tmp) / "Menu.swift", Path(tmp) / "menu"
    source.write_text(swift)
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "6", "-parse-as-library",
                    "-j1", "-num-threads", "1", "-whole-module-optimization", source, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=30).returncode)
