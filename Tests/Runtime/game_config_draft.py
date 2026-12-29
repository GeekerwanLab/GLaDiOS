#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Test a restored editor. Optionally pass DeckLanguage.swift after the restored root."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
page = (app / "BCDGamePage.swift").read_text()
live = (app / "BCDGamePageLive.swift").read_text()
profiles = (app / "GameProfiles.swift").read_text()


def between(source, start, end):
    first = source.index(start) + len(start)
    return source[first:source.index(end, first)]


def span(source, start, end):
    return start + between(source, start, end)


def action(source, name):
    header = f"func {name}() {{"
    return "    " + header + between(source, "private " + header, "\n    }") + "\n    }\n"


editor = between(page, "private struct BCDGameConfigPage: View {", "\n}")
state = "\n".join(line.replace("@State ", "") for line in editor.splitlines() if "@State private var" in line)
appear = between(editor, "        .onAppear {", "\n        }")
change = between(editor, "TextEditor(text: Binding(get: { draft }, set: { text in", "\n            }))")
if ".onChange(of: draft)" in editor:
    raise AssertionError("A delayed draft observer can undo Cancel")
# Keep the real config accessors, blocking just the write/delete for a failed attempt.
profile = span(profiles, "    var text: String {", "    /// key -> value")
profile = profile.replace("nonmutating set {", "nonmutating set {\n            Self.writes += 1\n            if Self.reject { return }")
if "Text(verbatim: BCDGameText.configSaveFailure)" not in editor:
    raise AssertionError("An open failure must follow the app language")
