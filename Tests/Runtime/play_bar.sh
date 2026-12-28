#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Run on macOS with Xcode. This probe never orders its window on screen.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    echo 'import SwiftUI'
    sed -n '/^enum DeckInk {$/,/^}$/p' App/Views/DeckKit.swift
    sed -n '/^struct DeckPlayBar: View {$/,/^}$/p' App/Views/DeckPlayBar.swift
} > "$tmp/Bar.swift"
xcrun swiftc -j1 -whole-module-optimization -swift-version 6 -parse-as-library \
    Core/DeckLanguage.swift Core/DeckPalette.swift Core/DeckSessionLayout.swift "$tmp/Bar.swift" Tests/Runtime/PlayBar.swift -o "$tmp/check"
"$tmp/check"
