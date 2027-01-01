# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Controls/layout_edit.py <restored-source-root>."""
import ast
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]).resolve() / "app/Madeira"
view, presets, library = ((app / f"{name}.swift").read_text()
                          for name in ("ContentView", "TouchControlPresets", "Library"))


# Test the restored engine, including the live backend omitted by the preview.
for unit in ("BCDSettingsSections", "BCDSettingsLive", "TouchControlPresets", "BCDControlShareLive", "BCDControlShareCore"):
    source = (app / (unit + ".swift")).read_text()
    for token in ('id("share-layout")', 'id("import-layout")', 'canShareLayouts', 'func shareLayout(',
                  'func importLayout', 'enum BCDControlShare', 'struct BCDControlShare'):
        if token in source:
            raise AssertionError(f"Unexpected layout file exchange in {unit}: {token}")


def span(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i + len(start))]


def method(src, name):
    start = src.rindex("\n", 0, src.index("func " + name + "("))
    return src[start:src.index("\n    }", start)] + "\n    }\n"


# Keep the editor's didSet, the custom layout store and its actual atomic writer.
swift = """import Foundation
import CoreGraphics
struct DeckPadHitMap { mutating func invalidate() {} }
struct DeckRacePreferences { static let windows = Self(); func turnOff() {} }
"""
swift += span((app / "TouchGamepad.swift").read_text(), "struct GamepadSample:", "struct TouchGamepadState {")
swift += span(view, "enum ControlAction: Codable,", "    static func diameter(") + """
    var loading = false, writes = 0
    func save(afterSwitch: Bool = false) { if !loading { writes += 1 } }
}
"""
swift = swift.replace(": ObservableObject {", " {").replace("@Published ", "")
layouts = (app / "BCDTouchLayouts.swift").read_text()
preview = app.parent / "BCDPreview/BCDTouchPreview.swift"
preview_check = ""
if preview.is_file():
    # Replay the simulator's ordered replacement table without importing its build script.
    script = Path(__file__).resolve().parents[2] / "Tools/Build/simulator.py"
    table = next(loop.iter for loop in ast.parse(script.read_text()).body if isinstance(loop, ast.For)
                 and isinstance(loop.target, ast.Tuple) and loop.target.elts[0].id == "source_name")
    sample = preview.read_text()
    for unit, old, new in ast.literal_eval(table):
        if unit == "BCDTouchPreview":
            assert sample.count(old) == 1
            sample = sample.replace(old, new)
    start = sample.rindex("\n", 0, sample.index("func chooseLayout("))
    swift += span(layouts, "struct BCDTouchLayouts:", "// MARK: - The list") + """
@MainActor final class BCDTouchPreviewModel: BCDTouchLayoutActions {
    var layouts = BCDTouchLayouts(), items = [1], baseline = [1]
""" + method(sample, "saveAsNewLayout") + sample[start:sample.index("    func setVisible(", start)] + "}\n"
    preview_check = """
        let preview = BCDTouchPreviewModel()
        let actions: BCDTouchLayoutActions = preview
        preview.layouts.entries = [.init(id: "u1", name: "Sample", builtIn: false)]
        preview.layouts.unsaved = true
        precondition(actions.chooseLayout("u1", keepCurrentFirst: false))
        precondition(preview.layouts.activeID == "u1" && !preview.layouts.unsaved)
        precondition(actions.newLayout(keepCurrentFirst: true))
        precondition(preview.layouts.entries.count == 2 && preview.layouts.activeID == preview.layouts.entries.last?.id)
        precondition(preview.items.isEmpty && preview.baseline.isEmpty)
"""

swift += span(presets, "struct ControlPreset: Codable", "enum TouchLayoutKind:")
swift += span(presets, "struct ControlPresetStore: Equatable", "// MARK: - Persistence and overlay actions") + """
final class ControlPresetsModel {
    static let shared = ControlPresetsModel(), enabled = true
    static var accesses = 0
    static var url: URL { accesses += 1; return URL(fileURLWithPath: "data/layout.json") }
""" + span(presets, "    @Published private(set) var store", "    private static var url:").replace("@Published ", "")
for name in ("log", "persist", "keepCurrent", "createLayout", "editingEnded", "syncSharedLayoutToGames"):
    swift += method(presets, name)

