# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the injected Steam retry decision on the host, without sleeping or signing in."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

HARNESS = """
import Combine
import Foundation

struct Sample: Equatable {
    var doneBytes: UInt64 = 1 << 30
    var totalBytes: UInt64 = 2 << 30
    var bytesPerSecond: Double
}
struct Download: Equatable {
    enum State { case active, paused }
    var state: State
    var progress: Sample
}
enum SteamLog { static func event(_ message: String) {} }
@MainActor final class SteamDownloadBackground {
    static let shared = SteamDownloadBackground()
    var samples: [Sample] = []
    func progress(_ p: Sample) { samples.append(p) }
}

@main @MainActor final class Retry {
    let appID = 1
    let macChannel: Int? = 1
    let account: String? = "test"
    var recovery = DeckSteamRecovery()
    @Published var downloads: [Int: Download] = [:]

    func wait(_ error: Error) throws -> UInt64 {
        // RETRY_DECISION
        _ = (channel, account)
        return delay
    }

    func check(_ error: Error, delay: UInt64?, rate: Double = 4194304, state: Download.State = .active) {
        var item = Download(state: state, progress: Sample(bytesPerSecond: rate))
        downloads[appID] = item
        let background = SteamDownloadBackground.shared
        background.samples = []
        var changes: [[Int: Download]] = []
        let observer = $downloads.dropFirst().sink { changes.append($0) }
        let actual = try? wait(error)
        observer.cancel()
        let publish = delay != nil && state == .active && rate != 0
        if publish { item.progress.bytesPerSecond = 0 }
        let expected = [appID: item]
        guard actual == delay, downloads == expected, changes == (publish ? [expected] : []),
              background.samples == (publish ? [item.progress] : []) else {
            print("Unexpected retry", error, actual as Any, downloads, changes, background.samples)
            exit(1)
        }
    }

    static func main() {
        let retry = Retry()
        let lost = URLError(.networkConnectionLost)
        for delay: UInt64? in [2, 5, 12, nil] { retry.check(lost, delay: delay) }
        Retry().check(DeckSteamRecovery.RefreshServers(), delay: 2)
        Retry().check(lost, delay: 2, rate: 0)
        Retry().check(lost, delay: 2, state: .paused)
        Retry().check(URLError(.cancelled), delay: nil)
    }
}
"""


@unittest.skipUnless(sys.platform == "darwin", "requires Swift and Combine")
class MacRetryRateTests(unittest.TestCase):
    def test_only_an_active_retry_publishes_idle_progress(self):
        source = (ROOT / "Tools/Build/mac_games.py").read_text()
        start = source.index("try Task.checkCancellation()", source.index("var recovery = DeckSteamRecovery()"))
        end = source.index("try await Task.sleep(", start)
        with tempfile.TemporaryDirectory() as folder:
            swift = Path(folder) / "Retry.swift"
            swift.write_text(HARNESS.replace("// RETRY_DECISION", source[start:end]))
            exe = Path(folder) / "retry"
            subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-num-threads", "1",
                            "-whole-module-optimization", "-swift-version", "6", "-parse-as-library",
                            ROOT / "Core/DeckSteamRecovery.swift", swift, "-o", exe], check=True)
            subprocess.run([exe], check=True, timeout=10)
