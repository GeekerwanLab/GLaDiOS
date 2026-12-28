# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Runtime/session_feel.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit(__doc__)
app = Path(sys.argv[1]) / "app/Madeira"
view, values, live = ((app / f"{name}.swift").read_text()
                      for name in ("ContentView", "BCDSessionFeel", "BCDSessionFeelLive"))


def span(src, start, stop):
    i = src.index(start)
    return src[i:src.index(stop, i + len(start))]


# Keep the saved values, the pointer mapping and the actual file operations.
# Leave out unrelated device effects and pass an isolated URL to the session.
swift = live[:live.index("import Combine")] + "import Foundation\n"
swift += span(values, "struct BCDFeelChoice:", "enum BCDMenuChord:")
swift += values[values.index("struct BCDSessionFeel:"):]
swift += """
enum BCDOrientationChoice: String { case free }
struct BCDOrientationLock { static let shared = Self(); let choice = BCDOrientationChoice.free }
struct LibraryEntry { var windowsPath: String, orientationLock: String? }
final class LibraryModel {
    static let shared = LibraryModel()
    var activeEntry: LibraryEntry?
    func save(_ entry: LibraryEntry) { fatalError("unexpected library edit") }
}
struct LogStore { static let shared = Self(); func log(_ text: String) {} }
func madeira_get_eco() -> Int { 0 }
func madeira_set_eco(_ value: Int) { precondition(value == 0) }
final class InputSettings {
    static let shared = InputSettings()
    var relative = false, touchMode = false, sensAbs = 2.0, sensRel = 3.0
""" + span(view, "    enum PointerMode: Int", "    @Published var sensAbs:") + "}\n"
swift += span(live, "@MainActor final class BCDFeelLive", "    private var watchers")
swift += span(live, "    private var pointerAtStart", "    /// The calls LibraryModel")
swift += """
    static var fileURL: URL?
    private func applyAll() {}
    func begin(_ entry: LibraryEntry) {
        self.entry = entry
""" + span(live, "        loadAll()", "        applyAll()") + "    }\n"
swift += span(live, "    private func applySavedDevice()", "    // MARK: Applying the values")
swift += span(live, "    func update(", "    // MARK: The file")
swift += live[live.index("    private func loadAll("):]
# The original host has no error state to report. Keep it runnable as a negative control.
if "var saveError:" not in live:
    swift += "\nextension BCDFeelLive { var saveError: String? { nil } }\n"
