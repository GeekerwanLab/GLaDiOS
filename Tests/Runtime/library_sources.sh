#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Exercise the filter sheet's actual option list without connecting any providers.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
    cat <<'SWIFT'
import Foundation
enum BCDStoreFront: String, CaseIterable { case steam, amazon, local }
struct Filter {
    struct Query { var source: String? }
    struct Hub { var query: Query; var sources: [BCDStoreFront] }
    struct Store { var accounts: [(store: BCDStoreFront, available: Bool)] }
    var hub = Hub(query: Query(source: "amazon"), sources: [.amazon, .local])
    var store = Store(accounts: [(.steam, true), (.amazon, false)])
SWIFT
    sed -n '/^    private var providers:/,/^    }$/p' App/Views/DeckOrganize.swift
    cat <<'SWIFT'
    func check(_ expected: [BCDStoreFront]) -> Bool { providers == expected }
}
var filter = Filter()
let all = BCDStoreFront.allCases
guard filter.check(all) else { print("Expected one row per source"); exit(1) }
filter.hub.sources = [.local]
guard filter.check(all) else { print("Active filter disappeared with the last game"); exit(1) }
filter.hub.query.source = nil
guard filter.check([.steam, .local]) else { print("Unavailable source remained after clearing"); exit(1) }
print("Source selection and clearing passed")
SWIFT
} > "$tmp/main.swift"
xcrun swiftc -swift-version 6 -j1 "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
