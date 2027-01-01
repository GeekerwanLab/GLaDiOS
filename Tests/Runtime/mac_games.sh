#!/bin/bash
# Exercise the restored PICS parser and appmanifest code without a Steam login.
set -euo pipefail
app=$1
out=$2
mkdir -p "$out"
# Replay the shipping Mac menu and live reader without starting a game.
{
    sed -n '/^struct BCDLogLine:/,/^}/p' "$app/BCDSession.swift"
    sed -n '/^@MainActor enum BCDLiveSessionLog {/,/^}/p' "$app/BCDSessionLive.swift"
    sed -n '/^@MainActor private struct DeckMacLogPage {/,/^}/p' App/Integration/DeckMacMenu.swift
    cat Tests/Runtime/MacMenuLog.swift
} >"$out/MacMenuLog.swift"
xcrun swiftc -O -parse-as-library "$out/MacMenuLog.swift" -o "$out/mac-menu-log"
"$out/mac-menu-log"

# Run the actual frame calculations and the restored HUD layouts without UIKit.
{
    cat Tests/Runtime/MacHUDFrames.swift
    echo 'extension MacHUDFrames {'
    sed -En '/^    private static func (lowFPS|graph)\(/,/^    }$/p' App/Integration/DeckMacHUD.swift
    echo '    static func readings(_ frames: [BCDFrameSample], now: Double, mode: BCDHUDLayout) -> BCDHUDData {'
    sed -n '/^        var data = BCDHUDData()/,/^        if let size = layer/ { /^        if let size = layer/!p; }' App/Integration/DeckMacHUD.swift
    echo '        return data'
    echo '    }'
    echo '}'
} >"$out/MacHUDFrames.swift"
xcrun swiftc -O -whole-module-optimization -parse-as-library Core/DeckLanguage.swift "$app/BCDHUDCore.swift" \
    "$out/MacHUDFrames.swift" -o "$out/mac-hud"
for language in en zh-Hans; do
    "$out/mac-hud" -GLaDiOS.interfaceLanguage "$language"
done
xcrun swiftc Core/DeckLanguage.swift -parse-as-library -swift-version 5 \
    "$app"/BCDContent/BCDContent{Plan,Codec,Journal,Fetch,Engine,Queue,Secrets}.swift \
    "$app"/BCDGOG/BCDGOG{Auth,Catalog}.swift "$app"/BCDEpic/BCDEpic{Log,Auth,Session,Catalog}.swift \
    Tests/Runtime/StoreMacLibrary.swift -o "$out/stores"
"$out/stores"
{
    echo 'import Foundation'
    echo 'import CommonCrypto'
    sed -n '/^enum VDFParser {/,$p' "$app/SwiftSteam/Library/SteamLibraryFetcher.swift"
    sed -n '/^enum SteamInstallFiles {/,$p' "$app/SteamInstall.swift"
    echo '@MainActor final class DepotDownloader {'
    sed -n '/^    static func hasPartialDownload(/,/^    }/p' "$app/SwiftSteam/Content/DepotDownloader.swift"
    sed -n '/^    struct DepotPlan:/,/^    \/\/ MARK: - Checking files on disk/p' "$app/SwiftSteam/Content/DepotDownloader.swift" |
        sed 's/private nonisolated static func prepare(/nonisolated static func prepare(/'
    sed -n '/^    private nonisolated static func checkFile(/,/^    }/p' "$app/SwiftSteam/Content/DepotDownloader.swift" |
        sed 's/private nonisolated static func checkFile(/nonisolated static func checkFile(/'
    echo '}'
    echo 'enum JournalWriter {'
    sed -n '/^    static func load(_ url: URL) -> Set<UInt64>/,/^    }/p' "$app/SwiftSteam/Content/DepotDownloader.swift"
    echo '}'
    sed -n '/^enum ProtoWireType:/,/^\/\/ MARK: - CMsgProtoBufHeader/p' "$app/SwiftSteam/Proto/SteamProtoMessages.swift"
    sed -n '/^struct CMsgClientLicenseList {/,/^}/p' "$app/SwiftSteam/Proto/SteamProtoMessages.swift"
    sed -n '/^extension SteamAppInfo {/,/^\/\/ MARK: - Taking a DLC/p' "$app/BCDSteamDLC/BCDSteamDLC.swift"
    sed -n '/^struct SteamOwnedGame:/,/^}/p' "$app/SteamOwnedLibrary.swift"
    sed -n '/^struct BCDGameChoice:/,/^enum BCDVulkanOptions {/ { /^enum BCDVulkanOptions {/!p; }
            /^struct BCDGameQuestion:/,/^}/p' "$app/BCDGamePage.swift"
    sed -n '/^extension DeckMacPorts {/,/^    @MainActor static func details(/p
            /^    @MainActor static func details(/,/^    }/ { /^    @MainActor static func details(/!p; }
            /^    private static var signIn: String /p' App/Integration/DeckMacPort.swift
    echo '}'
} >"$out/SteamFiles.swift"
xcrun clang -fobjc-arc -DIDECK_RELEASE=1 -c Runtime/MacLab/DeckSteamPacks.m -o "$out/packs.o"
xcrun clang -fobjc-arc -DIDECK_RELEASE=1 -IRuntime/MacLab -framework Foundation \
    Tests/Runtime/SteamMacPackCursors.m "$out/packs.o" -o "$out/pack-cursors"
