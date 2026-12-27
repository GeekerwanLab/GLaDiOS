#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
set -euo pipefail
app=$1
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
mkdir "$temp/profiles"
# Only redirect filesystem roots and thermal inputs. Use the device's actual
# marker, launch export, config parser, compatibility and streaming log code.
python3 -B - "$app" "$temp" <<'PY'
from pathlib import Path
import sys
app, out = map(Path, sys.argv[1:])
def adapt(source, changes):
    text = source.read_text()
    for before, after in changes:
        assert text.count(before) == 1, before
        text = text.replace(before, after)
    (out / source.name).write_text(text)
adapt(app / "MadeiraConfig.swift", [
    ("FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first", "GameProfile.directory")
])
adapt(app / "AutoTune.swift", [("import Foundation", "import Foundation\nimport Combine")])
adapt(Path("App/Integration/DeckTuneLive.swift"), [
    ("if process.isLowPowerModeEnabled", "if false"),
    ("if process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue", "if false"),
])
PY
xcrun swiftc -parse-as-library Core/DeckTune*.swift Core/DeckProductText.swift \
    "$app"/{AutoTuneCore,AutoTuneRules.generated,AutoTuneAsk}.swift \
    "$temp"/{AutoTune,MadeiraConfig,DeckTuneLive}.swift \
    App/Integration/DeckTuneEvidence.swift Tests/Runtime/TuneSession.swift -o "$temp/trial"
"$temp/trial" "$temp/profiles"

# The same native ring as the HUD, two independent readers. Only the test
# clock, the menu and system services are substitutes.
for unit in BCDFrameRing BCDPauseGate; do
    xcrun clang -std=c11 -Wall -Werror -O2 -I "$app" -c "$app/$unit.c" -o "$temp/$unit.o"
done
xcrun swiftc -parse-as-library -import-objc-header "$app/BCDFrameRing.h" \
    "$temp"/{BCDFrameRing,BCDPauseGate}.o "$app/BCDSessionCore.swift" \
    Core/DeckTune*.swift App/Integration/DeckTuneSampler.swift Tests/Runtime/TuneSampler.swift \
    -o "$temp/sampler"
"$temp/sampler"
