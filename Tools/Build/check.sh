#!/bin/bash
# Test the public NGX ABI, session hooks, display adapter, receipts and CPU-side recorder.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
native=$(cd "$1" && pwd)
tests="$root/Tests/Runtime"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
python3 -B Tools/Localization/verify.py
swift test --scratch-path "$tmp/SwiftTests" -c release
bash Tests/Runtime/languages.sh "$(swift build --scratch-path "$tmp/SwiftTests" -c release --show-bin-path)"
xcrun swiftc -parse-as-library Core/DeckPoolLayout.swift \
    Runtime/Base/LocalChinese/{EarlySpace,WukongCheck}.swift Runtime/Launch/DeckSpaceLease.swift \
    "$tests/LaunchLease.swift" -o "$tmp/lease"
"$tmp/lease"
# Use the same process classification and host verdict as the integrated app.
{ echo 'import Foundation'
  sed -n '/^\/\/ MARK: - Rules/,/^\/\/ MARK: - Model/p' "$native/app/Madeira/DockStartScreen.swift"
} > "$tmp/LaunchRules.swift"
xcrun swiftc -parse-as-library Core/DeckPoolLayout.swift "$tmp/LaunchRules.swift" \
    "$native/app/Madeira/DockGameEnd.swift" App/Integration/DeckWitcherExit.swift \
    "$tests/WitcherExit.swift" -o "$tmp/witcher-exit"
"$tmp/witcher-exit"
grep -Fq 'DeckWitcherExit.verdict(endTable, steamID: activeEntry?.steamAppID' "$native/app/Madeira/Library.swift"
xcrun swiftc -swift-version 6 -parse-as-library Core/{DeckLanguage,DeckLoopbackEndpoint,DeckVPNPlan}.swift \
    App/Integration/DeckJITNetwork.swift "$tests/ThirdPartyVPN.swift" -o "$tmp/third-party-vpn"
mkdir "$tmp/vpn-home"
HOME="$tmp/vpn-home" CFFIXED_USER_HOME="$tmp/vpn-home" "$tmp/third-party-vpn"
python3 -B "$native/tests/host/check-anon-store-flush.py"
for check in alias-release anon-adjacent self-write pool-low-images pool-placement lean-diag ctx-fp thread-sample-syscall; do
    python3 -B "$native/tests/host/check-$check.py"
done
python3 -B "$tests/stellar_pool.py" "$native"
python3 -B "$tests/check_jit_alias_slots.py" "$native"
python3 -B "$tests/check_fault_state.py" "$native" --require-high-va
python3 -B "$tests/check_reclaim_exec_alias.py" "$native"
python3 -B "$tests/check_wine_returns.py" "$native"
python3 -B "$tests/Translation/check_environment.py" "$native" "${@:2}"
python3 -B "$tests/game_profile_read.py" "$native"
python3 -B "$tests/game_config_migration.py" "$native"
python3 -B "$native/tests/host/check-touch-gamepad.py"
python3 -B "$native/tests/host/check-gamepad.py"
python3 -B "$native/tests/host/check-hidpad.py"
python3 -B "$native/tests/host/check-pad-output.py"
python3 -B "$tests/check_private_release.py" "$native"
python3 -B "$tests/check_gpu_timestamps.py" "$native"
python3 -B "$tests/check_xess_depth.py" "$native"
python3 -B - "$native/build/ntdll-unix/virtual_ios.c" "$tmp/pool_readout.h" <<'PY'
from pathlib import Path
import sys
source, header = map(Path,sys.argv[1:])
text = source.read_text()
def extract(signature):
    start = text.index(signature)
    return text[start:text.index('\n}',start)+2]
header.write_text('\n'.join(map(extract, [
    'static size_t ios_pool_hole_between(', 'static size_t ios_pool_holes_between(',
    'void madeira_hud_jit_pool(']))+'\n')
PY
xcrun clang -std=c11 -O2 -Wall -Werror -I "$tmp" "$tests/PoolReadout.c" -o "$tmp/pool-readout"
"$tmp/pool-readout"
app="$native/app/Madeira"
bash Tests/Runtime/cloud_progress.sh "$app"
bash "$tests/log_writes.sh" "$app" "$tmp"
bash "$tests/rdr2_session.sh" "$native"
rdr2=$(python3 -B - "$native" <<'PY3'
from pathlib import Path
import sys
from Tools.Build import rdr2_runtime as runtime
native = Path(sys.argv[1])
pair = runtime.locked()
assert bool(pair) == (native / 'app/Madeira/DeckRDRTranslator.h').is_file()
if pair:
    for name in pair:
        root = native if name == runtime.BCD else native / 'dxmt'
        assert runtime.fingerprint(root, name) in runtime.RESTORED[name].values()
    print('--rdr2-runtime')
PY3
)
if [[ -n "$rdr2" ]]; then
    python3 -B "$tests/check_fex_service.py" "$native"
    # The standalone UI fixtures use BCD strings and an OpenStep project.
    # rdr2_session.sh exercises the bilingual app and XML target above.
    for check in hoi4-recent sc-layout sc-cef-gate rdr2-service-env rdr2-va-hold swap-cap swap-coverage \
                 pool-code-policy pool-carve-merge pool-code-exit pool-startup-budget; do
        python3 -B "$native/tests/host/check-$check.py"
    done
fi
# Compile the real list navigation against the restored model, without drawing a view.
sed '/^struct BCDDownload:/,$d' "$app/BCDStore.swift" > "$tmp/GridModel.swift"
{
    cat "$tests/LibraryGrid.swift"
    echo 'extension GridCheck {'
    sed -En '/^    (@inline\(never\) )?private func (setGrid|restoreGridFocus|gameAction)\(/,/^    }$/p' App/Views/DeckLibrary.swift
    echo '}'
} > "$tmp/GridCheck.swift"
xcrun swiftc Core/DeckLanguage.swift -swift-version 6 -O -parse-as-library Core/{DeckCatalog,DeckCollections}.swift \
    App/Integration/DeckHub.swift "$tests/LibraryRefresh.swift" "$tmp"/{GridModel,GridCheck}.swift -o "$tmp/library-grid"