fixture = """
import Foundation
typealias BCDGame = Int
enum Action: Equatable { case saveConfig(String), reloadConfig(UUID, request: UUID) }
typealias BCDGameAction = Action
""" + span(page, "struct BCDGameQuestion:", "extension BCDGameAction {") + \
    span(page, "struct BCDGamePending:", "/// The page's state that is not layout:") + \
    span(page, "enum BCDConfigSource:", "    static func saves(") + \
    span(page, "    static func settings(_ count:", "    static func storeLine(") + \
    span(page, "    static func configCount(_ text:", "\n    }") + """
    }
}
@MainActor protocol BCDGameDetailBackend: AnyObject {
""" + span(page, "    func configText(for game:", "    /// Find on Steam:") + """
}
""" + span(page, "extension BCDGameDetailBackend {", "    func knownStoreGames(") + """
}
struct Entry { var id = 1, windowsPath = "sample.cfg" }
typealias LibraryEntry = Entry
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var entries = [Entry()]
    var reject = false
    func save(_ entry: Entry) { fatalError() }
    func saveEditedConfig(_ entry: Entry) -> Bool { !reject && entries.contains { $0.id == entry.id } }
}
@MainActor struct GameProfile {
    static var reject = false
    static var writes = 0
    let windowsPath: String
    var url: URL? { URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(windowsPath) }
""" + profile + """
}
@MainActor final class Live: BCDGameDetailBackend {
    func entry(for game: BCDGame) -> Entry? { LibraryModel.shared.entries.first }
""" + span(live, "    func configText(for game:", "    func knownStoreGames(") + """
}
@MainActor final class Model: BCDGameDetailBackend {
    var pending: BCDGamePending?
    var deckSearchReturn: String? = "find.config"
    var deckSearchQuery = "config"
    var deckSearchEditing: Bool? = false
    var game: BCDGame? = 1
""" + span(page, "    var configDraft: String?", "    let gameID: String").replace("@Published ", "") + """
    var messages: [String: String] = [:]
    var disk: Live?
    var backend: (any BCDGameDetailBackend)? {
        if let disk { return disk }
        return self
    }
    var saved: String
    var reads = 0
    var writes: [String] = []
    init(_ saved: String) { self.saved = saved }
    func configText(for game: Int) -> String? {
        reads += 1
        return saved
    }
    func saveConfig(_ value: String, for game: Int) {
        saved = value
        writes.append(value)
    }
    func request(_ action: Action) {
        let game = 1
""" + span(page, "        if case .reloadConfig(let id, _) = action {", "        if let question = action.question(for:") + """
        if case .reloadConfig = action {
            pending = BCDGamePending(action: action, question: BCDGameText.configReloadQuestion)
            return
        }
        run(action, game)
    }
    func answer(_ asked: BCDGamePending, _ yes: Bool) {
        let model = self
""" + between(page, "answerAlternative: { model.answerAlternative() }) { yes in", "\n                    }") + """
    }
    func answer(_ yes: Bool) {
        guard let asked = pending else { return }
        pending = nil
        if yes { run(asked.action, 1) }
    }
    func run(_ action: Action, _ game: BCDGame) {
        switch action {
""" + span(page, "        case .reloadConfig(let id, _):", "        case .useStoreMatch(") + """
        }
    }
}
@MainActor final class Editor {
    let game = 1
    let model: Model
    var text: String { draft }
""" + state + """
    init(_ model: Model) {
        self.model = model
""" + appear + """
    }
    func edit(_ text: String) {
""" + change + """
    }
    func closePanel() {
        enum Options { case config }
        let options: Options? = .config
        let visible = true
""" + span(page, "        guard options != nil else { return }\n        if options == .config {", "        withAnimation") + """
        exits += 1
    }
    func reload() {
""" + between(editor, "                let reload = {", "\n                }") + """
    }
    var exits = 0
    func done() { exits += 1; keepConfigDraft() }
""" + action(page, "keepConfigDraft") + action(editor, "save") + action(editor, "cancel") + """
}

@MainActor func check(_ original: String, _ edits: [String], _ writes: [String],
           rebuild: Bool = false, leave: @MainActor (Editor) -> Void = { $0.keepConfigDraft() }) {
    let model = Model(original)
    var view = Editor(model)
    precondition(view.text == original && model.configDraft == nil)
    for (index, text) in edits.enumerated() {
        view.edit(text)
        precondition(view.text == text)
        precondition(model.configDraft == (text == original ? nil : text))
        if rebuild && index == 0 {
            view = Editor(model)
            precondition(view.text == text && model.configDraft == (text == original ? nil : text))
        }
    }
    leave(view)
    precondition(model.writes == writes && model.configDraft == nil)
    precondition(model.reads == (rebuild ? 2 : 1))
    let reopened = Editor(model)
    precondition(reopened.text == (writes.last ?? original) && model.configDraft == nil)
}

// Back and Close share keepConfigDraft. Rebuild after the first edit to simulate rotation.
check("A", ["B", "A"], [])
check("A", [], [])
check("A", ["B"], ["B"])
check("A", ["B", "A"], [], rebuild: true)
check("", ["B", ""], [])
check("A", [""], [""], rebuild: true)
check("A", (0..<32).map { String($0) }, ["31"])
check("A", ["B"], ["B"]) { $0.save() }
check("A", [], []) { $0.save() }
check("A", ["B", "A"], []) { $0.save() }
check("A", ["B"], []) { $0.cancel() }

// Leave synchronously after the last binding write, including an undo to empty.
check("", [], [])
check("", ["new"], ["new"])
check("", ["new"], []) { $0.cancel() }
check("", ["new", ""], [], rebuild: true)
check("A", ["", "A"], [])
check("A", [""], []) { $0.cancel() }
check("A", [""], [""]) { $0.save() }

// A rebuilt view can now find the same text on disk. No pending edit remains.
let model = Model("A")
Editor(model).edit("B")
model.saved = "B"
let restored = Editor(model)
precondition(restored.text == "B" && model.configDraft == nil)
restored.keepConfigDraft()
precondition(model.writes.isEmpty && model.reads == 2)
""" + r"""
#if CONFIG_LANGUAGE
let system = DeckLanguage.Preference.system.resolve(Locale.preferredLanguages)
let change = CommandLine.arguments.contains("--switch")
if change { DeckLanguage.select(.system) }
precondition((DeckLanguage.current == system) == change)
precondition(BCDGameText.configChanged.contains("草稿") == DeckLanguage.isChinese)
precondition(BCDGameText.configReloadQuestion.confirm.contains("放弃") == DeckLanguage.isChinese)
#endif
let file = GameProfile(windowsPath: Entry().windowsPath)
let old = "key = old\n"
for save in [true, false] {
    for text in ["key = new", ""] {
        file.text = old
        let m = Model("")
        m.disk = Live()
        let view = Editor(m)
        view.edit(text)
        GameProfile.reject = true
        if save { view.save() } else { view.keepConfigDraft() }
        precondition(view.exits == 0 && file.text == old && m.configDraft == text)
        let notice = BCDGameText.configSaveFailure
        precondition(m.messages["config"] == nil && m.messages["configError"] == notice)
        #if CONFIG_LANGUAGE
        precondition(notice.contains("草稿") == DeckLanguage.isChinese)
        if change && DeckLanguage.preference == .system {
            DeckLanguage.select(system == .english ? .chinese : .english)
            precondition(BCDGameText.configSaveFailure != notice && m.configDraft == text)
            _ = UserDefaults.standard.synchronize()
        }
        #else
        precondition(notice == "配置保存失败。草稿已保留，请重试。")
        #endif
        let retry = Editor(m)
        precondition(retry.text == text)
        GameProfile.reject = false
        retry.save()
        precondition(retry.exits == 1 && m.configDraft == nil && m.messages["configError"] == nil)
        precondition(FileManager.default.fileExists(atPath: file.url!.path) == !text.isEmpty)
        precondition(file.text == (text.isEmpty ? "" : text + "\n"))
        precondition(m.messages["config"] == (text.isEmpty ? "Saved: no settings" : "Saved: 1 setting"))
    }
}

// Saving the visible text must not rewrite a BOM, even with a failing setter.
for reject in [false, true] {
    let bytes = Data("\u{FEFF}key = 旧\n".utf8)
    try bytes.write(to: file.url!)
    let m = Model("")
    m.disk = Live()
    let view = Editor(m)
    let writes = GameProfile.writes
    GameProfile.reject = reject
    view.save()
    GameProfile.reject = false
    let after = try Data(contentsOf: file.url!)
    precondition(view.exits == 1 && m.messages["configError"] == nil)
    precondition(after == bytes && GameProfile.writes == writes)
}

// A different writer may have changed or removed the file while the editor was open.
for undo in [false, true] {
    for replacement in [Data("key = new\n".utf8), nil] {
        try Data(old.utf8).write(to: file.url!)
        let m = Model("")
        m.disk = Live()
        let view = Editor(m)
        if undo { view.edit(""); view.edit(old) }
        if let replacement { try replacement.write(to: file.url!, options: .atomic) }
        else { try FileManager.default.removeItem(at: file.url!) }
        let writes = GameProfile.writes
        view.save()
        precondition(view.exits == 1 && m.configDraft == nil && m.messages["configError"] == nil)
        precondition(GameProfile.writes == writes)
        if let replacement {
            let stored = try Data(contentsOf: file.url!)
            precondition(stored == replacement)
        } else {
            precondition(!FileManager.default.fileExists(atPath: file.url!.path))
        }
    }
}

// Canonically equivalent spellings are distinct user edits.
try Data("\u{FEFF}key = \u{E9}\n".utf8).write(to: file.url!)
let changed = Model("")
changed.disk = Live()
let edit = Editor(changed)
let decomposed = "key = e\u{301}\n"
edit.edit(decomposed)
edit.save()
let result = try Data(contentsOf: file.url!)
precondition(edit.exits == 1 && result == Data(decomposed.utf8))

// The source belongs to the draft, not to a particular view. Keep old and new
// versions separate even after a refused write and a rebuild.
let library = LibraryModel.shared
let other = GameProfile(windowsPath: "other.cfg")
let original = Data("key = \u{E9}\n".utf8)
let external = Data("key = new\n".utf8)
for kind in ["changed", "deleted", "created", "path", "owner", "bom", "unicode"] {
    for edit in ["key = mine", ""] {
        if kind == "created" && edit.isEmpty { continue }
        for retry in [false, true] {
            library.entries = [Entry()]
            try original.write(to: file.url!)
            if kind == "created" { try FileManager.default.removeItem(at: file.url!) }
            let m = Model("")
            m.disk = Live()
            let first = Editor(m)
            first.edit(edit)
            if retry {
                GameProfile.reject = true
                first.save()
                GameProfile.reject = false
                precondition(m.configDraft == edit && m.configConflict == nil)
            }
            var disk: Data? = original
            switch kind {
            case "changed", "created": disk = external
            case "deleted": disk = nil
            case "path":
                library.entries[0].windowsPath = other.windowsPath
                try original.write(to: other.url!)
            case "owner": library.entries[0].id += 1
            case "bom": disk = Data("\u{FEFF}".utf8) + original
            case "unicode": disk = Data("key = e\u{301}\n".utf8)
            default: fatalError()
            }
            if let disk { try disk.write(to: file.url!, options: .atomic) }
            else { try FileManager.default.removeItem(at: file.url!) }
            let view = Editor(m)
            first.cancel()
            first.edit("stale")
            first.save()
            let writes = GameProfile.writes
            view.keepConfigDraft()
            view.closePanel()
            view.save()
            precondition(m.configConflict != nil && m.configDraft == edit && view.exits == 0)
            precondition(m.messages["config"] == nil && m.messages["configError"] == BCDGameText.configChanged)
            let target = kind == "path" ? other : file
            let stored = try? Data(contentsOf: target.url!)
            precondition(stored == disk && GameProfile.writes == writes)
            view.reload()
            let ask = m.pending!
            precondition(ask.displayQuestion.destructive)
            #if CONFIG_LANGUAGE
            precondition(ask.displayQuestion.title.contains("草稿") == DeckLanguage.isChinese)
            precondition(BCDGameText.configChanged.contains("草稿") == DeckLanguage.isChinese)
            let previous = DeckLanguage.preference
            DeckLanguage.select(DeckLanguage.isChinese ? .english : .chinese)
            precondition(ask.displayQuestion != ask.question && m.configDraft == edit)
            precondition(BCDGameText.configReload.contains("重新") == DeckLanguage.isChinese)
            DeckLanguage.select(previous)
            #endif
            view.edit("behind popup")
            view.save()
            view.cancel()
            view.keepConfigDraft()
            precondition(m.pending == ask && m.configDraft == edit && view.exits == 0)
            m.answer(ask, false)
            precondition(m.configDraft == edit && m.pending == nil)
            view.reload()
            let next = m.pending!
            m.answer(ask, true)
            precondition(m.pending == next && m.configDraft == edit)
            try Data("key = latest\n".utf8).write(to: target.url!, options: .atomic)
            m.answer(next, true)
            precondition(m.configDraft == edit && m.configConflict != nil)
            view.reload()
            m.answer(true)
            let refreshed = Editor(m)
            view.edit("stale")
            view.save()
            view.cancel()
            precondition(refreshed.text == "key = latest\n" && m.configDraft == nil)
            precondition(m.configConflict == nil && m.messages["configError"] == nil && GameProfile.writes == writes)
        }
    }
}
library.entries = [Entry()]

// The game temporarily disappears, causing closeOptions while a confirmation is visible.
try original.write(to: file.url!)
let transient = Model("")
transient.disk = Live()
let active = Editor(transient)
active.edit("key = mine")
try external.write(to: file.url!)
active.closePanel()
precondition(active.exits == 0 && transient.configDraft == "key = mine")
precondition(transient.deckSearchReturn == "find.config" && transient.deckSearchQuery == "config")
precondition(transient.deckSearchEditing == false)
active.reload()
let late = transient.pending!
transient.game = nil
active.closePanel()
precondition(active.exits == 1 && transient.pending == nil)
precondition(transient.deckSearchReturn == nil && transient.deckSearchQuery.isEmpty)
precondition(transient.deckSearchEditing == nil)
transient.game = 1
transient.answer(late, true)
active.cancel()
let resumed = Editor(transient)
precondition(resumed.text == "key = mine" && transient.configConflict != nil)
resumed.cancel()
let preserved = try Data(contentsOf: file.url!)
precondition(preserved == external && transient.configDraft == nil)

// A temporary read failure blocks a save or a confirmed reload. Never discard the
// draft on a failed read, and permit a retry when the expected bytes reappear.
for reload in [false, true] {
    try original.write(to: file.url!)
    let m = Model("")
    m.disk = Live()
    let view = Editor(m)
    view.edit("key = mine")
    if reload {
        try external.write(to: file.url!)
        view.save()
        view.reload()
        precondition(m.pending != nil)
    }
    let writes = GameProfile.writes
    try Data([0xff]).write(to: file.url!)
    if reload { m.answer(true) } else { view.keepConfigDraft() }
    precondition(m.configDraft == "key = mine" && m.messages["configError"] != nil && GameProfile.writes == writes)
    let retry = Editor(m)
    if reload {
        precondition(m.configReloadFailed && m.messages["configError"] == BCDGameText.configReadFailure)
        #if CONFIG_LANGUAGE
        precondition(BCDGameText.configReadFailure.contains("草稿") == DeckLanguage.isChinese)
        #endif
        try external.write(to: file.url!)
        retry.reload()
        m.answer(true)
        precondition(Editor(m).text == "key = new\n" && GameProfile.writes == writes)
    } else {
        try original.write(to: file.url!)
        retry.save()
        precondition(retry.exits == 1 && file.text == "key = mine\n")
    }
    precondition(m.configDraft == nil && m.messages["configError"] == nil)
}

// A successful file write followed by a refused library update must still be retryable.
for edit in ["key = mine", ""] {
    try original.write(to: file.url!)
    let m = Model("")
    m.disk = Live()
    let view = Editor(m)
    view.edit(edit)
    library.reject = true
    view.save()
    library.reject = false
    let writes = GameProfile.writes
    precondition(m.configDraft == edit && m.configConflict == nil)
    let retry = Editor(m)
    retry.save()
    precondition(retry.exits == 1 && m.configDraft == nil && GameProfile.writes == writes)
}

// A failed UTF-8 read looks empty. Never erase the original, even if the next read succeeds.
for mode in ["untouched", "modified", "recovered"] {
    let bytes = old.data(using: .utf16)!
    try bytes.write(to: file.url!)
    let m = Model("")
    m.disk = Live()
    let view = Editor(m)
    precondition(view.text.isEmpty)
    if mode == "recovered" { file.text = old }
    if mode == "modified" { view.edit("key = new") }
    view.save()
    precondition(m.messages["config"] == nil)
    if mode == "modified" {
        precondition(m.messages["configError"] != nil && m.configDraft == view.text && view.exits == 0)
        view.cancel()
    }
    let stored = try Data(contentsOf: file.url!)
    precondition(stored == (mode == "recovered" ? Data(old.utf8) : bytes))
    precondition(view.exits == 1 && m.configDraft == nil && m.messages["configError"] == nil)
}
"""

with tempfile.TemporaryDirectory(prefix="game-config-") as tmp:
    source, exe = Path(tmp) / "main.swift", Path(tmp) / "config"
    source.write_text(fixture)
    language = ["-D", "CONFIG_LANGUAGE", sys.argv[2]] if len(sys.argv) > 2 else []
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-j1", "-num-threads", "1",
                    source, *language, "-o", exe], check=True)
    env = dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp)
    for tag in (["en", "zh-Hans"] if language else [None]):
        for mode in (["--switch", "--reopen"] if tag else [None]):
            args = [mode, "-AppleLanguages", f"({tag})"] if tag else []
            subprocess.run([exe, tmp, *args], env=env, check=True, timeout=30)
