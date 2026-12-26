#!/bin/bash
# Local BCD base: build only in a variant output folder. Never overwrite the release.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
root=$PWD
id=dd770
test "${1:-dd770}" = "$id"
src=$root/r14/bcd-0.1.1023/madeira-d3d12/src
dx=$root/r14/bcd-0.1.1023/dxmt/src
pe=$src/pe
out=$root/r14/graphics/$id
dll=$root/r14/original/Payload/Madeira.app/arm64ec-windows
bin=$root/finitebuild/llvm-mingw-20260421-ucrt-macos-universal/bin
mkdir -p "$out"
export LC_ALL=C
get_export_names() { "$bin/llvm-readobj" --coff-exports "$1" | awk '$1=="Name:"{print $2}' | sort -u; }
{ echo "LIBRARY winemetal.dll";echo EXPORTS;get_export_names "$dll/winemetal.dll"; } >"$out/winemetal.def"
"$bin/llvm-dlltool" -m arm64ec -d "$out/winemetal.def" -l "$out/libwinemetal.a"
python3 "$pe/gen_vtables.py" "$bin/../generic-w64-mingw32/include/d3d12.h" "$out/madeira_d3d12_stubs.h" >/dev/null
cmp "$pe/madeira_d3d12_stubs.h" "$out/madeira_d3d12_stubs.h"
# For apples-to-apples engine tests use the unmodified helper libraries already
# embedded in the owner's verified BCD v1023. Converter and root signatures stay intact.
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
(cd "$out";xxd -i mad_kernels.metallib >mad_kernels_metallib.h;xxd -i mad_kernels_ios18.metallib >mad_kernels_ios18_metallib.h)
for cpp in "$pe/mad_bcn.cpp" "$dx/dxmt/dxmt_bcn.cpp"; do
 "$bin/arm64ec-w64-mingw32-clang++" -c -O2 -std=c++17 -fno-exceptions -fno-rtti -I"$dx/dxmt" -o "$out/$(basename "$cpp" .cpp).o" "$cpp"
done
c=$out/madeira_d3d12.c
test -f "$c"
build="1023-local $id"
# CI compiler source date for reproducing the stock baseline (header time may vary).
export SOURCE_DATE_EPOCH=$(python3 -c 'import datetime;print(int(datetime.datetime(2026,12,19,14,57,3,tzinfo=datetime.timezone.utc).timestamp()))')
"$bin/arm64ec-w64-mingw32-clang" -shared -O2 -Wall -DMAD_SC_CONVERTER_ID='"adf529b108e86b09"' -DMAD_HAVE_KERNELS -DMAD_HAVE_KERNELS_IOS18 -DMAD_BUILD_ID="\"$build\"" \
 -o "$out/madeira_d3d12.dll" "$c" "$out/mad_bcn.o" "$out/dxmt_bcn.o" "$pe/d3d12.def" -I"$pe" -I"$out" -I"$src" -I"$dx/winemetal" -L"$out" -lwinemetal -luuid -lole32 2>"$out/compile.err" ||
 { grep -m10 'error:' "$out/compile.err";exit 1; }
for input in old new;do
 f="$out/madeira_d3d12.dll"
 if [ "$input" = old ];then f="$dll/madeira_d3d12.dll";fi
 get_export_names "$f" > "$out/$input.exports"
 "$bin/llvm-readobj" --coff-imports "$f"|awk '$1=="Name:"||$1=="Symbol:"{print $1,$2}'|sort -u > "$out/$input.imports"
done
cmp "$out/old.exports" "$out/new.exports"
cmp "$out/old.imports" "$out/new.imports"
# Keep the reference tree untouched. The BCD host checker also tests its DXGI patch.
host=$out/host
mkdir -p "$host/tests/host" "$host/tools" "$host/madeira-d3d12/src/pe" "$host/dxmt/src/dxgi"
cp "$root/r14/bcd-0.1.1023/tests/host/check-x64-graphics-entry.py" "$host/tests/host/"
cp "$root/r14/bcd-0.1.1023/tools/patch-dxgi-x64-entry.py" "$host/tools/"
cp "$dx/dxgi/dxgi_factory.cpp" "$host/dxmt/src/dxgi/"
cp "$pe/madeira_graphics_entry.h" "$c" "$host/madeira-d3d12/src/pe/"
python3 "$host/tests/host/check-x64-graphics-entry.py" --d3d12 "$out/madeira_d3d12.dll"
shasum -a 256 "$out/madeira_d3d12.dll"