"$tmp/library-grid"
# Use the engine's real value types and per-device frame choices, without its
# SwiftUI palette or any calls to the renderer, live logs or file system.
{
    echo 'import Foundation'
    sed -n '/^enum BCDSessionTab:/,/^}/p; /^enum BCDSessionTone:/,/^    case normal,/p' "$app/BCDSession.swift"
    echo '}'
    sed -n '/^struct BCDChoice:/,/^    func close()$/p' "$app/BCDSession.swift"
    echo '}'
    echo 'extension MenuFixture {'
    sed -n '/^    var deckRateSection: BCDMenuSection {/,/^    }$/p' "$app/BCDSessionLive.swift"
    echo '}'
} > "$tmp/MenuModel.swift"
xcrun swiftc -swift-version 6 -parse-as-library Core/DeckLanguage.swift App/Integration/DeckSessionDirectory.swift \
    "$tmp/MenuModel.swift" "$tests/SessionDirectory.swift" -o "$tmp/session-directory"
"$tmp/session-directory"
xcrun clang -std=c11 -O2 -Wall -Werror -I"$app" "$tests/StartMenuBrand.c" -o "$tmp/start-menu-brand"
"$tmp/start-menu-brand" "$tmp/start-menu-fixture"
xcrun clang -std=c11 -fshort-wchar -O2 -Wall -Wextra -Werror "$tests/ToolHost.c" -o "$tmp/tool-host"
"$tmp/tool-host"
xcrun swiftc Core/DeckLanguage.swift -swift-version 6 -O -parse-as-library "$app"/BCDEpic/{EpicFormats,EpicCloudSaves}.swift \
    "$tests/EpicCloudUpload.swift" -o "$tmp/epic-cloud-upload"
"$tmp/epic-cloud-upload"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library -swift-version 6 -O \
    Core/{DeckFileRoot,DeckFileBatch,DeckFileChanges,DeckPatchDownload}.swift \
    "$tests/FileDownload.swift" -o "$tmp/file-download"
python3 -B "$tests/download_files.py" "$tmp/file-download"
if [[ -f Core/DeckLanguage.swift ]]; then
    xcrun swiftc -swift-version 6 -O -parse-as-library -D EPIC_BACKUP_LANGUAGE_TEST Core/DeckLanguage.swift \
        "$app"/BCDEpic/{EpicFormats,EpicCloudSaves}.swift "$tests/EpicCloudBackup.swift" -o "$tmp/backup-language"
    for lang in en zh-Hans; do
        HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$tmp/backup-language" --switch -AppleLanguages "($lang)"
        HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$tmp/backup-language" -AppleLanguages "($lang)"
    done
else
    xcrun swiftc Core/DeckLanguage.swift -swift-version 6 -O -parse-as-library "$app"/BCDEpic/{EpicFormats,EpicCloudSaves}.swift \
        "$tests/EpicCloudBackup.swift" -o "$tmp/epic-cloud-backup"
    "$tmp/epic-cloud-backup"
fi
# Cancel a finished staging job before its plan reaches the main actor.
xcrun swiftc Core/DeckLanguage.swift -swift-version 6 -O -parse-as-library \
    Core/{DeckFileRoot,DeckFileBatch,DeckFileChanges,DeckFileFilter}.swift \
    App/Integration/{DeckFileInbox,DeckFileModel}.swift "$tests/FileStage.swift" -o "$tmp/file-stage"
for language in en zh-Hans; do
    "$tmp/file-stage" -GLaDiOS.interfaceLanguage "$language"
done
bash "$tests/windows_session.sh" "$app" "$tmp"
xcrun swiftc Core/DeckLanguage.swift -O -parse-as-library "$app"/{DockReset,BCDGameSetupRules,BCDGameSetup/BCDRegistryEdit}.swift \
    Core/DeckFileRoot.swift App/Integration/{DeckLauncherFont,DeckWineFonts}.swift \
    "$tests/LauncherFont.swift" -o "$tmp/launcher-font"
tar -xzf "$app/prefix-template.tar.gz" -C "$tmp" prefix/system.reg prefix/user.reg prefix/drive_c/windows/Fonts
font="$HOME/Library/Caches/GeekerwanLab/iDeck/1023/NotoSansCJKsc-Regular.otf"
if [[ -f "$font" ]]; then
    "$tmp/launcher-font" "$tmp/prefix" "$font"
else
    "$tmp/launcher-font" "$tmp/prefix"
fi
# Exercise the staged VC++ selection and Wine's installer with no downloads.
awk '/^import Foundation$/ { active=1 } /^\/\/ MARK: - Model/ { exit } active' "$app/WineMono.swift" > "$tmp/Mono.swift"
awk '/^import Foundation$/ { active=1 } /^\/\/ MARK: - Download/ { exit } active' "$app/VCRuntimeDownload.swift" > "$tmp/VC.swift"
xcrun clang -c -O2 -I "$app" "$app/BCDCab.c" -o "$tmp/BCDCab.o"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library -I "$app" -import-objc-header "$app/BCDCab.h" \
    "$tmp/Mono.swift" "$tmp/VC.swift" "$tests/SteamRuntime.swift" "$tmp/BCDCab.o" -lz -o "$tmp/vc"
