# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run from macOS with Xcode: python3 -B Tests/Runtime/home_focus.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

groups = {"hero-action", "home-return", "detail-check", "rail-edge", "download-route"}
if len(sys.argv) < 2 or set(sys.argv[2:]) - groups:
    raise SystemExit(f"Usage: {sys.argv[0]} <restored-source-root> [groups from {sorted(groups)}]")

base = Path(__file__).resolve().parents[2]
ref = Path(sys.argv[1]).resolve() / "app/Madeira"
work = tempfile.TemporaryDirectory()
d = Path(work.name)


def span(src, start, end):
    i = src.index(start)
    return src[i:src.index(end, i)]


# Keep registration, layer restoration, movement and the actual focus modifier.
# Leave out device observers and hardware input polling.
src=(ref/'BCDFocus.swift').read_text()
f=src[:src.index('import ')]+'import SwiftUI\n'
f+=span(src,'enum BCDMove {','enum BCDRailPosition {')
f+=span(src,'@MainActor final class BCDFocus:', '    var enabled = true {')
f+='    var enabled = true\n    var steer: ((BCDMove) -> Bool)?\n'
f+=span(src,'    // MARK: Registration','    // MARK: Controllers')+'}\n'
f+=span(src,'private struct DeckFocusPlacement:', '    /// A scroll target for the controller')+'}\n'
(d/'Focus.swift').write_text(f)

# Keep the real rail and controller actions. Replace artwork, launches and I/O.
home=(base/'App/Views/DeckHome.swift').read_text()
detail=(base/'App/Views/DeckDetails.swift').read_text()
src=span(home,'import SwiftUI','    var canPlay: Bool {')
src+='''
    var canPlay: Bool { true }
    var action: String { game.id }
    private func primary() { nav.opened=game }
    var body: some View {
        VStack {
            Text(verbatim:game.id)
'''+span(home,'            let layout=m.stackActions','            if let id = game.deckSteamID')+'        }\n    }\n}\n'
src+=span(home,'private struct DeckRail: View {','struct DeckPoster: View {')
src+='''
struct SampleDetail: View {
    let events: Events
    let type = DynamicTypeSize.medium
    @State private var checkingCPU:Int?
    @State private var cpuNotice:String?
    var body: some View {
        checkArchitecture(42,DeckMetrics())
            .onChange(of:checkingCPU,initial:true) { _, state in events.cpu=state }
    }
'''+span(detail,'    private func checkArchitecture(', '        .task(id:checkingCPU) {')+'    }\n}\n'
kit=(base/'App/Views/DeckKit.swift').read_text()
src+=span(kit,'enum DeckInk {','\n}')+'\n}\n'
(d/'Views.swift').write_text(src)

subprocess.run([
    "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", "-whole-module-optimization",
    d/"Focus.swift", d/"Views.swift", base/"Core/DeckPalette.swift", base/"Core/DeckLanguage.swift", base/"Core/DeckFocusLayout.swift",
    base/"App/Integration/DeckShellRoute.swift", Path(__file__).with_name("HomeFocus.swift"),
    "-o", d/"check",
], check=True)
sys.exit(subprocess.run([d/"check", *sys.argv[2:]]).returncode)
