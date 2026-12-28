# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the generated mod preview actions: python3 -B Tests/Runtime/mod_stage.py <native>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]).resolve() / "app/Madeira"
view = (app / "BCDModsView.swift").read_text()


def part(start, end):
    pos = view.index(start)
    return view[pos:view.index(end, pos + len(start))]


def button(title):
    return part(f'Button("{title}") {{\n', '\n                    }').split('\n', 1)[1]


back = part('action("Back", id: "back"', '\n').split("run: ")[1].split(")")[0]
sheet = part(".sheet(isPresented: Binding(get: { draft != nil }, set: {\n", "\n        }))")
dismiss = sheet.split("\n", 1)[1].replace("$0", "shown")
state = part("    @State private var preparing", "    @State private var removal:").replace("@State ", "")
actions = part("    private func receive(", "    private func refresh()")
perform = part("    private func perform(", "\n    }") + "\n    }"
mods = app / "BCDMods"
live = (mods / "BCDModsLive.swift").read_text()
start = live.index("    func prepare(")
prepare = live[start:live.index("\n    }", start)] + "\n    }"
reader = (mods / "BCDModImport.swift").read_text()
write = "            try output.write(contentsOf: chunk)"
assert reader.count(write) == 1
reader = reader.replace(write, write + "\n            CopyGate.hit(total == UInt64(chunk.count))")
source = '''
import Foundation
struct BCDGame {}

// Hold the real staging loop after its first write, then press Back.
enum CopyGate {
    static let first = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    static let more = DispatchSemaphore(value: 0)
    static func signaled(_ event: DispatchSemaphore) -> Bool { event.wait(timeout: .now()) == .success }
    static func hit(_ initial: Bool) {
        if initial { first.signal(); resume.wait() } else { more.signal() }
    }
}
@MainActor final class Worker {
    static let support = URL(fileURLWithPath: ".")
''' + prepare + '''
}

@main @MainActor final class Page: BCDModsBackend {
    static var events: [String] = []
    var backend: BCDModsBackend? { self }
    let game = BCDGame()
    func close() {}
    func refresh() {}
    func supportsLocalMods(_ game: BCDGame) -> Bool { true }
    func list(_ game: BCDGame) throws -> [BCDModListing] { [] }
    func setEnabled(_ game: BCDGame, id: UUID, enabled: Bool) throws {}
    func remove(_ game: BCDGame, id: UUID) throws {}
    func discard(_ draft: BCDModDraft) { Self.events.append("discard " + draft.name) }
    func install(_ game: BCDGame, draft: BCDModDraft, parent: String, name: String) throws {
        Self.events.append("install " + draft.name)
        if name == "conflict" { throw BCDModFailure(name) }
    }
''' + state + actions + perform + f'''
    func dismiss(_ shown: Bool) {{ {dismiss} }}
    func backDuringRead() {{ {back}() }}
    func prepare(_ url: URL) async throws -> BCDModDraft {{
        if url.lastPathComponent == "large.bin" {{ return try await Worker().prepare(url) }}
        if url.lastPathComponent == "read-error" {{ {back}(); throw BCDModFailure("read failed") }}
        // Finish even if Back was pressed while the read was in flight.
        if url.lastPathComponent == "late" {{ {back}() }}
        return BCDModDraft(name: url.lastPathComponent, isFolder: false, files: [])
    }}
    func exercise(_ item: String) async {{
        receive(.success([URL(fileURLWithPath: "/synthetic/" + item, isDirectory: false)]))
        while preparing {{ await Task.yield() }}
        guard let draft else {{ return }}
        switch item {{
        case "late": return
        case "preview": {back}()
        case "cancel":
{button("Cancel")}
        default:
{button("Install")}
        }}
    }}
''' + '''
    static func main() async throws {
        let source = URL(fileURLWithPath: "large.bin")
        try Data(count: (1 << 20) + 1).write(to: source)
        let interrupted = Page(), failed = Page()
        interrupted.receive(.success([source]))
        while !CopyGate.signaled(CopyGate.first) { await Task.yield() }
        interrupted.backDuringRead()
        CopyGate.resume.signal()
        while interrupted.preparing { await Task.yield() }
        await failed.exercise("read-error")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: "Imports")
        guard !CopyGate.signaled(CopyGate.more), remaining.isEmpty, events.isEmpty,
              interrupted.draft == nil, interrupted.notice == nil, failed.notice == "read failed"
        else { print("Interrupted copy", remaining, events); exit(1) }

        let late = Page(), preview = Page(), page = Page()
        await late.exercise("late")
        await preview.exercise("preview")
        for item in ["cancel", "ok", "conflict"] { await page.exercise(item); page.dismiss(false) }
        let expected = ["discard late", "discard preview", "discard cancel",
                        "install ok", "install conflict", "discard conflict"]
        guard late.draft == nil, preview.draft == nil, page.draft == nil,
              page.notice == "conflict", events == expected else { print(events); exit(1) }
        print(events)
    }
}
'''

with tempfile.TemporaryDirectory() as tmp:
    probe, exe = Path(tmp) / "Probe.swift", Path(tmp) / "probe"
    probe.write_text(source)
    observed = Path(tmp) / "Observed.swift"
    observed.write_text(reader)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-j1", "-whole-module-optimization",
                    "-num-threads", "1", app / "BCDMods.swift", probe, observed,
                    mods / "BCDModPackages.swift", mods / "DeckModArchive.swift", "-lz", "-o", exe], check=True, timeout=120)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=20).returncode)