"$tmp/vc"
bash Tests/Runtime/mac_games.sh "$app" "$tmp/mac-games"
bash Tests/Runtime/mac_install_scan.sh "$native"
# Check the restored settings copy and the actual LAN name without signing in.
{
    echo 'import Foundation'
    sed -n '/^enum BCDSteamLAN {/,/^}/p' "$app/BCDAccounts.swift"
    sed -n '/^enum SteamLANSetting {/,/^}/p' "$app/SwiftSteam/Content/SteamLANPeer.swift"
} >"$tmp/LAN.swift"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$tmp/LAN.swift" "$tests/SteamLAN.swift" -o "$tmp/lan"
"$tmp/lan"
# Run the restored settings reader without the device memory probe.
{
    echo 'import Foundation'
    echo 'import Combine'
    sed -n '/^enum SyncEngine:/,/^}/p; /^enum RuntimeMemorySyncSettings {/,/^}/p' "$app/Library.swift"
    sed -n '/^enum BCDMemoryKey:/,/^}/p' "$app/BCDSettingsSections.swift"
    sed -n '/^private enum BCDLiveKey {/,/^    static let backgroundCPU =/p' "$app/BCDSettingsLive.swift"
    echo '}'
    echo '@MainActor final class BCDMemoryLive {'
    echo '    private static func measure() -> Int { 0 }'
    sed -n '/^@MainActor final class BCDMemoryLive:/,/^}/p' "$app/BCDSettingsLive.swift" | sed -En '
        /^    (@Published |init\(\)|func value\()/p
        /^    private (static )?func (key|read|minutes)\(/,/^    }/p
        /^    func (refresh|setSchedHints)\(/,/^    }/p'
    echo '}'
} > "$tmp/MemorySettings.swift"
xcrun swiftc Core/DeckLanguage.swift -j1 -parse-as-library "$app"/{MadeiraConfig,BCDBackgroundCPU,BCDSchedHints}.swift \
    "$tmp/MemorySettings.swift" "$tests/ConfigOverrides.swift" -o "$tmp/config-overrides"
config_home="$(cd "$tmp" && pwd -P)/config-home"
mkdir "$config_home"
HOME="$config_home" CFFIXED_USER_HOME="$config_home" "$tmp/config-overrides" "$config_home"
xcrun clang -std=c11 -O2 -Wall -Werror -I "$app/Winios" "$tests/StackWatch.c" \
    "$app/BCDFrameRing.c" "$app/BCDPauseGate.c" -pthread -o "$tmp/stack-watch"
"$tmp/stack-watch"
xcrun clang -std=c11 -O2 -Wall -Werror -I "$app/Winios" "$tests/PadNotifications.c" \
    "$app/Winios/WiniosGamepad.c" -pthread -o "$tmp/pad-changes"
"$tmp/pad-changes"
sed -e '/^import UIKit$/d' -e '/^import SwiftUI$/d' "$app/TouchGamepad.swift" > "$tmp/TouchGamepad.swift"
printf '#include "WiniosGamepad.h"\n#include "DeckPadChange.h"\n' > "$tmp/TouchSwitch.h"
xcrun clang -std=c11 -O2 -Wall -Werror -I "$app/Winios" -c "$app/Winios/WiniosGamepad.c" -o "$tmp/TouchSwitch.o"
xcrun swiftc -O -parse-as-library -I "$app/Winios" -import-objc-header "$tmp/TouchSwitch.h" \
    "$tmp/TouchGamepad.swift" "$tests/TouchSwitch.swift" "$tmp/TouchSwitch.o" -o "$tmp/touch-switch"
"$tmp/touch-switch"
python3 -B "$root/Tests/Controls/visibility.py" "$native"
python3 -B "$native/tests/host/check-bcd-turbo.py" --require-swift --skip-preview
bash "$tests/touch_turbo.sh" "$app"
xcrun clang -std=c11 -O2 -Wall -Werror -I "$app/Winios" "$tests/NFSWindow.c" \
    -pthread -o "$tmp/nfs-window"
"$tmp/nfs-window"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$app"/{BCDGraphicsScan,BCDReadinessCore}.swift \
    "$tests/Readiness.swift" -o "$tmp/readiness"
"$tmp/readiness"
# Exercise the restored artwork loader, ImageIO decoder and glow on macOS with gated local input.
{
    cat "$tests/Artwork.swift"
    sed -n '/^@MainActor final class BCDArt {/,/^}/p' "$app/BCDArt.swift" | sed '/^    static var budget:/,/^    }/d'
    echo 'enum ArtworkDecoder {'
    sed -n '/^    static func decode(_ data:/,/^}/p; /^struct BCDGlow {/,/^}/p' "$app/BCDArt.swift"
} > "$tmp/Artwork.swift"
xcrun swiftc -parse-as-library -swift-version 5 -O Core/DeckArtRetry.swift "$tmp/Artwork.swift" -o "$tmp/artwork"
"$tmp/artwork"
python3 -B - "$app/BCDStartingScreen.swift" "$tmp/StartStatus.swift" <<'PY'
from pathlib import Path
import sys
source, output = map(Path,sys.argv[1:])
s = source.read_text()
output.write_text('import Foundation\n' + s[s.index('enum BCDStartStep:'):s.index('@MainActor final class BCDStartingFeed')] +
                  s[s.index('enum BCDDockStart {'):s.index('// MARK: - The screen\n')])
PY
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$tmp/StartStatus.swift" "$tests/SignInWait.swift" -o "$tmp/sign-in"
"$tmp/sign-in"
python3 -B - "$app/AutoTune.swift" "$tmp/Headline.swift" <<'PY'
from pathlib import Path
import sys
source, output = map(Path, sys.argv[1:])
s = source.read_text()
i = s.index("struct AutoTuneOffer: Equatable {")
j = s.index("    static func outcomeText(", i)
output.write_text("import Foundation\n" + s[i:s.index("    var message: String {", i)] + s[j:s.index("\n}", j)+2])
PY
xcrun swiftc Core/DeckLanguage.swift -parse-as-library Core/DeckProductText.swift Core/DeckTune*.swift "$app"/{AutoTuneCore,AutoTuneRules.generated}.swift \
    "$tmp/Headline.swift" "$tests/AutoTuneExit.swift" -o "$tmp/ending"
for language in en zh-Hans; do
    "$tmp/ending" -GLaDiOS.interfaceLanguage "$language" $rdr2
done
python3 -B Tests/Runtime/date_labels.py "$native"
bash Tests/Runtime/tune_session.sh "$app"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$app"/{BCDMods,BCDGameSetupTables,BCDAspectRatioMods}.swift \
    "$app"/BCDMods/{BCDModPackages,BCDModImport,BCDAspectRatioInstaller,DeckModArchive}.swift \
    "$tests/AspectRatio.swift" -lz -o "$tmp/aspect"
"$tmp/aspect" "$app/aspect-ratio-catalog.json"
python3 -B Tests/Deployment/check_display.py "$native/app/Madeira"
python3 -B Tests/Deployment/check_options.py "$native/app/Madeira"
python3 -B Tests/Runtime/dlc_summary.py "$app"
python3 -B Tests/Deployment/check_brand.py "$native/app/Madeira"
python3 -B Tests/Deployment/check_stores.py "$native"
python3 -B Tests/Deployment/check_partners.py "$native"
python3 -B Tests/Deployment/check_ea_pools.py "$native"
FEX_SRC="$native/FEX" python3 -B "$native/tests/host/check-fex-hot-smc-pages.py"
python3 -B Tests/Deployment/check_badges.py "$native"
python3 -B Tests/Deployment/check_pipeline.py "$native"
python3 -B Tests/Deployment/check_pipeline.py "$native" --trial
python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'
# Compile the actual persisted fields and setter without linking UIKit or the
# rest of the library. This exercises Swift's synthesized Codable behaviour.
python3 -B - "$native/app/Madeira" "$tmp/DisplayEntry.swift" <<'PY'
import sys
from pathlib import Path
host,output=map(Path,sys.argv[1:])
source=(host/'Library.swift').read_text()
i=source.index('    var resolution = ResolutionChoices.defaultValue {')
j=source.index('    /// How the monitor is scaled',i)
output.write_text('import Foundation\nstruct DisplayEntry: Codable {\n'+source[i:j]+'}\n')
PY
xcrun swiftc -parse-as-library Core/DeckDisplayPolicy.swift "$native/app/Madeira/GuestDisplay.swift" "$tmp/DisplayEntry.swift" "$tests/GuestMonitor.swift" -o "$tmp/monitor"
"$tmp/monitor"
python3 -B - "$native/app/Madeira" "$tmp" <<'PY'
import sys
from pathlib import Path
host,temp=map(Path,sys.argv[1:])
s=(host/'BCDPresentFXLive.swift').read_text()
for name in ['Adapter','Receipt']:
    i=s.index('enum BCDLocalFX'+name+' {')
    j=s.index('\n}',i)+2
    (temp/(('Engine' if name=='Adapter' else '')+name+'.swift')).write_text('import Foundation\n'+s[i:j]+'\n')
s=(host/'WineProcessBridge.m').read_text()
i=s.index('/* Steam starts Wine')
j=s.index('\n            }',s.index('dprintf(STDERR_FILENO, "[fx-bridge]',i))+14
(temp/'LinkSection.h').write_text(s[i:j]+'\n')
PY
xcrun clang -fobjc-arc -Wall -Werror -framework Foundation -I"$tmp" "$tests/FXLinks.m" -o "$tmp/links"
"$tmp/links"
bash Tests/Runtime/fx_session.sh "$native"
xcrun clang -std=c11 -fsanitize=address,undefined -fno-sanitize-recover=all -pthread \
    "$tests/FrameProbe.c" -o "$tmp/frame-probe"
"$tmp/frame-probe"
for i in NGXMock XeSSMock KMT; do
  xcrun clang -std=c11 -g -fsanitize=address,undefined -fno-sanitize-recover=all -I"$tests/stub" -IRuntime/Graphics/MetalFX -I"$native/build/win32u-unix" "$tests/$i.c" -o "$tmp/$i"
  "$tmp/$i"
done
xcrun swiftc Core/DeckLanguage.swift -parse-as-library Core/DeckMetalFXPlan.swift "$tests/FXInputs.swift" -o "$tmp/plans"
"$tmp/plans"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$tmp/Receipt.swift" "$tests/Receipts.swift" -o "$tmp/receipt-tests"
for language in en zh-Hans; do
    echo "Testing upscaling receipts in $language"
    "$tmp/receipt-tests" -GLaDiOS.interfaceLanguage "$language"
done
xcrun swiftc Core/DeckLanguage.swift -parse-as-library "$tmp/EngineAdapter.swift" "$native/app/Madeira/BCDGPUCards.swift" "$tests/Adapter.swift" -o "$tmp/adapter-tests"
"$tmp/adapter-tests"
xcrun clang -std=gnu11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all Tests/Graphics/DeckCommands.c -o "$tmp/commands"
"$tmp/commands"
xcrun clang -std=gnu11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckUploadCopy.c -o "$tmp/upload-copy"
"$tmp/upload-copy"
xcrun clang -std=c11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckDXBCPlanes.c -o "$tmp/dxbc-planes"
"$tmp/dxbc-planes"
xcrun clang -std=c11 -pthread -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckComputeWait.c -o "$tmp/compute-wait"
"$tmp/compute-wait"
xcrun clang -std=c11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckTerrainGrid.c -o "$tmp/terrain-grid"
"$tmp/terrain-grid"
xcrun clang -std=gnu11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckMotionTiles.c -o "$tmp/motion-tiles"
"$tmp/motion-tiles"
xcrun clang -std=gnu11 -O1 -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckRefreshClient.c -o "$tmp/refresh-client"
"$tmp/refresh-client"
mkdir -p "$tmp/d3d12-opt-inc"
python3 -B - "$native/madeira-d3d12/src/pe/madeira_d3d12.c" "$tmp/d3d12-opt-inc" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
out = Path(sys.argv[2])
def section(start, stop):
    index = source.index(start)
    return source[index:source.index(stop, index)]
def fn_body(sig):
    pos = 0
    while True:
        start = source.index(sig, pos)
        eol = source.index('\n', start)
        if not source[start:eol].rstrip().endswith(';'):
            return source[start:source.index('\n}', start) + 2]
        pos = eol + 1
f6_core = 'enum { F6_RENDER, F6_BLIT, F6_COMPUTE };\n' + section('union f6_op {', '/* ml1137: what a STATE-AWARE rule')
(out / 'opt_extracted.h').write_text('\n\n'.join([
    fn_body('static int mad_should_skip_view_lists('),
    fn_body('static void exec_note_write('),
    f6_core,
    fn_body('static int f6_rar_only('),
    fn_body('static void exec_copy_f6_touch('),
    fn_body('static void deck_exec_bcd_fx('),
    fn_body('static int mad_rt_single_layout_policy('),
]) + '\n')
if 'mad_ring_release_victims(' in source and 'IDECK_RT_SLOT' in source:
    (out / 'opt_extracted_wave3.h').write_text('\n\n'.join([
        fn_body('static unsigned mad_ring_pool_limit_for_pressure('),
        fn_body('static void mad_ring_release_victims('),
        fn_body('static int mad_ring_reclaim_retired('),
        fn_body('static unsigned mad_ring_pool_trim('),
        fn_body('static void mad_ring_pool_put_chunks('),
        fn_body('static void mad_ring_release_all('),
        fn_body('static int mad_ring_chunk_get('),
        fn_body('static void mad_ring_retire('),
        fn_body('static void mad_ring_park('),
        fn_body('static void mad_ring_unpark('),
        fn_body('static void mad_ring_pool_put('),
        fn_body('static int mad_pending_cb_ready('),
        fn_body('static unsigned mad_queue_retire_pending('),
        fn_body('static int mad_cmdsig_indirect_fast_ok('),
        fn_body('static int mad_indirect_args_bounds_ok('),
        fn_body('static int exec_indirect_fast_why('),
        fn_body('static int mad_cmd_names('),
        fn_body('static UINT mad_discard_whole('),
        fn_body('static int mad_rts_has_res('),
        fn_body('static int mad_rts_matches_targets('),
        fn_body('static int mad_rp_tbdr_load_dontcare('),
        fn_body('static int mad_rp_tbdr_store_dead('),
        fn_body('static void exec_rp_tbdr_apply_stores('),
    ]) + '\n')
PY
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -DDECK_OPT_EXTRACTED -I "$tmp/d3d12-opt-inc" \
    Tests/Graphics/DeckD3D12OptTest.c -o "$tmp/d3d12-opt"
"$tmp/d3d12-opt"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12DeepTest.c -o "$tmp/d3d12-deep"
"$tmp/d3d12-deep"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12Wave9Test.c -o "$tmp/d3d12-w9"
"$tmp/d3d12-w9"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12Wave10Test.c -o "$tmp/d3d12-w10-asan"
"$tmp/d3d12-w10-asan"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=thread -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12Wave10Test.c -o "$tmp/d3d12-w10-tsan"
"$tmp/d3d12-w10-tsan"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12Wave13Test.c -o "$tmp/d3d12-w13-asan"
"$tmp/d3d12-w13-asan"
xcrun clang -std=gnu11 -O1 -g -Wall -Wextra -Werror -pthread \
    -fsanitize=thread -fno-sanitize-recover=all \
    Tests/Graphics/DeckD3D12Wave13Test.c -o "$tmp/d3d12-w13-tsan"
"$tmp/d3d12-w13-tsan"
python3 -B - "$native/madeira-d3d12/src/pe/madeira_d3d12.c" "$native/dxmt/src/winemetal/unix/winemetal_unix.c" "$native/app/Madeira/BCDSettingsSections.swift" "$native/app/Madeira/BCDSettingsAll.swift" "$native/app/Madeira/ConfigCatalog.generated.swift" "$tmp/optcheck" <<'PY'
from pathlib import Path
import sys
d3d = Path(sys.argv[1]).read_text()
unix = Path(sys.argv[2]).read_text()
sections = Path(sys.argv[3]).read_text()
settings_all = Path(sys.argv[4]).read_text()
catalog = Path(sys.argv[5]).read_text()
optdir = Path(sys.argv[6])
optdir.mkdir(parents=True, exist_ok=True)
assert 'mad_cfg_int_pe("f6-compute-open", 1)' in d3d, "f6-compute-open must default to 1"
assert 'mad_deep_env_cfg_on("MADEIRA_M4_RP_CARRY", "m4-rp-carry", 0,' in d3d, "m4-rp-carry must default to 0"
assert 'int mode = 0; /* wave13: opt-in default' in d3d, "mtl4-backend must default to 0 in mad_mtl4_init"
assert 'data.mask = fx->mask_tex;' in d3d, "FX_TEMPORAL M3 fallback must preserve mask_tex"
assert 'query_ok=0' in d3d and 'query_ok=1' in d3d, "mad_mtl4_log_telemetry must report query_ok explicitly"
assert 'silent_stall_batches=%llu' in d3d, "mad_mtl4_log_telemetry must label silent_stall_batches clearly"
assert 'ml1150 op43 archive:' in d3d, "ml1150 must log op43 archive status"
assert 'mad_mtl4_sync_publish_mtl3_atomic(pd, rec_m4);' in d3d, "present commit must run outside fence_lock"
assert 'deck_mtl4_parse_mode_str(v, DECK_MTL4_MODE_OFF)' in unix, "winemetal_unix mtl4-backend must default to OFF"
assert 'case DECK_MTL4_CTL_GET_FEEDBACK:' in unix, "DECK_MTL4_CTL_GET_FEEDBACK missing in winemetal_unix"
assert 'case 60: case 61: case 62: case 63:' in unix, "outer madeira_ctl switch must forward op 63"
assert 'deck_mtl4_queue_drain_feedback(' in unix, "op 52 destroy must drain feedback before retiring counters"
assert 'DeckMetalBackend.title' in sections, "Graphics experimental toggle must use DeckMetalBackend"
assert 'DeckMetalBackend.requiresConfirmation' in settings_all, "All Settings must share Metal 4 confirmation"
assert 'key: "mtl4-backend", title: "Metal 4 graphics backend (experimental, dev only)", kind: .choice,' in catalog, "mtl4-backend must be kind: .choice"
for k, val in (('fence-chain', '6'), ('f6-rar', '1'), ('indirect-fast', '1'), ('pso-archive', '1'), ('ring-share', '1'), ('rp-carry', '1')):
    needle = f'ConfigOption(key: "{k}", '
    line = catalog[catalog.index(needle):catalog.index('\n', catalog.index(needle))]
    assert f'defaultValue: "{val}"' in line, f"{k} catalog defaultValue must be {val}"
# Validate Tools/Build/options.py compile_options directly on restored ConfigCatalog
sys.path.insert(0, str(Path('Tools/Build').resolve()))
import options as gl_options
gl_options.compile_options(optdir, Path(sys.argv[5]))
PY
# Mode parser parity check: real PE mad_mtl4_parse_mode_pe vs Unix deck_mtl4_parse_mode_str
python3 -B - "$native/madeira-d3d12/src/pe/madeira_d3d12.c" "$tmp/mtl4_mode_parity.m" <<'PY'
from pathlib import Path
import sys
d3d = Path(sys.argv[1]).read_text()
start = d3d.index('static int mad_mtl4_ieq_len(')
end = d3d.index('static void mad_mtl4_init(', start)
pe_parser = d3d[start:end]
harness = r'''#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "DeckMetal4Backend.h"
''' + pe_parser + r'''
int main(void) {
    const char *inputs[] = {
        "", "   ", "0", "1", "2", "off", "OFF", "on", "ON",
        "auto", "AUTO", " auto ", "true", "True", "false", "yes", "YES", "no", "invalid"
    };
    const int expected[] = {
        0, 0, 0, 1, 0, 0, 0, 1, 1,
        2, 2, 2, 1, 1, 0, 1, 1, 0, 0
    };
    const size_t n = sizeof(inputs) / sizeof(inputs[0]);
    for (size_t i = 0; i < n; i++) {
        int u = deck_mtl4_parse_mode_str(inputs[i], DECK_MTL4_MODE_OFF);
        int p = mad_mtl4_parse_mode_pe(inputs[i], 0);
        if (u != expected[i] || p != expected[i]) {
            fprintf(stderr, "Mode parity mismatch on [%s]: unix=%d pe=%d exp=%d\n", inputs[i], u, p, expected[i]);
            return 1;
        }
    }
    printf("Metal 4 mode parser parity OK (%zu/%zu vectors)\n", n, n);
    return 0;
}
'''
Path(sys.argv[2]).write_text(harness)
PY
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics "$tmp/mtl4_mode_parity.m" \
    -framework Foundation -framework Metal -framework MetalFX -o "$tmp/mtl4-mode-parity"
"$tmp/mtl4-mode-parity"
# Cross-layer op 52/56/58/59/61/62/63 test using the real WMT translator, queue table, madeira_mtl4_ctl,
# and outer madeira_ctl switch extracted from restored winemetal_unix.c.
python3 -B - "$native/dxmt/src/winemetal/unix/winemetal_unix.c" "$tmp/mtl4_op63_dispatch.m" <<'PY'
from pathlib import Path
import sys
unix = Path(sys.argv[1]).read_text()
tbl_start = unix.index('#define DECK_MTL4_MAX_QUEUES')
tbl_end = unix.index('/* ---- Cross-package memory pressure notification contract')
real_ctl = unix[tbl_start:tbl_end]
sw_start = unix.index('  case 50: case 51: case 52: case 53: case 54:')
sw_end = unix.index('  default: break;', sw_start) + len('  default: break;')
switch_block = unix[sw_start:sw_end]
harness = r'''#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#define WINEMETAL_API
#include "winemetal_thunks.h"
#define DECK_MTL4_ENABLE_WMT_TRANSLATOR 1
#include "DeckMetal4Backend.h"
static os_unfair_lock g_wmt_resset_lock = OS_UNFAIR_LOCK_INIT;
static inline int wmtr_enabled(void) { return 0; }
static inline int madeira_cfg_get(const char *k, char *buf, size_t n) { (void)k; (void)buf; (void)n; return 0; }
static inline void *deck_arch_global(void) { return NULL; }
static inline void deck_arch_maybe_async_warmup(void *a, id<MTLDevice> d) { (void)a; (void)d; }
''' + real_ctl + r'''
static void dispatch_outer(struct madeira_ctl_args *a) {
    a->ret = 0;
    switch (a->op) {
''' + switch_block + r'''
    }
}
static uint64_t create_q(id<MTLDevice> dev) {
    DeckMTL4QueueCreateReq qc = {0};
    qc.device_handle = DECK_MTL4_OBJ_HANDLE(dev); qc.allocator_count = 4;
    struct madeira_ctl_args a = { .op = DECK_MTL4_CTL_QUEUE_CREATE, .ptr = (uint64_t)(uintptr_t)&qc, .len = sizeof(qc) };
    dispatch_outer(&a);
    assert(a.ret == 1 && qc.out_queue_handle != 0);
    return qc.out_queue_handle;
}
int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev && deck_mtl4_available(dev));
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);
        struct madeira_ctl_args a = {0};
        DeckMTL4Caps caps = {0};
        caps.device_handle = DECK_MTL4_OBJ_HANDLE(dev);
        a.op = DECK_MTL4_CTL_QUERY_CAPS; a.ptr = (uint64_t)(uintptr_t)&caps; a.len = sizeof(caps);
        dispatch_outer(&a);
        assert(a.ret == 1 && caps.available && caps.enabled);

        /* 1. Normal copy + outer switch op 63 */
        uint64_t qh1 = create_q(dev);
        id<MTLBuffer> src = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
        id<MTLBuffer> dst = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
        memset(src.contents, 0x5A, 256); memset(dst.contents, 0, 256);
        DeckMTL4BatchBuilder bb; deck_mtl4_bb_init_heap(&bb, 2048);
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_BEGIN_COMPUTE_PASS, sizeof(DeckMTL4CmdBeginComputePass));
        DeckMTL4CmdCopyB2B *cb = deck_mtl4_bb_append(&bb, DECK_MTL4_OP_COPY_BUFFER_TO_BUFFER, sizeof(*cb));
        cb->src_buffer = DECK_MTL4_OBJ_HANDLE(src); cb->dst_buffer = DECK_MTL4_OBJ_HANDLE(dst); cb->size = 256;
        deck_mtl4_bb_append(&bb, DECK_MTL4_OP_END_COMPUTE_PASS, sizeof(DeckMTL4CmdEndPass));

        DeckMTL4BatchReq br = {0};
        br.queue_handle = qh1;
        br.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; br.cmds_bytes = (uint64_t)bb.used;
        br.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE;
        memset(&a, 0, sizeof(a));
        a.op = DECK_MTL4_CTL_EXECUTE_BATCH; a.ptr = (uint64_t)(uintptr_t)&br; a.len = sizeof(br);
        dispatch_outer(&a);
        assert(a.ret == 1 && memcmp(src.contents, dst.contents, 256) == 0);

        DeckMTL4FeedbackQuery fq = {0};
        for (int i = 0; i < 500; i++) {
            memset(&fq, 0, sizeof(fq)); fq.queue_handle = qh1;
            memset(&a, 0, sizeof(a));
            a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
            dispatch_outer(&a);
            assert(a.ret == 1);
            if (fq.batches_completed >= 1) break;
            usleep(1000);
        }
        assert(fq.batches_completed == 1 && fq.batches_gpu_errors == 0 && fq.batches_silent_stalls == 0);

        /* Reset stats globally before in-flight destroy test */
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_RESET_STATS;
        dispatch_outer(&a); assert(a.ret == 1);
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_QUEUE_DESTROY; a.ptr = qh1;
        dispatch_outer(&a); assert(a.ret == 1);
        /* Destroyed handle must fail lookup */
        memset(&fq, 0, sizeof(fq)); fq.queue_handle = qh1;
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
        dispatch_outer(&a); assert(a.ret == 0);
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_RESET_STATS;
        dispatch_outer(&a); assert(a.ret == 1);

        /* 2. In-flight op 52 destroy must drain feedback & preserve global completed=1 */
        uint64_t qh2 = create_q(dev);
        id<MTLSharedEvent> gate = [dev newSharedEvent];
        memset(dst.contents, 0, 256);
        DeckMTL4BatchReq br2 = {0};
        br2.queue_handle = qh2;
        br2.cmds_ptr = (uint64_t)(uintptr_t)bb.buf; br2.cmds_bytes = (uint64_t)bb.used;
        br2.wait_event_handle = DECK_MTL4_OBJ_HANDLE(gate); br2.wait_value = 1;
        br2.flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY;
        memset(&a, 0, sizeof(a));
        a.op = DECK_MTL4_CTL_EXECUTE_BATCH; a.ptr = (uint64_t)(uintptr_t)&br2; a.len = sizeof(br2);
        dispatch_outer(&a); assert(a.ret == 1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC),
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            gate.signaledValue = 1;
        });
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_QUEUE_DESTROY; a.ptr = qh2;
        dispatch_outer(&a); assert(a.ret == 1);
        assert(memcmp(src.contents, dst.contents, 256) == 0);
        DeckMTL4Stats st = {0};
        DeckMTL4StatsReq sr = { .out_stats_ptr = (uint64_t)(uintptr_t)&st, .out_stats_size = sizeof(st) };
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_STATS; a.ptr = (uint64_t)(uintptr_t)&sr; a.len = sizeof(sr);
        dispatch_outer(&a); assert(a.ret == 1 && st.batches_submitted == 1);
        memset(&fq, 0, sizeof(fq));
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
        dispatch_outer(&a); assert(a.ret == 1 && fq.batches_completed == 1 && fq.batches_gpu_errors == 0);

        /* 3. op 59 single-queue and global reset must clear batches_silent_stalls */
        uint64_t qh3 = create_q(dev);
        DeckMTL4Queue *q3p = deck_mtl4_lookup_qhandle(qh3);
        assert(q3p && q3p->fb);
        atomic_store_explicit(&q3p->fb->batches_silent_stalls, 1ull, memory_order_relaxed);
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_RESET_STATS; a.ptr = qh3;
        dispatch_outer(&a); assert(a.ret == 1);
        memset(&fq, 0, sizeof(fq)); fq.queue_handle = qh3;
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
        dispatch_outer(&a); assert(a.ret == 1 && fq.batches_silent_stalls == 0);

        atomic_store_explicit(&q3p->fb->batches_silent_stalls, 1ull, memory_order_relaxed);
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_QUEUE_DESTROY; a.ptr = qh3;
        dispatch_outer(&a); assert(a.ret == 1);
        memset(&fq, 0, sizeof(fq));
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
        dispatch_outer(&a); assert(a.ret == 1 && fq.batches_silent_stalls == 1);
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_RESET_STATS;
        dispatch_outer(&a); assert(a.ret == 1);
        memset(&fq, 0, sizeof(fq));
        memset(&a, 0, sizeof(a)); a.op = DECK_MTL4_CTL_GET_FEEDBACK; a.ptr = (uint64_t)(uintptr_t)&fq; a.len = sizeof(fq);
        dispatch_outer(&a); assert(a.ret == 1 && fq.batches_silent_stalls == 0);

        /* Exercise both WMT paths. M3 publishes a CPU serial and then a
         * GPU-only event. M4 waits on the latter and advances CPU retirement. */
        uint64_t qh4 = create_q(dev);
        id<MTLCommandQueue> m3 = [dev newCommandQueue];
        id<MTLSharedEvent> cpu = [dev newSharedEvent];
        id<MTLEvent> gpu = [dev newEvent];
        struct wmtcmd_blit_copy_from_buffer_to_buffer copy = {
            .type = WMTBlitCommandCopyFromBufferToBuffer, .copy_length = 256,
            .src = DECK_MTL4_OBJ_HANDLE(src), .dst = DECK_MTL4_OBJ_HANDLE(dst)
        };
        DeckMTL4WmtSegment seg = {.kind = DECK_MTL4_WMT_SEG_BLIT, .cmd_head_ptr = (uintptr_t)&copy};
        for (int split = 0; split < 2; split++) {
            uint64_t s = 2 * split + 1;
            id<MTLCommandBuffer> writer = [m3 commandBuffer];
            id<MTLBlitCommandEncoder> enc = [writer blitCommandEncoder];
            [enc fillBuffer:src range:NSMakeRange(0, 256) value:0x70 + split];
            [enc endEncoding];
            [writer encodeSignalEvent:cpu value:s];
            [writer encodeSignalEvent:gpu value:s];
            [writer commit];
            DeckMTL4WmtBatchReq wr = {
                .queue_handle = qh4, .segments_ptr = (uintptr_t)&seg, .segment_count = 1,
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_PREVALIDATED,
                .wait_event_handle = DECK_MTL4_OBJ_HANDLE(gpu), .wait_value = s,
                .signal_event_handle = DECK_MTL4_OBJ_HANDLE(cpu), .signal_value = s + 1,
            };
            a = (struct madeira_ctl_args){.op = split ? 61 : 58, .ptr = (uintptr_t)&wr, .len = sizeof(wr)};
            dispatch_outer(&a);
            assert(a.ret && !wr.out_fallback_reason);
            if (split) {
                DeckMTL4CommitPreparedReq cr = {.queue_handle = qh4, .prepared_token = a.ret,
                    .wait_event_handle = wr.wait_event_handle, .wait_value = s,
                    .signal_event_handle = wr.signal_event_handle, .signal_value = s + 1};
                a = (struct madeira_ctl_args){.op = 62, .ptr = (uintptr_t)&cr, .len = sizeof(cr)};
                dispatch_outer(&a);
                assert(a.ret == 1);
            }
            assert([cpu waitUntilSignaledValue:s+1 timeoutMS:5000]);
            [writer waitUntilCompleted];
            assert(!writer.error && !memcmp(src.contents, dst.contents, 256));
            assert(((uint8_t *)dst.contents)[0] == 0x70 + split);
            assert(deck_mtl4_queue_drain_feedback(deck_mtl4_lookup_qhandle(qh4), 5000, 2000));
            fq = (DeckMTL4FeedbackQuery){.queue_handle = qh4, .lookup_serial = s+1};
            a = (struct madeira_ctl_args){.op = 63, .ptr = (uintptr_t)&fq, .len = sizeof(fq)};
            dispatch_outer(&a);
            assert(a.ret && fq.lookup_found && !fq.lookup_error_code && !fq.faulted);
            assert(fq.batches_completed == (uint64_t)split+1);
        }
        a = (struct madeira_ctl_args){.op = 52, .ptr = qh4};
        dispatch_outer(&a);
        assert(a.ret);
        [gpu release]; [cpu release]; [m3 release];
        deck_mtl4_bb_destroy(&bb);
        printf("Cross-layer real-table op 52/56/58/59/61/62/63 OK (WMT dual signal, drain and reset)\n");
    }
    return 0;
}
'''
Path(sys.argv[2]).write_text(harness)
PY
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fno-objc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics -I"$native/dxmt/src/winemetal" "$tmp/mtl4_op63_dispatch.m" \
    -framework Foundation -framework Metal -framework MetalFX -o "$tmp/mtl4-op63-dispatch"
MTL_DEBUG_LAYER=1 "$tmp/mtl4-op63-dispatch"
cmp Runtime/Graphics/DeckDXMTOptPolicy.hpp "$native/dxmt/src/dxmt/dxmt_opt_policy.hpp"
python3 -B Tests/Graphics/check_dynamic_reuse.py "$native"
xcrun clang++ -std=c++20 -O1 -g -Wall -Wextra -Werror \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckDXMTOptTest.cpp -o "$tmp/dxmt-opt"
"$tmp/dxmt-opt"
xcrun clang++ -std=c++20 -O2 -g -Wall -Wextra -Werror \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckDXMTWave10Test.cpp -o "$tmp/dxmt-w10"
"$tmp/dxmt-w10"
xcrun --sdk macosx clang++ -mmacosx-version-min=27.0 -std=c++20 -ObjC++ -fobjc-arc \
    -O2 -g -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    -fno-omit-frame-pointer -framework Metal -framework Foundation \
    Tests/Graphics/DeckDXMTWave9Test.mm -o "$tmp/dxmt-w9"
MTL_DEBUG_LAYER=1 "$tmp/dxmt-w9" "$native/dxmt/src/dxmt/dxmt_command.metal"
mkdir -p "$tmp/libshare"
python3 -B - "$native/madeira-d3d12/src/pe/madeira_d3d12.c" "$tmp/libshare/libshare_extracted.h" <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1]).read_text()
start = src.index('struct mad_libshare {')
end = src.index('/* madeira-bcd pso-lazy-libs (bcd.cfg or', start)
Path(sys.argv[2]).write_text(src[start:end])
PY
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fno-objc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -DDECK_WITH_LIBSHARE -I"$tmp/libshare" -IRuntime/Graphics \
    Tests/Graphics/DeckArchiveTest.m -framework Foundation -framework Metal -o "$tmp/archive-test"
