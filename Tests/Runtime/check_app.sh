#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
# Optional offline app checks outside Tools/Build/check.sh.
set -euo pipefail
umask 077
unset CDPATH BASH_ENV
group=${2-all}
if [[ $# -lt 1 || $# -gt 2 || ! -f "$1/app/Madeira/Library.swift" ||
      ( $group != all && $group != logic && $group != views ) ]]; then
    echo "Usage: bash Tests/Runtime/check_app.sh <restored-source-root> [all|logic|views]" >&2
    exit 2
fi
native=$(cd "$1" && pwd -P)
tests=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/gladios-app.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" CFFIXED_USER_HOME="$tmp" TMPDIR="$tmp/"
SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
export SDKROOT

run() {
    local test="$tests/$1"
    echo "==> $1"
    shift
    if [[ $test == *.sh ]]; then
        bash "$test" "$@"
    else
        python3 -IB "$test" "$@"
    fi
}

if [[ $group != views ]]; then
    for name in settings_save session_feel menu_save game_profile_read \
                game_program_choice dock_profile steam_entry_size library_batch transfer_resume install_space; do
        run "$name.py" "$native"
    done
    run game_config_draft.py "$native" "$tests/../../Core/DeckLanguage.swift"
    run library_focus.py "$native"
    run library_sources.sh
    run memory_pressure.sh "$native"
fi
if [[ $group != logic ]]; then
    run settings_query.py "$native"
    run file_panel.py
    run play_bar.sh
    run home_focus.py "$native"
    run store_focus.py "$native"
fi
