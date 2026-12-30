# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS: python3 -B Tests/Runtime/settings_query.py <restored-source-root>."""
from pathlib import Path
from string import Template
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(__doc__)
app = Path(sys.argv[1]) / "app/Madeira"
settings = (app / "BCDSettings.swift").read_text()
page = (app / "BCDSettingsAll.swift").read_text()


def span(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


# Keep the real layout branches and focused TextField. Replace unrelated guide and
# reset controls and drop iOS-only styling for the hidden macOS host.
header = span(page, "        let filtering =", "            if backend.changed")
header = header.replace(span(header, "Button { toggleNotes()", "\n                }"), 'Text("Guide")')
header = header.replace(span(header, ".font(BCDStyle.body(layout", ".fixedSize("), "")
header = header.replace(span(header, "BCDSettingsGroup {", "            if let resetResult"), 'Text("Reset")\n')
header = header.replace(span(header, "            if let resetResult", "\n"), "")
search = span(page, "    // MARK: Search", "    // MARK: A line")
search = search[:search.index("        .bcdArcadeGlass")] + "    }\n"
search = search.replace(".textInputAutocapitalization(.never)", "")
search = search.replace("BCDStyle.textSoft", "Color.gray").replace("BCDStyle.body(16)", ".body").replace("BCDStyle.label(13)", ".caption")
field = span(search, "TextField(", "\n")
search = search.replace(field, field + "\n                .onAppear { model.mounts += 1 }")
source = page[:page.index("import SwiftUI")] + Template("""
import SwiftUI
import AppKit

extension EnvironmentValues {
    @Entry var deckFullOptionNotes = true
}

@MainActor final class Model: ObservableObject {
    enum BCDSettingsSection { case all, graphics }
    enum Mode { case stacked, split }
    var mode = Mode.stacked, retainsDetail = false
    $selection
    init() { selected = .all }
    func leaveDetail() {
$leave    }
    $request
    func openDirectoryResult(_ term: String) {
        let query = ""
$open        optionFilter.fromDirectory = true
        optionFilter.query = term
    }
    var pressOverrides: (() -> Void)!, pressGuide: (() -> Void)!
    var appeared = 0, left = 0, mounts = 0
    var input: Binding<String>!
    var scope: Binding<Bool>!, notes: Binding<Bool>!
    var clear: (() -> Void)!, toggle: (() -> Void)!
    func refresh() { appeared += 1 }
}

struct Search: View {
    @EnvironmentObject private var model: Model
    private var backend: Model { model }
    $state
    $focus
    $search
    var body: some View {
        let input: Binding<String> = $binding
        let clear = { $clear }
        let _ = (model.input = input, model.clear = clear, model.scope = $scope, model.notes = $notes, model.toggle = { toggleNotes() })
        let term = query, shown = [String](), unlisted = [String]()
$header        }
        $events
        // Mirror BCDSettingsControl: A keeps its registered action until
        // the control remounts or its value token changes.
        .onChange(of: overridesOnly, initial: true) {
            let next = !overridesOnly
            model.pressOverrides = { setOverridesOnly(next) }
        }
        .onAppear { model.pressGuide = { toggleNotes() } }
        .onDisappear { model.left += 1 }
    }
}

@main @MainActor enum QueryCheck {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failed = false
        for split in [false, true] {
            let model = Model()
            model.allQuery = "Direct3D"
            var wide = split
            // Stacked pops the page. Split replaces the selected detail.
            func page(_ visible: Bool) -> some View {
                model.mode = wide ? .split : .stacked
                $bind
                let detail = $detail
                return Group {
                    if wide {
                        Group { if visible { detail } else { Text("Other") } }.id(visible)
                    } else if visible { detail }
                    else { Text("Directory") }
                }.environmentObject(model)
            }
            let host = NSHostingView(rootView: page(true))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 250),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            func render(until ready: () -> Bool = { true }) {
                let limit = Date(timeIntervalSinceNow: 1)
                repeat {
                    host.needsLayout = true
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                } while !ready() && Date() < limit
                guard ready() && !window.isVisible && !window.isKeyWindow else {
                    print("Invalid window lifecycle", model.appeared, model.left)
                    exit(2)
                }
            }
            func expect(_ step: String, _ expected: String) {
                render()
                let actual = model.input.wrappedValue
                if actual != expected {
                    failed = true
                    print(split ? "split" : "stacked", step, "expected", expected.debugDescription, "got", actual.debugDescription)
                }
            }
            func reopen() {
                let count = model.appeared
                if wide { model.selected = .graphics } else { model.leaveDetail() }
                host.rootView = page(false)
                render { model.left == count }
                if wide { model.selected = .all }
                host.rootView = page(true)
                render { model.appeared == count + 1 }
            }
            render { model.appeared == 1 }
            expect("shortcut", "Direct3D")
            reopen()
            expect("untouched", "Direct3D")
            model.clear()
            reopen()
            expect("clear-and-leave", "")
            model.allQuery = "Debugging"
            expect("new shortcut", "Debugging")
            model.input.wrappedValue = "edit"
            reopen()
            expect("type-and-leave", "")
            model.allQuery = "Direct3D"
            expect("repeat shortcut", "Direct3D")
            model.input.wrappedValue = "Direct3D"
            var changes = 0
            let observer = model.objectWillChange.sink { changes += 1 }
            for word in ["D", "Di", "Dir", "Direct"] {
                model.input.wrappedValue = word
                expect("typing", word)
            }
            observer.cancel()
            if changes != 1 || !model.allQuery.isEmpty {
                failed = true
                print(split ? "split" : "stacked", "Expected one consumed request, saw", changes)
            }
            model.allQuery = "Debugging"
            model.clear()
            expect("pending shortcut", "Debugging")
            model.clear()
            expect("cleared", "")
            model.allQuery = "Debugging"
            expect("same shortcut", "Debugging")
            // The same control must survive clearing, the first key and deleting to empty.
            let mounted = model.mounts
            model.clear()
            expect("clear before typing", "")
            for word in ["D", "Di", "D", "", "D", "Di"] {
                model.input.wrappedValue = word
                expect("retype", word)
            }
            if mounted == 0 || model.mounts != mounted {
                failed = true
                print(split ? "split" : "stacked", "Search field mounts", mounted, "->", model.mounts)
            }
            precondition(!model.scope.wrappedValue)
            model.scope.wrappedValue = true
            expect("show overrides", "Di")
            model.clear()
            expect("clear within overrides", "")
            precondition(model.scope.wrappedValue)
            model.input.wrappedValue = "Dx"
            expect("type within overrides", "Dx")
            model.scope.wrappedValue = false
            expect("leave overrides", "Dx")
            precondition(model.mounts == mounted)
            model.scope.wrappedValue = true
            reopen()
            precondition(!model.scope.wrappedValue)
            func turn(_ text: String, settingsOnly: Bool, technical: Bool) {
                let count = model.appeared
                wide.toggle()
                host.rootView = page(true)
                render { model.appeared == count + 1 && model.left == count }
                expect("layout change", text)
                precondition(model.scope.wrappedValue == settingsOnly && model.notes.wrappedValue == technical)
            }
            model.input.wrappedValue = "xinput"
            expect("before turning", "xinput")
            model.scope.wrappedValue = true
            model.toggle()
            let oldInput = model.input!, oldScope = model.scope!, oldToggle = model.toggle!
            turn("xinput", settingsOnly: true, technical: true)
            oldInput.wrappedValue = "late event"
            oldScope.wrappedValue = false
            oldToggle()
            expect("discard detached controls", "xinput")
            precondition(model.scope.wrappedValue && model.notes.wrappedValue)
            turn("xinput", settingsOnly: true, technical: true)
            model.clear()
            turn("", settingsOnly: true, technical: true)
            model.input.wrappedValue = "振动"
            turn("振动", settingsOnly: true, technical: true)
            if wide {
                model.leaveDetail()
                expect("split detail remains visible", "振动")
            }
            let previous = model.input!
            reopen()
            expect("new visit", "")
            previous.wrappedValue = "late edit"
            expect("ignore previous detail", "")
            precondition(!model.scope.wrappedValue && !model.notes.wrappedValue)
            model.allQuery = "Direct3D"
            expect("shortcut before turning", "Direct3D")
            turn("Direct3D", settingsOnly: false, technical: false)
            model.input.wrappedValue = "D3D"
            turn("D3D", settingsOnly: false, technical: false)
            precondition(model.allQuery.isEmpty)
            model.retainsDetail = true
            model.leaveDetail()
            expect("native detail retains direct edits", "D3D")
            model.optionFilter.fromDirectory = true
            model.input.wrappedValue = "dxvk"
            if wide {
                model.leaveDetail()
                expect("fallback remains in visible split detail", "dxvk")
            }
            reopen()
            expect("directory search ends on exit", "")
            precondition(!model.optionFilter.fromDirectory && model.allQuery.isEmpty)
            if wide {
                // A second sidebar search can open the same detail without
                // changing its section ID, switch value or guide button.
                for term in ["dxvk", "d3d12"] {
                    model.openDirectoryResult(term)
                    host.rootView = page(true)
                    expect("repeat directory search", term)
                }
                model.pressOverrides()
                model.pressGuide()
                render()
                let filter = model.optionFilter
                if !filter.overridesOnly || !filter.technicalNotes {
                    failed = true
                    print("Stale controller actions after repeated directory search", filter.overridesOnly, filter.technicalNotes)
                }
            }
            model.pressOverrides = nil
            model.pressGuide = nil
            model.toggle = nil
            model.notes = nil
            model.scope = nil
            model.input = nil
            model.clear = nil
            window.contentView = nil
            window.close()
        }
        if failed { exit(1) }
        print("Settings query passed in stacked and split layouts")
    }
}
""").substitute(
    request=span(settings, "@Published var allQuery", "\n"),
    selection=span(settings, "@Observable final class OptionFilter", "    /// Upright phone:"),
    leave=span(settings, "        if mode == .stacked && selected == .all", "        if retainsDetail {"),
    bind=span(settings, "@Bindable var filter = ", "\n"),
    open=span(settings, "        optionFilter = OptionFilter()\n        allQuery = query", "        enter(.all, first: nil)"),
    detail=span(settings, "AnyView(BCDAllSettings(backend: backend, query:", "\n    }")
        .replace("BCDAllSettings(backend: backend, ", "Search("),
    state=span(page, "@Binding var query", "    @State private var guide"),
    notes="$technicalNotes",
    scope="Binding(get: { overridesOnly }, set: { setOverridesOnly($0) })",
    focus=span(page, "@FocusState private var typing:", "    /// A line of the list"),
    header=header,
    search=search,
    binding=field.split(", text: ", 1)[1].split(", prompt: ", 1)[0],
    clear=span(search, "Button {", "} label:").removeprefix("Button {"),
    events=span(page, "        .onAppear {\n            backend.refresh()", "\n    }"),
)

with tempfile.TemporaryDirectory() as tmp:
    swift, binary = Path(tmp) / "Query.swift", Path(tmp) / "check"
    swift.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1",
                    "-num-threads", "1", "-whole-module-optimization", swift, Path(__file__).resolve().parents[2] / "Core/DeckLanguage.swift", "-o", binary], check=True)
    sys.exit(subprocess.run([binary], timeout=30).returncode)
