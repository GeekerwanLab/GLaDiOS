#!/bin/bash
# Rebuild only the iOS objects changed by the media overlay. Run after
# engine_cache.install in the new work tree. Never modify the cached ZIP.
set -euo pipefail
tools="$(cd "$(dirname "$0")" && pwd -P)"
cd "$1"
out=build/ideck-media
mkdir "$out"
src=dxmt/src
common=(-arch arm64 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" -fblocks -O2
        "-ffile-prefix-map=$PWD=/build/native" "-fdebug-prefix-map=$PWD=/build/native")
dxmt=(-miphoneos-version-min=18.0 -Idxmt/include -Idxmt/libs -I"$src/winemetal" -I"$src/airconv")

# audio_null_ios.c is self-contained. Use the driver archive's hidden visibility.
xcrun --sdk iphoneos clang "${common[@]}" -miphoneos-version-min=17.0 -fPIC \
    -fvisibility=hidden -fno-stack-protector -fno-strict-aliasing -DWINE_IOS=1 \
    -c build/ntdll-unix/audio_null_ios.c -o "$out/audio_null_ios.o"
# WineMetal uses manual retain/release. The native presenter is shared with D3D9.
python3 -B "$tools/pipeline_policy.py" metal "$src/winemetal/unix" "$out"
xcrun --sdk iphoneos clang "${common[@]}" "${dxmt[@]}" -x objective-c \
    -I"$src/winemetal/unix" -I"$tools/../../Runtime/Graphics" \
    -c "$out/winemetal_unix.c" -o "$out/winemetal_unix.o"
xcrun --sdk iphoneos clang++ "${common[@]}" -std=c++20 -fexceptions -frtti \
    -I"$src/nativemetal" "${dxmt[@]}" -I"$src/util" -I"$src/dxmt" -I"$src/d3d9" \
    -I"$src/d3d9/unix" -I"$src/d3d9shim" -Idxmt/include/native/directx -Idxmt/include/native/windows \
    -DDXMT_NATIVE=1 -DDXMT_MADEIRA=1 -DDXMT_IOS=1 -DDXMT_PAGE_SIZE=4096 -DNOMINMAX \
    -Wno-extern-c-compat -Wno-missing-braces -Wno-unknown-pragmas \
    -c "$src/dxmt/dxmt_presenter.cpp" -o "$out/dxmt_presenter.o"

replace_objects() {
    local lib="app/Madeira/$1" name
    shift
    for name in "$@"; do
        test "$(xcrun ar -t "$lib" | grep -Fxc "$(basename "$name")")" = 1
    done
    ZERO_AR_DATE=1 xcrun ar -rs "$lib" "$@"
    for name in "$@"; do
        xcrun ar -p "$lib" "$(basename "$name")" | cmp - "$name"
    done
}
replace_objects libntdll_unix.a "$out/audio_null_ios.o"
replace_objects libdxmt_combined.a "$out/winemetal_unix.o" "$out/dxmt_presenter.o"
