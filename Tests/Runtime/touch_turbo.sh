#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
set -euo pipefail
app="$1"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Run the restored touch sender and turbo callback on the host. The test
# advances time on the main actor without waiting for a timer to fire.
{
    sed 's/DispatchTime.now().uptimeNanoseconds \/ 1_000_000/testTime/' "$app/BCDTurboLive.swift"
    cat <<'SWIFT'

extension BCDTurboLive {
    nonisolated(unsafe) static var testTime: UInt64 = 0
    @MainActor func advance(_ millis: UInt64) {
        Self.testTime += millis
        precondition(Self.now() == Self.testTime, "The host clock must drive turbo")
        tickTouch()
    }
}
SWIFT
    sed -n '/^enum BCDTouchEvent:/,/^}/p' "$app/BCDTouchCore.swift"
    sed -n '/^@MainActor enum DeckPointerWindows {/,/^}/p' "$app/ContentView.swift"
    echo '@MainActor struct TouchSender {'
    sed -n '/^    func send(_ event: BCDTouchEvent) {/,/^    }/p' "$app/BCDTouchLive.swift"
    echo '}'
    # Keep keyboard latches live while a gesture borrows the same modifier.
    echo '@MainActor final class KeyboardAccessory {'
    sed -n '/^    var held = Set<Int32>()$/p; /^    func releaseModifiers()/p' "$app/Library.swift"
    echo '    func toggle(_ vk: Int32) { let input = self'
    sed -n '/^                if input.held.contains(vk) {/p' "$app/BCDSessionLive.swift"
    echo '    }'
    echo '}'
} > "$tmp/TouchDelivery.swift"
xcrun swiftc -parse-as-library -swift-version 6 "$app/../GLaDiOS/Core/DeckPointer.swift" \
    "$app/BCDKeyNames.swift" "$app/BCDTurbo.swift" "$tmp/TouchDelivery.swift" \
    Tests/Runtime/TouchTurbo.swift -o "$tmp/touch-turbo"
"$tmp/touch-turbo"
