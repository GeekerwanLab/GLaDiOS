#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the restored game config editor with an in-memory backend."""
from pathlib import Path
import subprocess
import sys
import tempfile

page = (Path(sys.argv[1]) / "app/Madeira/BCDGamePage.swift").read_text()


def between(source, start, end):
    first = source.index(start) + len(start)
    return source[first:source.index(end, first)]


def action(source, name):
    header = f"func {name}() {{"
    return "    " + header + between(source, "private " + header, "\n    }") + "\n    }\n"


editor = between(page, "private struct BCDGameConfigPage: View {", "\n}")
state = "\n".join(line.replace("@State ", "") for line in editor.splitlines() if "@State private var" in line)
appear = between(editor, "        .onAppear {", "\n        }")
change = between(editor, "TextEditor(text: Binding(get: { draft }, set: { text in", "\n            }))")
if ".onChange(of: draft)" in editor:
    raise AssertionError("A delayed draft observer can undo Cancel")
fixture = """
enum Action { case saveConfig(String) }
final class Model {
    var configDraft: String?
    var backend: Model? { self }
    var saved: String
    var reads = 0
    var writes: [String] = []
    init(_ saved: String) { self.saved = saved }
    func configText(for game: Int) -> String? {
        reads += 1
        return saved
    }
    func request(_ action: Action) {
        if case .saveConfig(let value) = action {
            saved = value
            writes.append(value)
        }
    }
}
final class Editor {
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
    func done() { keepConfigDraft() }
""" + action(page, "keepConfigDraft") + action(editor, "save") + action(editor, "cancel") + """
}

func check(_ original: String, _ edits: [String], _ writes: [String],
           rebuild: Bool = false, leave: (Editor) -> Void = { $0.keepConfigDraft() }) {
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
check("A", ["B", "A"], ["A"]) { $0.save() }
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
"""

with tempfile.TemporaryDirectory(prefix="game-config-") as tmp:
    source, exe = Path(tmp) / "main.swift", Path(tmp) / "config"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-j1", "-num-threads", "1",
                    source, "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=30)
