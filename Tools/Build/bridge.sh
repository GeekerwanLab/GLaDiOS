#!/bin/bash
# Use a verified iv resource app or the original BCD v1023 app for ABI checks.
set -euo pipefail
umask 077
if [ "$#" -ne 5 ]; then
    echo "Usage: bridge.sh <clean project> <upstream source> <Madeira.app> <llvm-mingw/bin> <new output>" >&2
    exit 2
fi
tools="$(cd "$(dirname "$0")" && pwd -P)"
native="$(cd "$1" && pwd -P)"
root="$(cd "$2" && pwd -P)"
src="$native/madeira-d3d12/src"
pe="$src/pe"
dx="$root/dxmt/src"
dll="$(cd "$3" && pwd -P)/arm64ec-windows"
bin="$(cd "$4" && pwd -P)"
mkdir "$5"
out="$(cd "$5" && pwd -P)"
export LC_ALL=C
get_export_names() { "$bin/llvm-readobj" --coff-exports "$1" | awk '$1=="Name:"{print $2}' | sort -u; }
{ echo "LIBRARY winemetal.dll";echo EXPORTS;get_export_names "$dll/winemetal.dll"; } >"$out/winemetal.def"
"$bin/llvm-dlltool" -m arm64ec -d "$out/winemetal.def" -l "$out/libwinemetal.a"
python3 "$pe/gen_vtables.py" "$bin/../generic-w64-mingw32/include/d3d12.h" "$out/madeira_d3d12_stubs.h" >/dev/null
cmp "$pe/madeira_d3d12_stubs.h" "$out/madeira_d3d12_stubs.h"
# The current device build compiles both AIR targets from source. The old
# standalone comparison with BCD v1023 retains that release's helper libraries.
iv=0
if [[ "$(shasum -a 256 "$dll/madeira_d3d12.dll" | cut -c1-64)" = 993fde298d8f70ef0956c47788618ab3b58c2d55945475c3aaece89899ec5720 ]]; then
    iv=1
    cmp "$dll/d3d12.dll" "$dll/madeira_d3d12.dll"
    sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
    for target in 26.0 18.0; do
        name=mad_kernels
        if [[ "$target" = 18.0 ]]; then name=mad_kernels_ios18; fi
        xcrun metal -std=metal3.0 -isysroot "$sdk" "--target=air64-apple-ios$target" \
            -fmodules-cache-path="$out/metal-cache" -o "$out/$name.metallib" "$pe/mad_kernels.metal"
    done
else
python3 - "$dll/madeira_d3d12.dll" "$out" <<'PY'
from pathlib import Path
import hashlib,sys,struct
b=Path(sys.argv[1]).read_bytes()
assert hashlib.sha256(b).hexdigest()=='d46e744d2dd1d514638f9435ecdf76d0ce7478619ddf8dd5faef76fe804e52dc'
assert b'madeira_d3d12 bc1 converter adf529b108e86b09\x00' in b
for pos,n,f in [(0x94c08,38584,'mad_kernels.metallib'),(0x9e2c4,38232,'mad_kernels_ios18.metallib')]:
 assert b[pos:pos+4]==b'MTLB' and struct.unpack_from('<Q',b,pos+16)[0]==n
 (Path(sys.argv[2])/f).write_bytes(b[pos:pos+n])
PY
fi
(cd "$out";xxd -i mad_kernels.metallib >mad_kernels_metallib.h;xxd -i mad_kernels_ios18.metallib >mad_kernels_ios18_metallib.h)
for cpp in "$pe/mad_bcn.cpp" "$dx/dxmt/dxmt_bcn.cpp"; do
 "$bin/arm64ec-w64-mingw32-clang++" -c -O2 -std=c++17 -fno-exceptions -fno-rtti -I"$dx/dxmt" -o "$out/$(basename "$cpp" .cpp).o" "$cpp"
done
c=$pe/madeira_d3d12.c
if test -f "$pe/DeckCommands.h"; then build="1023-local dj"; else build="1023-local dh"; fi
if [[ "$iv" = 1 ]]; then
    build="1023-local ${IDECK_BUILD:-dev}"
    # Compose after the optional frame timers. Leave the BCD comparison alone.
    python3 -B "$tools/pipeline_policy.py" pe "$pe" "$out"
    c=$out/madeira_d3d12.c
