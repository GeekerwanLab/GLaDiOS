#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Exercise the production status, launch coordinator and Epic transfers offline.
set -euo pipefail
app=$(cd "$1" && pwd)
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Extract the two engine data types without its game-page views.
{
    sed -n '/^struct BCDCloudNames: Equatable {/,/^}/p; /^enum BCDCloudSaves: Equatable {/,/^    case unsupported$/p' "$app/BCDGamePage.swift"
    echo '}'
} > "$tmp/CloudTypes.swift"
xcrun swiftc -parse-as-library -swift-version 6 Core/DeckLanguage.swift "$tmp/CloudTypes.swift" \
    App/Integration/DeckCloud{Status,Launch}.swift App/Views/DeckCloudSaves.swift \
    Tests/Runtime/CloudProgress.swift -o "$tmp/status"
for lang in en zh-Hans; do
    "$tmp/status" -GLaDiOS.interfaceLanguage "$lang"
done
xcrun swiftc -parse-as-library -swift-version 6 -O Core/DeckLanguage.swift \
    "$app"/BCDEpic/{EpicFormats,EpicCloudSaves}.swift Tests/Runtime/EpicCloudProgress.swift -o "$tmp/transfer"
"$tmp/transfer"
