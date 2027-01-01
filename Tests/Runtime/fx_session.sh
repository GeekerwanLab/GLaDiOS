#!/bin/bash
# Run against the same restored sources as Tools/Build/check.sh.
# Usage: bash Tests/Runtime/fx_session.sh "$T/src"
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
app=$(cd "$1/app/Madeira" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
{
    echo 'import Foundation'
    sed -n '/^struct SteamLaunchOption: /,/^}/p' "$app/SwiftSteam/Library/SteamAppInfo.swift"
    sed -n '/^enum SteamDirectStart {/,/^    static func launchEntryLine(/ {
            /^    static func launchEntryLine(/!p; }' "$app/SteamGames.swift"
    echo '}'
    echo 'extension LibraryEntry {'
    sed -n '/^    var usesLaunchOptions:/,/^    }/p
            /^    static func hostURL(ofWindowsPath /,/^    }/p
            /^    var startsSteamGameDirectly:/,/^    var launchWindowsPath:/p
            /^    var windowsPath:/p' "$app/Library.swift"
    echo '}'
    echo 'extension GameProfile {'
    sed -n '/^    static func parse(_ text: String)/,/^    }/p' "$app/GameProfiles.swift"
    sed -n '/^    static let metalFXChoices:/p' "$app/GameProfiles.swift"
    echo '}'
    # Use the real game editor model and the presenter's scale rules.
    sed -n '/^struct BCDGameChoice:/,/^}/p
            /^struct BCDGameChip:/,/^}/p
            /^enum BCDGameScreen:/,/^}/p
            /^struct BCDGameSetting:/,/^}/p
            /^struct BCDGameSettingGroup:/,/^}/p
            /^struct BCDGameQuestion:/,/^}/p
            /^struct BCDGameRow:/,/^}/p' "$app/BCDGamePage.swift"
    sed -n '/^enum BCDUpscale {/,/^    static let choices =/ {
            /^    static let choices =/!p; }' "$app/BCDPresentFX.swift"
    echo '}'
    sed -n '/^extension BCDLocalFXLive {/,/^}/p' App/Integration/DeckFXSession.swift
    echo 'extension BCDLocalFXLive {'
    sed -n '/^    static func session(_ original: LibraryEntry, option:/,/^    }/p' "$app/BCDPresentFXLive.swift"
    echo '}'
} >"$tmp/Launch.swift"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library Core/Deck{MetalFXPlan,AutomaticFX,FXProfile,FrameMode,PoolLayout,Menu}.swift \
    App/Integration/DeckUpscaling.swift \
    "$app/BCDGraphicsScan.swift" "$tmp/Launch.swift" Tests/Runtime/FXSession.swift -o "$tmp/check"
"$tmp/check" "$tmp"
