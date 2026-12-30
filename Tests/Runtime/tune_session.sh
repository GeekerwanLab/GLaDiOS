#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
set -euo pipefail
app=$1
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
profiles="$temp/Library/Application Support/GameConfigs"
mkdir -p "$profiles"
# Redirect filesystem roots, build metadata and thermal inputs. Use the device's actual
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
    ('Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String', 'SessionTrial.fexBuild'),
    ('Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String', 'SessionTrial.fexSeries'),
    ("if process.isLowPowerModeEnabled", "if false"),
    ("if process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue", "if false"),
])
# Keep the real settings projection and final partner writer. Only the
# installer planner below them needs the rest of the Steam client.
partner = Path("App/Integration/DeckPartnerPlan.swift").read_text()
end = partner.index("    /// Only inspect Steam's public Windows handoff")
(out / "Partner.swift").write_text(partner[:end] + "}\n#endif\n")
PY
xcrun swiftc -parse-as-library -import-objc-header "$app/../../build/madeira_cfg.h" \
    Core/DeckTune*.swift Core/{DeckLanguage,DeckPoolLayout,DeckProductText}.swift \
    "$app"/{AutoTuneCore,AutoTuneRules.generated,AutoTuneAsk}.swift \
    "$temp"/{AutoTune,MadeiraConfig,DeckTuneLive,Partner}.swift \
    App/Integration/{DeckFEXOptions,DeckTuneEvidence,DeckTuneSteam}.swift Tests/Runtime/{TuneSession,TuneLaunch,TuneFEX}.swift -o "$temp/trial"
HOME="$temp" CFFIXED_USER_HOME="$temp" MADEIRA_DOCS_DIR="$profiles" "$temp/trial" "$profiles"
# Use a separate home. No writer, analysis worker or launch overlay is active.
read_home="$temp/profile-reads"
read_profiles="$read_home/Library/Application Support/GameConfigs"
mkdir -p "$read_profiles"
env -i HOME="$read_home" CFFIXED_USER_HOME="$read_home" MADEIRA_DOCS_DIR="$read_profiles" \
    "$temp/trial" "$read_profiles" profile-reads
# Get an independent startup snapshot for the inherited-settings fixture.
home="$temp/launcher"
profiles="$home/Library/Application Support/GameConfigs"
mkdir -p "$profiles"
HOME="$home" CFFIXED_USER_HOME="$home" MADEIRA_DOCS_DIR="$profiles" "$temp/trial" "$profiles" inherited

# Repeat the limit and handoff cases with the actual research profile.
home="$temp/research"
profiles="$home/Library/Application Support/GameConfigs"
contents="$temp/Probe.app/Contents"
mkdir -p "$profiles" "$contents/MacOS"
cp "$temp/trial" "$contents/MacOS/trial"
python3 -B - "$contents/Info.plist" <<'PY'
import plistlib, sys
from pathlib import Path
sys.path.insert(0, str(Path('Tools/Build').resolve()))
from translator import RESEARCH_SHA256
Path(sys.argv[1]).write_bytes(plistlib.dumps(dict(CFBundleExecutable="trial",
    CFBundleVersion="1023", IDeckBuild="dev",
    CFBundleIdentifier="org.gladios.tests.profile", GLaDiOSFEXProfile="research-integer",
    GLaDiOSFEXSeries=RESEARCH_SHA256["integer"])))
PY
HOME="$home" CFFIXED_USER_HOME="$home" MADEIRA_DOCS_DIR="$profiles" "$contents/MacOS/trial" "$profiles" research