fi
# CI compiler source date for reproducing the stock baseline (header time may vary).
export SOURCE_DATE_EPOCH=$(python3 -c 'import datetime;print(int(datetime.datetime(2026,12,19,14,57,3,tzinfo=datetime.timezone.utc).timestamp()))')
"$bin/arm64ec-w64-mingw32-clang" -shared -O2 -Wall -DMAD_SC_CONVERTER_ID='"ea968d228a68b060"' -DMAD_HAVE_KERNELS -DMAD_HAVE_KERNELS_IOS18 -DMAD_BUILD_ID="\"$build\"" \
 -o "$out/madeira_d3d12.dll" "$c" "$out/mad_bcn.o" "$out/dxmt_bcn.o" "$pe/d3d12.def" -I"$pe" -I"$out" -I"$src" -I"$dx/winemetal" \
 -I"$tools/../../Runtime/Graphics" -L"$out" -lwinemetal -luuid -lole32 2>"$out/compile.err" ||
 { grep -m10 'error:' "$out/compile.err";exit 1; }
for input in old new;do
 f="$out/madeira_d3d12.dll"
 if [ "$input" = old ];then f="$dll/madeira_d3d12.dll";fi
 get_export_names "$f" > "$out/$input.exports"
 "$bin/llvm-readobj" --coff-imports "$f"|awk '$1=="Name:"||$1=="Symbol:"{print $1,$2}'|sort -u > "$out/$input.imports"
done
grep -qx '#include "fx_record.h"' "$c"
if [[ "$iv" = 1 ]]; then
 cmp "$out/old.exports" "$out/new.exports"
 cmp "$out/old.imports" "$out/new.imports"
else
 { cat "$out/old.exports"; echo "MadeiraD3D12MetalFXV1"; } | sort > "$out/allowed.exports"
 cmp "$out/allowed.exports" "$out/new.exports"
 {
   cat "$out/old.imports"
   for symbol in MTLDevice_newTemporalScaler MTLCommandBuffer_encodeTemporalScale MTLDevice_supportsFXTemporalScaler; do
     grep -Fxq "$symbol" "$out/winemetal.def"
     echo "Symbol: $symbol"
   done
   get_export_names "$dll/ucrtbase.dll" >"$out/ucrtbase.names"
   grep -Fxq __stdio_common_vsscanf "$out/ucrtbase.names"
   echo "Symbol: __stdio_common_vsscanf"
 } | sort >"$out/allowed.imports"
 cmp "$out/allowed.imports" "$out/new.imports"
fi
# Keep the reference tree untouched. The BCD host checker also tests its DXGI patch.
host=$out/host
mkdir -p "$host/tests/host" "$host/tools" "$host/madeira-d3d12/src/pe" "$host/dxmt/src/dxgi"
cp "$root/tests/host/check-x64-graphics-entry.py" "$host/tests/host/"
cp "$root/tools/patch-dxgi-x64-entry.py" "$host/tools/"
cp "$dx/dxgi/dxgi_factory.cpp" "$host/dxmt/src/dxgi/"
cp "$pe/madeira_graphics_entry.h" "$c" "$host/madeira-d3d12/src/pe/"
python3 "$host/tests/host/check-x64-graphics-entry.py" --d3d12 "$out/madeira_d3d12.dll"
export SOURCE_DATE_EPOCH=1797749823
"$bin/x86_64-w64-mingw32-clang" -std=c11 -Wall -Wextra -Wno-unused-parameter -Werror -O2 -shared -s -o "$out/nvngx.dll" "$native/iDeckBridge/ngx.c"
"$bin/llvm-readobj" --coff-exports "$out/nvngx.dll" | awk '$1=="Name:"{print $2}'|sort >"$out/ngx.exports"
"$bin/llvm-readobj" --coff-imports "$out/nvngx.dll" | awk '$1=="Name:"{print $2}'|sort >"$out/ngx.imports"
grep -Fxq NVSDK_NGX_D3D12_Init_with_ProjectID "$out/ngx.exports"
grep -Fxq NVSDK_NGX_D3D12_EvaluateFeature "$out/ngx.exports"
grep -Fxq NVSDK_NGX_Parameter_SetD3d12Resource "$out/ngx.exports"
test "$(grep -Eiv '^(kernel32|ucrtbase|api-ms-win-crt-[a-z0-9-]+)\.dll$' "$out/ngx.imports" |wc -l)" -eq 0
# Ship the restored HDR-aware DXGI/D3D11 pair alongside the D3D12 bridge.
python3 -B "$tools/media_bridge.py" "$native" "$3" "$bin" "$out/media"
ls -lh "$out/nvngx.dll"
shasum -a 256 "$out/madeira_d3d12.dll" "$out/nvngx.dll"