# Keep both picker actions and their completion signal. Screen geometry is irrelevant here.
live = (app / "BCDTouchLive.swift").read_text()
swift += """
    static func currentScreen() -> Int { 0 }
    func load(_ id: String, screen: Int) { TouchControlsModel.shared.layoutID = id }
}
final class Picker {
    enum Then { case choose(String), create }
    var actions: Picker { self }
    var question: Bool? = true
    var done: ((Bool) -> Void)?
    let model = TouchControlsModel.shared, presets = ControlPresetsModel.shared
    func pauseEdit() { model.editing = false }
    func profileChanged() {}
    func keep(_ then: Then) { perform(then, keep: true) }
""" + method(live, "chooseLayout") + method(live, "newLayout")
swift += method(layouts, "perform")

# Run two games against the same restored screen. No overlay or game is launched.
swift += """
}
struct Entry { var controls: [TouchControl]?, controlLayout: String? }
@main final class LibraryModel {
    static let shared = LibraryModel()
    var current: Int? = 1, entries: [Entry] = []
    func save(_ entry: Entry) { precondition(current == nil && entries.count == 1); entries[0] = entry }
    static func play(_ edit: TouchControl? = nil) {
        let controls = TouchControlsModel.shared, entry = Entry()
        var savedControls: [TouchControl], savedLayout: String?, savedVisible: Bool, savedSize: Double
""" + span(library, "        savedControls = controls.deckStoredControls;", "        controls.visible = entry.touchControls") + """
        controls.editing = true
        if let edit { controls.controls = [edit] }
""" + span(library, "        controls.editing = false; controls.selected = nil", "        quitRequestedAt = nil;") + """
    }
    static func checkControllerFit() {
        let m = TouchControlsModel.shared
        let stored = ControlPresetLayout.xbox(for: .referencePhone)
        let portrait = DeckPadLayout(width: 393, height: 852, top: 59, bottom: 34)
        let tablet = DeckPadLayout(width: 1376, height: 1032, top: 24, bottom: 20)
        let full = ControlPresetLayout.xboxID, left = ControlPresetLayout.Arrangement.leftHanded.id
        m.controls = stored
        m.layoutID = full
        let writes = m.writes
        m.deckFitController(portrait)
        let upright = m.controls
        precondition(upright != stored && m.deckStoredControls == stored)
        precondition(zip(stored, upright).allSatisfy { $0.id == $1.id && $0.action == $1.action })
        m.editing = true
        m.deckFitController(tablet)
        precondition(m.controls != upright && m.controls == m.editBaseline && m.deckStoredControls == stored)
        m.editing = false
        precondition(m.layoutID == full && m.writes == writes)
        let wide = m.controls
        m.editing = true
        m.controls[0].nx = 0.25
        let edit = m.controls
        m.deckFitController(portrait)
        precondition(m.controls == edit && m.deckStoredLayout == nil && m.deckStoredControls == edit)
        m.controls = m.editBaseline
        m.deckFitController(portrait)
        precondition(m.controls == upright && m.deckStoredLayout == full)
        m.editing = false
        shared.current = nil
        shared.entries = [Entry(controls: stored, controlLayout: full)]
        m.editing = true
        m.controls[0].nx = 0.25
        let custom = m.controls
        m.editing = false
        precondition(m.layoutID == nil && shared.entries[0].controls == nil)
        m.deckFitController(tablet)
        precondition(m.controls == custom)
        shared.current = 1
        shared.entries = []
        m.layoutID = "user-layout"
        m.deckFitController(tablet)
        precondition(m.controls == custom)
        m.controls = stored
        m.layoutID = left
        m.deckFitController(tablet)
        let leftByName = Dictionary(uniqueKeysWithValues: m.controls.map { ($0.action.padName!, $0) })
        let opposite = ["D←": "D→", "D→": "D←"]
        precondition(leftByName["D←"]!.nx < leftByName["D→"]!.nx)
        for c in wide {
            let name = c.action.padName!
            let mirror = leftByName[opposite[name] ?? name]!
            precondition(abs(c.nx + mirror.nx - 1) < 1e-6 && c.ny == mirror.ny)
        }
        precondition(m.deckStoredControls == stored)
        m.controls[0].locked = true
        let locked = m.controls
        m.deckFitController(portrait)
        precondition(m.controls == locked)
        m.layoutID = nil
        m.controls = []
        print("PASS controller reflow, stored coordinates, mirrored preset, edits and revert")
    }
    @MainActor static func main() throws {
        precondition(DeckLanguage.current.rawValue == CommandLine.arguments[1])
        print("Layout editor", DeckLanguage.current.rawValue)
        checkControllerFit()
""" + preview_check + """        let screen = TouchControlsModel.shared, presets = ControlPresetsModel.shared
        let file = ControlPresetsModel.url, folder = file.deletingLastPathComponent()
        let fm = FileManager.default, backup = URL(fileURLWithPath: "backup")
        let a = TouchControl(nx: 0.25), b = TouchControl(nx: 0.75), c = TouchControl(nx: 0.625)
        screen.controls = [TouchControl(action: .pad("A"))]
        precondition(screen.deckHasPad)
        screen.controls = [a]
        precondition(!screen.deckHasPad)
        precondition(presets.keepCurrent())
        func disk() throws -> [TouchControl] {
            try ControlPresetStore.decoded(Data(contentsOf: file)).user[0].controls
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        play()
        let initial = (try? disk()) == [a]
        play(b)
        let saved = try disk()
        precondition(saved == [b] && screen.controls == [a])
        play()
        let unchanged = try disk() == [b]
        try fm.moveItem(at: folder, to: backup)
        play(c)
        try fm.moveItem(at: backup, to: folder)
        precondition(presets.store.user[0].controls == [c] && screen.controls == [a])
        play()
        let retried = try disk() == [c]
        // The next editor can show controls with no layout association.
        try fm.moveItem(at: folder, to: backup)
        play(b)
        try fm.moveItem(at: backup, to: folder)
        screen.layoutID = nil
        play()
        let unlinked = try disk() == [b]
        print("unchanged", unchanged, "retried", retried, "unlinked", unlinked)
        // A failed edit must not replace a changed file, even on a different game's exit.
        let prior = try Data(contentsOf: file), id = presets.store.user[0].id
        screen.layoutID = id
        try fm.moveItem(at: folder, to: backup)
        play(c)
        try fm.moveItem(at: backup, to: folder)
        screen.layoutID = nil
        var protected = true
        for change in ["append", "replace", "remove"] {
            var other = try ControlPresetStore.decoded(prior)
            if change == "replace" { _ = other.overwrite(id: id, controls: [a]) }
            if change == "remove" { _ = other.delete(id: id) }
            _ = other.save(name: "Extra", controls: [a], newID: { "EXT" })
            let external = try other.encoded()
            try external.write(to: file, options: .atomic)
            play()
            let bytes = try Data(contentsOf: file)
            if bytes != external || presets.store.preset(id)?.controls != [c] { protected = false }
        }
        try prior.write(to: file, options: .atomic)
        play()
        let resumed = try disk() == [c]

        // Clear and retype a canonically equivalent label on the same control.
        screen.layoutID = id
        var labelled = b
        labelled.face = .init(text: "Caf\\u{e9}")
        play(labelled)
        screen.controls = [labelled]
        shared.current = nil
        shared.entries = [Entry(controls: screen.controls, controlLayout: nil)]
        screen.editing = true
        screen.controls = [b]
        let typed = "Cafe\\u{301}"
        labelled.face = .init(text: typed)
        screen.controls = [labelled]
        screen.editing = false
        let exact = try disk()[0].face?.text?.utf8.elementsEqual(typed.utf8) == true
        let kept = shared.entries[0].controls?.first?.nx == b.nx
        // A real move still resets an unlinked game profile matching the old layout.
        shared.entries = [Entry(controls: screen.controls, controlLayout: nil)]
        screen.editing = true
        screen.controls[0].nx = 0.50
        screen.editing = false
        let reset = shared.entries[0].controls == nil
        shared.current = 1
        print("kept", kept, "reset", reset)

        screen.layoutID = nil
        // Rejecting a proposal needs a version check next time, not an automatic save.
        let beforeKeep = try Data(contentsOf: file)
        var external = try ControlPresetStore.decoded(beforeKeep)
        _ = external.save(name: "Extra", controls: [a], newID: { "EXT" })
        let appended = try external.encoded()
        func rejectedKeep() -> Bool { !presets.keepCurrent(requireWrite: true) }
        try fm.moveItem(at: folder, to: backup)
        let rejected = rejectedKeep()
        try fm.moveItem(at: backup, to: folder)
        let accesses = ControlPresetsModel.accesses
        play()
        let idle = ControlPresetsModel.accesses == accesses
        try appended.write(to: file, options: .atomic)
        let blocked = rejectedKeep() && presets.store.user.count == 1
        let intact = try Data(contentsOf: file) == appended

        // An accepted edit hitting the same conflict must stay pending until restoration.
        screen.layoutID = id
        play(c)
        let deferred = try Data(contentsOf: file) == appended && presets.store.preset(id)?.controls == [c]
        try beforeKeep.write(to: file, options: .atomic)
        screen.layoutID = nil
        play()
        let recovered = try disk() == [c]
        print("rejected", rejected, "idle", idle, "blocked", blocked, "intact", intact, "deferred", deferred, "recovered", recovered)

        let picker = Picker()
        var callbacks: [Bool] = []
        picker.done = { callbacks.append($0) }
        try fm.moveItem(at: folder, to: backup)
        picker.keep(.choose(id))
        picker.keep(.create)
        let refused = callbacks.isEmpty && picker.question != nil && !screen.editing && screen.layoutID == nil
        try fm.moveItem(at: backup, to: folder)
        let beforeRetry = try Data(contentsOf: file)
        _ = external.delete(id: id)
        let removed = try external.encoded()
        try removed.write(to: file, options: .atomic)
        picker.keep(.choose(id))
        let retained = try Data(contentsOf: file) == removed
        try fm.moveItem(at: file, to: backup)
        picker.keep(.create)
        let missing = !fm.fileExists(atPath: file.path) && callbacks.isEmpty && picker.question != nil
        try beforeRetry.write(to: file, options: .atomic)
        print("retained", retained, "missing", missing)
        picker.keep(.create)
        let opened = callbacks == [true] && picker.question == nil && screen.editing
        print("initial", initial, "protected", protected, "resumed", resumed, "exact", exact, "refused", refused, "opened", opened)
        if ![rejected, idle, blocked, intact, deferred, recovered, retained, missing].allSatisfy({ $0 }) { exit(1) }
        if ![initial, unchanged, retried, unlinked, protected, resumed, exact, kept, reset, refused, opened].allSatisfy({ $0 }) { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="layout-edit-") as tmp:
    src, exe = Path(tmp) / "Layout.swift", Path(tmp) / "layout"
    src.write_text(swift)
    core = Path(__file__).resolve().parents[2] / "Core"
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", src, core / "DeckPadLayout.swift", core / "DeckLanguage.swift",
                    "-o", exe], check=True)
    for language in ("en", "zh-Hans"):
        folder = Path(tmp) / language
        folder.mkdir()
        subprocess.run([exe, language, "-AppleLanguages", f"({language})"], cwd=folder, timeout=15, check=True)
