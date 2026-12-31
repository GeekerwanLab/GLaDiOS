#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
set -euo pipefail
app=$1
tmp=$2

# Exercise the restored logger before Wine redirects stderr. Limit only this
# test process so a real write fails without filling the host's filesystem.
{
    cat <<'SWIFT'
import Foundation

enum BCDFormat { static func logClock(_ date: Date) -> String { "test" } }
struct LogStore {
    enum LogEntry { enum Level: String { case info = "INFO" } }
    let logFileURL: URL
    static let viaStderr = false
    func handleRawLine(_ line: String) {}
SWIFT
    sed -n '/^    private static func stderrIsFile(/,/^    }$/p
            /^    func log(/,/^    }$/p
            /^    private func appendToFile(/,/^    }$/p' "$app/LogStore.swift"
    cat <<'SWIFT'
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let store = LogStore(logFileURL: url)
let prefix = "existing\n"
try Data(prefix.utf8).write(to: url)
var normal = rlimit()
precondition(getrlimit(RLIMIT_FSIZE, &normal) == 0)
var full = normal
full.rlim_cur = rlim_t(prefix.utf8.count)
signal(SIGXFSZ, SIG_IGN)
precondition(setrlimit(RLIMIT_FSIZE, &full) == 0)
store.log("startup")
precondition(setrlimit(RLIMIT_FSIZE, &normal) == 0)
store.log("恢复 / resumed")
let result = try String(contentsOf: url, encoding: .utf8)
precondition(result == prefix + "[test] [INFO] 恢复 / resumed\n")
print("Log append survived a failed write and resumed")
SWIFT
} > "$tmp/LogWrites.swift"
xcrun swiftc -O "$tmp/LogWrites.swift" -o "$tmp/log-writes"
"$tmp/log-writes" "$tmp/append.log"
