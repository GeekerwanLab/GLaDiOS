#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Run the real Steam launch writer and native parser against the public list.
set -euo pipefail
native="$1"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 -B - "$native" "$tmp" <<'PY'
from pathlib import Path
import plistlib
import sys

native, tmp = map(Path, sys.argv[1:])
# The app generator emits an XML project and localized session messages.
# Check its actual Sources phase and the restored entry points.
app = native / 'app/Madeira'
startup = (app / 'MadeiraApp.swift').read_text()
assert startup.index('StikJITHelper.stageSocialClubSpace()') < startup.index('bootstrap.init()')
jit = (app / 'StikJITHelper.swift').read_text()
hold = jit[jit.index('    static let scLayout2Alias:'):jit.index('    // 0 treats JIT as ready')]
(tmp / 'SocialClub.swift').write_text('import Foundation\nenum StikJITHelper {\n' + hold + '}\n'
                                    + Path('Tests/Runtime/SocialClubSpace.swift').read_text())
objects = plistlib.loads((app.parent / 'Madeira.xcodeproj/project.pbxproj').read_bytes())['objects']
target, = [o for o in objects.values() if o['isa'] == 'PBXNativeTarget' and o['name'] == 'Madeira']
phase, = [objects[k] for k in target['buildPhases'] if objects[k]['isa'] == 'PBXSourcesBuildPhase']
sources = [Path(objects[objects[k]['fileRef']]['path']).name for k in phase['files']]
for name in ('DockGameEnd.swift', 'WineProcessBridge.m', 'DeckPartnerPlan.swift', 'DeckTuneSteam.swift', 'DeckDockRecorder.swift'):
    assert sources.count(name) == 1, name
library = (app / 'Library.swift').read_text()
poll = library.split('private func poll() {', 1)[1].split('\n    }', 1)[0]
assert poll.index('if wine_process_is_running() != 0') < poll.index('watchDockGameEnd()')
assert poll.index('watchDockGameEnd()') < poll.index('else if wineserver_is_running() == 0') < poll.index('if sawProcess { finish() }')
assert poll.count('watchProgramEnd()') == 2 and poll.count('watchDockGameEnd()') == 1
assert 'if stage.last == nil { watchProgramEnd() } } else { watchProgramEnd() }' in ' '.join(poll.split())
assert poll.index('watchProgramEnd()') < poll.index('watchDockGameEnd()')
report = library.split('private func exitReport() -> String? {', 1)[1].split('\n    }', 1)[0]
order = [report.index(step) for step in (
    'wine_crash_exit_status(&status)', 'SessionEndRules.message(exitCode: code)',
    'if status == 0xC0000018, let mb = StikJITHelper.exeWindowWidenFailedMB',
    'if status == 0xC0000142 || status == 0xC0000018', 'let name = ExitWords.failedLibrary(inTail: tail)',
    'return ExitWords.libraryStart(name)', 'ExitWords.windowTooSmall(programMiB: program, windowMB: window)',
    'switch status {', 'case 0xC0000005: kind =')]
assert order == sorted(order)
assert 'drewFrames && MadeiraConfig.flag("MADEIRA_DOCK_END_AFTER_CLEAN_EXIT", fallback: false)' in library
assert 'DeckDockRecorder.recovered(table, places: .standard, drewFrames: drewFrames)' in library
chain = ['let recovered = asked ? nil : DeckDockRecorder.recovered(table, places: .standard, drewFrames: drewFrames)',
         'let endTable = recovered ?? DeckPartnerPlan.hotPursuitEnd(table, enabled: deckHotPursuit, rendered: rendered, closing: asked)',
         'DeckWitcherExit.verdict(endTable, steamID: activeEntry?.steamAppID,',
         'closeRenderedCleanExit: closeRenderedCleanExit || (deckHotPursuit && drewFrames && !asked &&',
         'recovered != nil) {']
assert all(library.count(call) == 1 for call in chain)
positions = [library.index(call) for call in chain]
assert positions == sorted(positions)
assert 'wine_session_dock_game_quit(0)' in library.split('case .renderedCleanExit(', 1)[1].split('\n    }', 1)[0]
settings = (app / 'BCDSettingsSections.swift').read_text()
row = settings.split('row(.memoryPool, "Helper memory"', 1)[1].split(')\n', 1)[0]
assert 'Works without the swap file.' in row and 'Experimental.' in row and 'enabled:' not in row
assert '助手额外提供的内存' in settings and 'Extra Memory from Helper' in settings
assert 'enabled: backend.value(.swap) != "" || backend.value(.memoryPool) != ""' in settings
screen = (app / 'DockStartScreen.swift').read_text()
(tmp / 'Screen.swift').write_text('import Foundation\n' + screen[screen.index('// MARK: - Rules'):screen.index('// MARK: - Model')])
# Use the app's own build filters and fileText. Only the network-backed
# RecommendationsStore is outside this offline fixture.
recommendation = (app / 'GameRecommendations.swift').read_text()
(tmp / 'Profile.swift').write_text(recommendation[:recommendation.index('    private static let lock = NSLock()')] + '}\n')
# The host has no IPA metadata. Substitute only the device memory and series.
for name in ('DeckPartnerPlan', 'DeckFEXOptions'):
    src = (Path('App/Integration') / (name + '.swift')).read_text()
    if name == 'DeckPartnerPlan':
        src = src[:src.index("    /// Only inspect Steam's public Windows handoff")] + '}\n#endif\n'
        src = src.replace('ProcessInfo.processInfo.physicalMemory', 'Trial.memory')
    key = 'Bundle.main.object(forInfoDictionaryKey: "GLaDiOSRDR2FEXSeries")'
    assert src.count(key) == 1
    src = src.replace(key + ' as? String', 'Trial.series').replace(key, 'Trial.series')
    (tmp / (name + '.swift')).write_text(src)
PY
xcrun swiftc -parse-as-library "$tmp/SocialClub.swift" -o "$tmp/social-club"
mkdir -p "$tmp/social-home/Documents"
HOME="$tmp/social-home" CFFIXED_USER_HOME="$tmp/social-home" "$tmp/social-club" "$tmp/social-home"
xcrun swiftc -parse-as-library -import-objc-header "$native/build/madeira_cfg.h" \
  Core/DeckLanguage.swift "$tmp"/{DeckPartnerPlan,DeckFEXOptions,Screen,Profile}.swift \
  "$native/app/Madeira"/{MadeiraConfig,DockGameEnd,GameRecommendationsList}.swift \
  App/Integration/DeckDockRecorder.swift Tests/Runtime/RDR2Session.swift -o "$tmp/session"
for language in en zh-Hans; do
    dir="$tmp/$language"
    mkdir -p "$dir/Documents"
    HOME="$dir" CFFIXED_USER_HOME="$dir" MADEIRA_DOCS_DIR="$dir/Documents" \
        "$tmp/session" "$native/recommended/recommendations.json" "$dir" -GLaDiOS.interfaceLanguage "$language"
done
