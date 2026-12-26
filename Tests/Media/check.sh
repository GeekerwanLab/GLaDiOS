#!/bin/bash
# From the repository root, on macOS with the Apple audio units and iOS SDK.
set -euo pipefail
native="$1"
out="$2"
mkdir "$out"
media="$native/iDeckMedia"
dx="$native/dxmt/src"
python3 -B -m unittest discover -s Tests/Media -p 'test_*.py'
# Exercise the restored DXGI methods with in-memory swapchains and a
# capture-only WineMetal endpoint. No Windows process is needed for this test.
python3 -B - "$native" "$out" <<'PY'
from pathlib import Path
import sys
native, out = map(Path, sys.argv[1:])
src = (native / 'madeira-d3d12/src/pe/madeira_d3d12.c').read_text()
with (out / 'Swapchain.h').open('x') as output:
    for start, end in [
        ('static DeckHDRState mad_swap_hdr(', 'static void mad_swap_apply_layer('),
        ('static HRESULT STDMETHODCALLTYPE swap_CheckColorSpaceSupport(',
         'static HRESULT STDMETHODCALLTYPE swap_ResizeBuffers1('),
        ('static HRESULT STDMETHODCALLTYPE swap_SetHDRMetaData(', 'static HRESULT mad_swapchain_create('),
    ]:
        pos = src.index(start)
        output.write(src[pos:src.index(end, pos)])
src = (native / 'dxmt/src/d3d11/d3d11_swapchain.cpp').read_text()
with (out / 'D3D11Swapchain.inc').open('x') as output:
    for start, end in [
        ('WMTColorSpace ConvertColorSpace(', '\n}'),
        ('HRESULT STDMETHODCALLTYPE CheckColorSpaceSupport(', 'UINT STDMETHODCALLTYPE GetCurrentBackBufferIndex('),
        ('SetColorSpace1(DXGI_COLOR_SPACE_TYPE', '\nprivate:'),
    ]:
        pos = src.index(start)
        if start.startswith('SetColorSpace1'):
            pos = src.rindex('HRESULT STDMETHODCALLTYPE', 0, pos)
        stop = src.index(end, pos) + (2 if end == '\n}' else 0)
        output.write(src[pos:stop].replace(' override {', ' {') + '\n')
with (out / 'AudioClient.h').open('x') as output:
    for filename, function in [('client.c', 'ideck_channels_match'), ('devenum.c', 'ideck_route_property')]:
        src = (native / 'wine/dlls/mmdevapi' / filename).read_text()
        start = src.index('static BOOL ' + function + '(')
        output.write(src[start:src.index('\n}', start)+2] + '\n')
PY
for test in AudioClientTests AudioOutputTests AudioRouteTests AudioResumeTests AudioSignalTests SwapchainTests MediaTests; do
    xcrun clang -O1 -g -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
        -I"$out" -I"$media" -I"$dx/winemetal" -I"$native/build/ntdll-unix" \
        "Tests/Media/$test.c" -framework AudioToolbox -o "$out/$test"
    if [[ "$test" == AudioSignalTests ]]; then
        # The driver caches the diagnostic setting on the first packet.
        MADEIRA_AUDIO_DIAG=0 "$out/$test"
        MADEIRA_AUDIO_DIAG=1 "$out/$test"
    else
        "$out/$test"
    fi
done
xcrun clang++ -std=c++20 -O1 -g -Wall -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    -I"$out" -I"$media" -I"$dx/winemetal" Tests/Media/D3D11Tests.cpp -o "$out/D3D11Tests"
"$out/D3D11Tests"
# Check all ten-bit values through DXMT's actual D3D11 present shader.
xcrun --sdk macosx metal -std=metal3.1 -fmodules-cache-path="$out/metal-cache" \
    -o "$out/present.metallib" "$dx/dxmt/dxmt_command.metal"
xcrun --sdk macosx clang -O2 -Wall -Werror -fobjc-arc Tests/Media/PresentTests.m \
    -framework Foundation -framework Metal -o "$out/present"
MTL_DEBUG_LAYER=1 "$out/present" "$out/present.metallib"

ios=(xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fblocks -O2)
# Compile the real iOS integration units. Upstream WineMetal uses manual retain/release.
"${ios[@]}" -x objective-c -Wno-format -I"$native/dxmt/include" -I"$native/dxmt/libs" \
    -I"$dx/winemetal" -I"$dx/airconv" -c "$dx/winemetal/unix/winemetal_unix.c" -o "$out/winemetal.o"
"${ios[@]}" -fobjc-arc -Wno-comment -c "$native/app/Madeira/WineProcessBridge.m" -o "$out/bridge.o"
"${ios[@]}" -Wall -I"$native/build/ntdll-unix" -c Tests/Media/DriverProbe.c -o "$out/probe.o"
"${ios[@]}" -Wall -Werror -fobjc-arc -I"$media" Tests/Media/DeviceProbe.m "$out/probe.o" \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore -framework Metal \
    -framework AVFAudio -framework AudioToolbox -o "$out/DeviceProbe"
