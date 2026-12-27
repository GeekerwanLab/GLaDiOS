#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Run with bash Tests/Runtime/mac_install_scan.sh "$T/src" after restoring sources.
set -euo pipefail
app=$(cd "$1/app/Madeira" && pwd)
gladios="$app/../GLaDiOS"
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    echo 'import Foundation'
    sed -n '/^struct DockGame: /,/^}/p' "$app/MadeiraDock.swift"
    echo 'enum MadeiraDock {'
    sed -n '/^    static func validAppID(/,/^    static func libraryRelative(/p
            /^    static func libraryRelative(/,/^    }/ { /^    static func libraryRelative(/!p; }' "$app/MadeiraDock.swift"
    echo '}'
    echo 'enum SteamInstallFiles {'
    sed -n '/^    static func betaKey(in state:/,/^    }/p' "$app/SteamInstall.swift"
    echo '}'
    echo 'enum DeckMacInstall {'
    sed -n '/^    static func remember(/,/^    }/p
            /^    static func scan(/,/^    }/p
            /^    static func canRemember(/,/^    }/p
            /^    static func observed(/,/^    }/p' "$gladios/App/Integration/DeckMacCatalog.swift"
    echo '}'
} >"$tmp/Scan.swift"
# Count directory probes in the temporary copy of the real classifier.
sed '/^    static func installedArchitecture(in directory:/a\
        ScanTests.probes.append(directory.lastPathComponent)
' "$gladios/Core/DeckMacBundle.swift" >"$tmp/Bundle.swift"
echo 'int main(void) { return 0; }' | xcrun --sdk macosx clang -x c - -arch arm64 \
    -mmacosx-version-min=13 -o "$tmp/arm"
core=("$gladios/Core/DeckMacGame.swift")
if [[ -f "$gladios/Core/DeckLanguage.swift" ]]; then core+=("$gladios/Core/DeckLanguage.swift"); fi
xcrun --sdk macosx swiftc -j 1 -num-threads 1 -whole-module-optimization -parse-as-library \
    "${core[@]}" "$app/SteamKeyValues.swift" "$tmp/Bundle.swift" "$tmp/Scan.swift" \
    Tests/Runtime/mac_install_scan.swift -o "$tmp/check"
"$tmp/check" "$tmp"
