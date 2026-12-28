#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Pass the release output directory produced by SwiftPM.
set -euo pipefail
bin="${1:?Pass the SwiftPM bin path}"
toolchain=$(xcrun --sdk macosx --show-sdk-platform-path)/Developer
frameworks="$toolchain/Library/Frameworks"
lib="$toolchain/usr/lib"
suites=("$bin"/*.xctest)
[[ "${#suites[@]}" == 1 && -d "${suites[0]}" ]]
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
xcrun swiftc -F "$frameworks" -I "$lib" -L "$lib" -framework XCTest \
  -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$lib" \
  "$(dirname "$0")/LanguageSuite.swift" -o "$tmp/runtests"
for language in en zh-Hans; do
    "$tmp/runtests" "${suites[0]}" "$language" -AppleLanguages "($language)"
done