env -u MTL_DEBUG_LAYER "$tmp/archive-test" --ownership-only
MTL_DEBUG_LAYER=1 "$tmp/archive-test"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics Tests/Graphics/DeckDXMTArchiveTest.m \
    -framework Foundation -framework Metal -o "$tmp/dxmt-archive-test"
MTL_DEBUG_LAYER=1 "$tmp/dxmt-archive-test"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics Tests/Graphics/DeckMetal4Test.m \
    -framework Foundation -framework Metal -framework MetalFX -o "$tmp/metal4-test"
MTL_DEBUG_LAYER=1 "$tmp/metal4-test" --correctness-only
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics Tests/Graphics/DeckMetal4FailureTest.m \
    -framework Foundation -framework Metal -o "$tmp/metal4-failures"
MTL_DEBUG_LAYER=1 "$tmp/metal4-failures"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fno-objc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=address,undefined -fno-sanitize-recover=all \
    -IRuntime/Graphics Tests/Graphics/DeckMetal4WaitTest.m \
    -framework Foundation -framework Metal -o "$tmp/metal4-waits"
MTL_DEBUG_LAYER=1 "$tmp/metal4-waits" --smoke
printf '#import <Foundation/Foundation.h>\n#import <Metal/Metal.h>\n#define DECK_MTL4_ENABLE_METALFX 1\n#include "DeckMetal4Backend.h"\nvoid deck_mtl4_mrc_check(void) { (void)sizeof(DeckMTL4FeedbackQuery); }\n' > "$tmp/mtl4_mrc_check.m"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fno-objc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -IRuntime/Graphics -c "$tmp/mtl4_mrc_check.m" -o "$tmp/mtl4_mrc_check.o"
python3 -B Tests/Graphics/Metal4PE/run.py "$native" --mode asan
python3 -B Tests/Graphics/Metal4PE/run.py "$native" --mode tsan
python3 -B - "$native/dxmt/src/winemetal/unix/winemetal_unix.c" "$tmp/mtl4_unix_table.inc" <<'PY'
from pathlib import Path
import sys
unix = Path(sys.argv[1]).read_text()
tbl_start = unix.index('#define DECK_MTL4_MAX_QUEUES')
tbl_end = unix.index('/* ---- Cross-package memory pressure notification contract')
Path(sys.argv[2]).write_text(unix[tbl_start:tbl_end])
PY
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fno-objc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -fsanitize=thread -fno-sanitize-recover=all \
    -IRuntime/Graphics -I"$native/dxmt/src/winemetal" \
    -DDECK_MTL4_UNIX_TABLE_INC="\"$tmp/mtl4_unix_table.inc\"" \
    Tests/Graphics/DeckMetal4ConcurrencyTest.m \
    -framework Foundation -framework Metal -framework MetalFX -o "$tmp/metal4-concurrency-tsan"