"$out/pack-cursors"
xcrun clang -fobjc-arc -IRuntime/MacLab -framework Foundation -framework Security \
    Runtime/MacLab/DeckPacks.m Tests/Runtime/MacPackRollback.m -o "$out/pack-rollback"
"$out/pack-rollback"
{
    cat Tests/Runtime/MacLaunchFailure.swift
    echo 'extension MacLaunchFailure.DeckMacLaunch {'
    sed -n '/^    private func act(/,/^    }/p
            /^    func command(/,/^    }/p' App/Integration/DeckMacLaunch.swift
    echo '}'
    echo 'extension MacLaunchFailure {'
    sed -n '/^    private static var handoff:/p
            /^    private static weak var dismissalCover:/p
            /^    static func coverForDismissal(/,/^    }/p
            /^    static func handOver(/,/^    }/p
            /^    private static var pending:/p
            /^    private(set) static var running =/p
            /^    static var busy:/p
            /^    static func routeCommand(/,/^    }/p
            /^    static func jitCanceled(/,/^    }/p
            /^    private static func failed(/,/^    }/p
            /^    static func check(/,/^    }/p
            /^    private static func libraryEntryPending(/,/^    }/p' App/Integration/DeckMacPlayer.swift
    echo '}'
} >"$out/MacLaunchFailure.swift"
xcrun swiftc Core/DeckLanguage.swift Core/DeckFileRoot.swift -O -whole-module-optimization -parse-as-library Core/DeckMac{Game,Bundle,JIT,Packs}.swift Core/DeckSteamRecovery.swift App/Integration/DeckMac{Catalog,Port,Files,Sparse,Storage,Stream,Trial,Probe,GameClient,Family,Saves}.swift \
    "$app"/SwiftSteam/{Library/SteamAppInfo,Install/AppManifestWriter}.swift "$app/SteamKeyValues.swift" \
    "$app"/SwiftSteam/{Core/SteamError,Content/DepotManifest}.swift \
    -DGLADIOS_TEST_GAME_CLIENT "$out/MacLaunchFailure.swift" "$out/SteamFiles.swift" "$out/packs.o" Tests/Runtime/SteamMac{,Files,Library,JIT,Packs,Sparse,Trial,Probe,Client,Session,Family,Saves}.swift \
    -Xlinker -export_dynamic -o "$out/check"
# A real universal Mac executable, an iOS arm64 control and a Mac library.
# Only inspect these fixtures. Running an x86_64 target would require Rosetta.
bundle="$out/Test.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Frameworks"
echo 'int main(void) { return 0; }' >"$out/main.c"
echo '{ CFBundleExecutable = Test; }' >"$out/Info.plist"
plutil -convert binary1 -o "$bundle/Contents/Info.plist" "$out/Info.plist"
lib="$bundle/Contents/Frameworks/library.dylib"
xcrun --sdk macosx clang -mmacosx-version-min=13 -arch arm64 -arch x86_64 -dynamiclib \
    -install_name @rpath/library.dylib -framework AppKit "$out/main.c" -o "$lib"
xcrun --sdk macosx clang -mmacosx-version-min=13 -arch arm64 -arch x86_64 \
    "$out/main.c" "$lib" -o "$bundle/Contents/MacOS/Test"
xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 "$out/main.c" -o "$out/mobile"
xcrun --sdk macosx clang -arch x86_64 -mmacosx-version-min=13 "$out/main.c" -o "$out/intel"
xcrun --sdk macosx clang -arch x86_64 -mmacosx-version-min=10.13 "$out/main.c" -o "$out/legacy-intel"
printf '#!/bin/sh\nexit 0\n' >"$out/launcher-script"
# The suite creates additional games and caches next to the app fixture.
for language in en zh-Hans; do
    echo "Testing Mac game messages in $language"
    fixtures="$out/fixtures-$language"
    mkdir "$fixtures"
    cp -R "$bundle" "$out"/{mobile,intel,legacy-intel,launcher-script} "$fixtures/"
    "$out/check" "$fixtures" -GLaDiOS.interfaceLanguage "$language"
done
python3 -B Tools/Diagnostics/mac_game.py "$bundle" >"$out/report.json"
python3 -B - "$out/report.json" <<'PY'
import json
from pathlib import Path
import sys
report = json.loads(Path(sys.argv[1]).read_text())
assert report["armMac"] and set(report["architectures"]) == {"arm64", "x86_64"}
assert "AppKit" not in report["missingFrameworks"]
assert "AppKit" in report["embedded"]["library.dylib"]["missingFrameworks"]
PY
# Exercise one shared view against AppKit, then compile it for UIKit as
# well. The iOS object is not run by the host test.
xcrun swiftc -parse-as-library Tests/Runtime/AppKitView.swift -o "$out/appkit"
"$out/appkit"
xcrun --sdk iphoneos swiftc -O -whole-module-optimization -parse-as-library -target arm64-apple-ios18.0 \
    -emit-object Core/DeckMacInput.swift App/Integration/DeckAppKit.swift Tests/Runtime/AppKitView.swift -o "$out/ios-view.o"
