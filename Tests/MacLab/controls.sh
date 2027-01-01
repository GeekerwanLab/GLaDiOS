#!/bin/bash
# Run the actual controls in an already-booted test iOS simulator.
set -euo pipefail
cd "$(dirname "$0")/../.."
simulator=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 -B - "$work" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tools/MacLab")
import controls

work = Path(sys.argv[1])
controls.prepare(work, work)
(work / "sources").write_text("".join(f'"{p}"\n' for p in controls.swift_files(work)))
PY
xcrun --sdk iphonesimulator swiftc -parse-as-library -target arm64-apple-ios18.0-simulator \
    -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -swift-version 5 -D IDECK_MAC_LAB \
    -import-objc-header Runtime/MacLab/DeckInput.h @"$work/sources" Tests/MacLab/TouchInput.swift -o "$work/input"
for language in en zh-Hans; do
    xcrun simctl spawn "$simulator" "$work/input" -AppleLanguages "($language)" "$language"
done
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -fobjc-arc -Wall -Werror \
    -Wno-deprecated-declarations -IRuntime/MacLab/Adapters -framework UIKit -framework Foundation \
    -framework CoreGraphics Tests/MacLab/Accessibility.m -o "$work/ax"
xcrun simctl spawn "$simulator" "$work/ax"

# Exercise both the real-device presentation API and the simulator buffer.
clock=Runtime/MacLab/Adapters/DeckFrameClock.m
xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fobjc-arc -Wall -Werror -IRuntime/MacLab -fsyntax-only "$clock" Runtime/MacLab/Adapters/DeckMacSpatial.m
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -fobjc-arc -Wall -Werror \
    -IRuntime/MacLab -framework UIKit -framework QuartzCore -framework Foundation \
    "$clock" Tests/MacLab/FrameClock.m -o "$work/clock"
xcrun simctl spawn "$simulator" "$work/clock"

# Render synthetic geometry offscreen. No guest files or JIT are needed.
# RunnerGL supplies NSView in place of the generated adapter's AppKit.h.
touch "$work/AppKit.h"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios18.0-simulator -fobjc-arc -Wall -Werror \
    -Wno-deprecated-declarations -IRuntime/MacLab -IRuntime/MacLab/Adapters -I"$work" \
    -framework UIKit -framework QuartzCore -framework Foundation -framework CoreGraphics -framework OpenGLES \
    -Wl,-export_dynamic Tests/MacLab/RunnerGL.m -o "$work/runner-gl"
xcrun simctl spawn "$simulator" "$work/runner-gl"