MTL_SHADER_CACHE_DISABLE=1 MTL_DISABLE_SHADER_CACHE=1 \
    TSAN_OPTIONS="halt_on_error=1:second_deadlock_stack=1" "$tmp/metal4-concurrency-tsan"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O2 \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -IRuntime/Graphics -I"$native/dxmt/src/winemetal" \
    -DDECK_MTL4_ENABLE_WMT_TRANSLATOR=1 -DDECK_MTL4_ENABLE_METALFX=1 \
    Tests/Graphics/DeckMetal4CompatTest.m \
    -framework Foundation -framework Metal -framework MetalFX -framework IOSurface \
    -o "$tmp/metal4-compat"
MTL_DEBUG_LAYER=1 "$tmp/metal4-compat"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O2 \
    -Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations \
    -IRuntime/Graphics Tests/Graphics/DeckMetal4PegaProofTest.m \
    -framework Foundation -framework Metal -o "$tmp/metal4-pega-proof"
MTL_DEBUG_LAYER=1 "$tmp/metal4-pega-proof"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -fobjc-arc -O2 -g \
    -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    Tests/Graphics/DeckFrameGenFlowTest.m \
    -framework Foundation -framework Metal -o "$tmp/fg-flow-test"
MTL_DEBUG_LAYER=1 "$tmp/fg-flow-test" "$native/dxmt/src/winemetal/unix/winemetal_unix.c"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -Wall -fobjc-arc -fmodules -O2 "$tests/MetalAudit.m" -o "$tmp/metal" -framework Foundation -framework Metal -framework MetalFX
MTL_DEBUG_LAYER=1 "$tmp/metal"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -Wall -fobjc-arc -fmodules -O2 \
    -IRuntime/Graphics -I"$native/dxmt/src/winemetal" "$tests/DepthBounds.m" \
    -o "$tmp/depth-bounds" -framework Foundation -framework Metal
MTL_DEBUG_LAYER=1 "$tmp/depth-bounds"
xcrun --sdk macosx clang -mmacosx-version-min=27.0 -Wall -fobjc-arc -fmodules -O2 \
    -IRuntime/Graphics "$tests/VertexInput.m" -o "$tmp/vertex-input" -framework Foundation -framework Metal
MTL_DEBUG_LAYER=1 "$tmp/vertex-input"
bash Tests/Media/check.sh "$native" "$tmp/media"
echo 'GLaDiOS component checks passed'
