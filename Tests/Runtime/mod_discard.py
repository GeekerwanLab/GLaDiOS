# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run with python3 -B Tests/Runtime/mod_discard.py <native>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]).resolve() / "app/Madeira"
live = (app / "BCDMods/BCDModsLive.swift").read_text()
reader = (app / "BCDMods/BCDModImport.swift").read_text()
start = live.index("\n    }", live.index("    func prepare(")) + len("\n    }")
discard = live[start:live.index("    func install(", start)]
cleanup = reader[reader.index("    static func cleanup("):reader.index("    private static func cleanupStale(")]
if "discardQueue" not in discard:
    # The synchronous version ignores this queue and removes the stage immediately.
    discard += '    static let discardQueue = DispatchQueue(label: "unused")\n'

source = '''
import Foundation
struct BCDGame {}
enum BCDModImport {
''' + cleanup + '''
}
@main @MainActor final class Live {
''' + discard + '''
    static func main() async throws {
        let fm = FileManager.default, live = Live()
        let old = URL(fileURLWithPath: "stage-a"), current = URL(fileURLWithPath: "stage-b")
        for root in [old, current] {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            try Data([42]).write(to: root.appendingPathComponent("payload"))
        }
        let draft = BCDModDraft(name: "same", isFolder: false, files: [], stagedRoot: old)
        // Deliberately hold work instead of relying on timing thresholds.
        discardQueue.suspend()
        live.discard(draft)
        live.discard(draft)
        let deferred = fm.fileExists(atPath: old.path)
        discardQueue.resume()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            discardQueue.async { done.resume() }
        }
        let kept = try Data(contentsOf: current.appendingPathComponent("payload"))
        guard deferred, !fm.fileExists(atPath: old.path), kept == Data([42])
        else { print("Discard did not defer and isolate the old stage"); exit(1) }
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    probe, exe = Path(tmp) / "Probe.swift", Path(tmp) / "probe"
    probe.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-j1", "-whole-module-optimization",
                    "-num-threads", "1", app / "BCDMods.swift", probe, "-o", exe], check=True, timeout=120)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=15).returncode)