# One on-disk confirmation, different launcher environments. No user file changes.
home="$temp/restart"
profiles="$home/Library/Application Support/GameConfigs"
mkdir -p "$profiles"
research_restart() {
    local mode=$1
    shift
    env -i HOME="$home" CFFIXED_USER_HOME="$home" MADEIRA_DOCS_DIR="$profiles" \
        "$@" "$contents/MacOS/trial" "$profiles" "$mode" research-restart
}
research_restart seed GLADIOS_FEX_SIMD=0
research_restart same GLADIOS_FEX_SIMD=0 MADEIRA_ENV_LOCKED=UNRELATED
research_restart changed GLADIOS_FEX_SIMD=1
research_restart changed gladios_fex_simd=0
research_restart changed GLADIOS_FEX_SIMD=0 MADEIRA_ENV_LOCKED=GLADIOS_FEX_SCALAR
research_restart changed
research_restart same GLADIOS_FEX_SIMD=0
# Another package can have the same local build ID and game configuration.
python3 -B - "$contents/Info.plist" <<'PY'
import plistlib, sys
from pathlib import Path
sys.path.insert(0, str(Path('Tools/Build').resolve()))
from translator import RESEARCH_SHA256
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info.update(GLaDiOSFEXProfile="research-vector", GLaDiOSFEXSeries=RESEARCH_SHA256["vector"])
path.write_bytes(plistlib.dumps(info))
PY
research_restart changed GLADIOS_FEX_SIMD=0
echo "PASS: research trial identity across launcher restarts"

# Preserve the build label and reviewed series while changing the profile.
home="$temp/standard-choice"
profiles="$home/Library/Application Support/GameConfigs"
mkdir -p "$profiles"
for profile in standard-apple-m1 standard; do
    python3 -B - "$contents/Info.plist" "$profile" <<'PY'
import plistlib, sys
from pathlib import Path
sys.path.insert(0, str(Path('Tools/Build').resolve()))
from translator import STANDARD_SHA256
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info.update(GLaDiOSFEXProfile=sys.argv[2], GLaDiOSFEXSeries=STANDARD_SHA256)
path.write_bytes(plistlib.dumps(info))
PY
    research_restart standard-choice
done

# A stale ordinary confirmation can also exist without any manual FEX menu.
# Keep the temporary NVIDIA launch setting out of the stored entry.
for pair in "standard-apple-m1 standard" "integer vector"; do
    for expected in same changed; do
        home="$temp/ordinary-${pair%% *}-$expected"
        profiles="$home/Library/Application Support/GameConfigs"
        mkdir -p "$profiles"
        for step in seed "$expected"; do
            profile=${pair%% *}
            if test "$step" = changed; then profile=${pair##* }; fi
            python3 -B - "$contents/Info.plist" "$profile" <<'PY'
import plistlib, sys
from pathlib import Path
sys.path.insert(0, str(Path('Tools/Build').resolve()))
from translator import RESEARCH_SHA256, STANDARD_SHA256
path, name = Path(sys.argv[1]), sys.argv[2]
info = plistlib.loads(path.read_bytes())
info.update(GLaDiOSFEXProfile="research-" + name if name in RESEARCH_SHA256 else name,
            GLaDiOSFEXSeries=RESEARCH_SHA256.get(name, STANDARD_SHA256))
path.write_bytes(plistlib.dumps(info))
PY
            research_restart "ordinary-$step"
        done
    done
done

# The same native ring as the HUD, two independent readers. Only the test
# clock, the menu and system services are substitutes.
for unit in BCDFrameRing BCDPauseGate; do
    xcrun clang -std=c11 -Wall -Werror -O2 -I "$app" -c "$app/$unit.c" -o "$temp/$unit.o"
done
xcrun swiftc -parse-as-library -import-objc-header "$app/BCDFrameRing.h" \
    "$temp"/{BCDFrameRing,BCDPauseGate}.o "$app/BCDSessionCore.swift" \
    Core/DeckLanguage.swift Core/DeckTune*.swift App/Integration/DeckTuneSampler.swift Tests/Runtime/TuneSampler.swift \
    -o "$temp/sampler"
for language in en zh-Hans; do
    "$temp/sampler" -GLaDiOS.interfaceLanguage "$language"
done
