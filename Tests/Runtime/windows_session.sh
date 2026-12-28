#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
app="$1"
tmp="$2"
{
    echo 'import Foundation'
    echo 'enum SteamDirectStart {'
    sed -n '/^    static func relativePath(_ raw: String)/,/^    static let programExtensions:/{ /^    static let programExtensions:/!p; }' "$app/SteamGames.swift"
    echo '}'
} > "$tmp/LaunchPaths.swift"
xcrun swiftc Core/DeckLanguage.swift -parse-as-library -O -swift-version 5 -I Runtime/Files/DeckCompression \
    "$app/BCDGraphicsScan.swift" "$tmp/LaunchPaths.swift" \
    Core/{DeckFileRoot,DeckInstallLocation,DeckToolRun,DeckWindowsPolicy}.swift \
    App/Integration/{DeckFEXOptions,DeckWindowsSession}.swift Tests/Runtime/WindowsSession.swift -o "$tmp/windows-session"
"$tmp/windows-session"
