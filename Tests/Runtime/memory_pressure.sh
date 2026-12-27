#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Usage: bash Tests/Runtime/memory_pressure.sh "$T/src"
set -euo pipefail
app="$1/app/Madeira"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Keep the restored observer and artwork actor isolation, replacing UIKit work with a counter.
{
    cat <<'SWIFT'
import Foundation
import Synchronization

let purges = Mutex(0)
SWIFT
    sed -n '/^@MainActor final class BCDArt {/,/^    static let shared =/p
            /^    func purge() {/p' "$app/BCDArt.swift"
    cat <<'SWIFT'
        MainActor.preconditionIsolated()
        precondition(Thread.isMainThread)
        purges.withLock { $0 += 1 }
    }
}

final class LogStore {
SWIFT
    sed -n '/^    private var pressureObserver:/p' "$app/LogStore.swift"
    echo '    init() {'
    sed -n '/^        pressureObserver = /,/^    }$/p' "$app/LogStore.swift"
    cat <<'SWIFT'
    var observing: Bool { pressureObserver != nil }
}

// A qualifying post must purge exactly once before returning to its caller.
func exercise(start: Int) {
    let name = Notification.Name("MadeiraMemoryPressureDidChange")
    var expected = start
    for level: Int? in [nil, -1, 0, 1, 1, 2, 3, 0] {
        let info = level.map { ["level": NSNumber(value: $0)] }
        NotificationCenter.default.post(name: name, object: nil, userInfo: info)
        if (level ?? 0) >= 1 { expected += 1 }
        precondition(purges.withLock { $0 } == expected, "Wrong purge count for level \(String(describing: level))")
    }
}

let store = LogStore()
exercise(start: 0)
DispatchQueue.global().async {
    precondition(!Thread.isMainThread)
    exercise(start: 4)
    DispatchQueue.main.async {
        precondition(store.observing)
        exit(0)
    }
}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 10))
fatalError("Timed out waiting for background notifications")
SWIFT
} > "$tmp/Pressure.swift"
# Xcode 27 can still emit isolation warnings even with -warnings-as-errors.
xcrun swiftc -O -j 1 -num-threads 1 -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
    "$tmp/Pressure.swift" -o "$tmp/check" 2>&1 | tee "$tmp/build.log"
if grep -q 'Pressure.swift:.*: warning:' "$tmp/build.log"; then exit 1; fi
"$tmp/check"