swift += """
@main @MainActor enum Check {
    static func main() throws {
        let file = URL(fileURLWithPath: "settings.json")
        let entry = LibraryEntry(windowsPath: "Game-A", orientationLock: nil)
        let key = BCDSessionFeelFile.key(forWindowsPath: entry.windowsPath)
        let input = InputSettings.shared
        let pointer = BCDSessionFeel(pointerMode: "relative", touchSpeed: 4)
        let other = BCDSessionFeel(hideAfter: 20)
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", name)
            if !ok { failures += 1 }
        }
        @MainActor func begin(_ initial: BCDSessionFeel) throws -> BCDFeelLive {
            input.mode = .absolute
            input.sensAbs = 2
            input.sensRel = 3
            BCDFeelLive.fileURL = file
            try BCDSessionFeelFile.encode([key: initial, "game-b": other])!.write(to: file)
            let session = BCDFeelLive()
            session.begin(entry)
            return session
        }
        func disk() throws -> [String: BCDSessionFeel] {
            BCDSessionFeelFile.decode(try Data(contentsOf: file))
        }
        for reselect in [false, true] {
            let session = try begin(pointer)
            precondition(input.mode == .relative && input.sensRel == 4)
            session.forgetForGame()
            let forgotten = try disk()
            precondition(forgotten == ["game-b": other])
            precondition(input.mode == .absolute && input.sensAbs == 2 && input.sensRel == 3)
            if reselect { input.mode = .relative; input.sensRel = 4 }
            _ = session.saveForGame()
            var expected = ["game-b": other]
            if reselect { expected[key] = pointer }
            check(reselect ? "intentional reselect" : "forget then save", try disk() == expected)
        }

        let previous = BCDSessionFeel(hideAfter: 10)
        let session = try begin(previous)
        session.update { $0.hideAfter = 5 }
        // A regular file cannot hold a child. Exercise a real file access failure.
        BCDFeelLive.fileURL = file.appendingPathComponent("unavailable")
        _ = session.saveForGame()
        check("failed write", try disk()[key] == previous && session.saved == previous && session.current.hideAfter == 5)
        BCDFeelLive.fileURL = file
        _ = session.saveForGame()
        let updated = BCDSessionFeel(hideAfter: 5)
        check("retry", try disk() == [key: updated, "game-b": other] && session.saved == updated)

        let fm = FileManager.default
        let stale = try begin(previous)
        let moved = file.appendingPathExtension("moved")
        try fm.moveItem(at: file, to: moved)
        _ = stale.saveForGame()
        check("moved before unchanged save", stale.saveError != nil && !fm.fileExists(atPath: file.path))

        // Same game A and a different game B. Neither saving A nor forgetting it may overwrite B.
        let replacement = BCDSessionFeelFile.encode([key: previous, "game-b": previous])!
        try replacement.write(to: file, options: .atomic)
        stale.update { $0.hideAfter = 5 }
        _ = stale.saveForGame()
        check("replacement before save", (try? Data(contentsOf: file)) == replacement && stale.saveError != nil
              && stale.saved == previous && stale.current.hideAfter == 5)
        stale.forgetForGame()
        check("replacement before forget", (try? Data(contentsOf: file)) == replacement && stale.saveError != nil
              && stale.saved == previous && stale.current.hideAfter == 5)
        try Data(contentsOf: moved).write(to: file, options: .atomic)
        _ = stale.saveForGame()
        _ = stale.saveForGame()
        check("original restored", try disk() == [key: updated, "game-b": other] && stale.saveError == nil)

        try fm.removeItem(at: file)
        let missing = BCDFeelLive()
        missing.begin(entry)
        try replacement.write(to: file)
        missing.forgetForGame()
        check("created before forget", (try? Data(contentsOf: file)) == replacement && missing.saved.isEmpty)
        missing.update { $0.hideAfter = 5 }
        _ = missing.saveForGame()
        check("created before save", (try? Data(contentsOf: file)) == replacement && missing.saveError != nil
              && missing.saved.isEmpty && missing.current.hideAfter == 5)
        if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        _ = missing.saveForGame()
        check("missing again", (try? disk()) == [key: updated] && missing.saveError == nil)

        // An interrupted file must not turn a missing snapshot into a new profile.
        for existing in [false, true] {
            var original = ["game-b": other]
            if existing { original[key] = pointer }
            try Data().write(to: file)
            let recovering = BCDFeelLive()
            recovering.begin(entry)
            recovering.update { $0.hideAfter = 5 }
            _ = recovering.saveForGame()
            check("unreadable file retained", try Data(contentsOf: file).isEmpty && recovering.saved.isEmpty)
            try BCDSessionFeelFile.encode(original)!.write(to: file)
            _ = recovering.saveForGame()
            _ = recovering.saveForGame()
            let expected = existing ? original : [key: updated, "game-b": other]
            check(existing ? "unloaded game preserved" : "other game preserved",
                  try disk() == expected && (recovering.saveError != nil) == existing)
        }
        if failures > 0 { exit(1) }
    }
}
"""

with tempfile.TemporaryDirectory(prefix="session-feel-") as tmp:
    src, exe = Path(tmp) / "Feel.swift", Path(tmp) / "feel"
    src.write_text(swift)
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", "-j1", "-num-threads", "1",
                    "-whole-module-optimization", src,
                    Path(__file__).resolve().parents[2] / "Core/DeckLanguage.swift", "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=15).returncode)
