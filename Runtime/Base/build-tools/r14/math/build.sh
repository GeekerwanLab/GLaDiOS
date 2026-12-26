#!/bin/bash
# Build a private test DLL, extract its x64 functions and verify them before staging.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source env.sh
if [[ ! -f out/retained.dll ]]; then ./prepare.sh; fi
mkdir -p tmp out
mkdir tmp/build.lock || { echo "another build is active" >&2; exit 1; }
trap 'rmdir tmp/build.lock' EXIT
staging="$(mktemp -d "$D/tmp/verify.XXXXXXXX")"
python3 apply.py
obj="$B/dlls/ucrtbase/arm64ec-windows/x64classify.o"
for prev in "$obj" "$B/$BIN"; do
    if [[ -f "$prev" ]]; then mv "$prev" "$staging/old-$(basename "$prev")"; fi
done
make -C "$B" -j6 "$BIN" > "$staging/build.log" 2>&1 || { tail -20 "$staging/build.log"; exit 1; }
python3 "$U/tools/wine-fresh-pe.py" finish "$B/$BIN" "$staging/ucrtbase-optin.dll" "$MINGW/llvm-strip" --keep-symbols
llvm-objdump -d "$obj" > "$staging/x64-entrypoints.dis"
python3 verify.py "$staging/ucrtbase-optin.dll" "$obj" "$staging" | tee "$staging/tests.txt"
python3 oracle.py "$staging/oracle.h"
# Strict exceptions keep the host compiler from substituting ucomisd for the
# Wine integer zero check when comparing subnormal values against the oracle.
flags=(-O2 -Wall -Werror -fno-fast-math -ffp-exception-behavior=strict -I "$staging")
xcrun --sdk macosx clang -arch x86_64 "${flags[@]}" "$staging/linked.s" test.c -o "$staging/host"
/usr/bin/arch -x86_64 "$staging/host" | tee -a "$staging/tests.txt"
printf 'LIBRARY ucrtbase.dll\nEXPORTS\n_finite\n_finitef\n_isnan\n_isnanf\n_fpclass\n_fpclassf\n' > "$staging/ucrt.def"
x86_64-w64-mingw32-dlltool -d "$staging/ucrt.def" -l "$staging/ucrt.a"
x86_64-w64-mingw32-gcc "${flags[@]}" -fno-builtin -mwindows -nostdlib -Wl,-e,entry test.c "$staging/ucrt.a" -lkernel32 -o "$staging/bench-classify-x64.exe"
llvm-readobj --coff-imports "$staging/bench-classify-x64.exe" > "$staging/bench.imports"
llvm-objdump -d "$staging/bench-classify-x64.exe" > "$staging/bench.dis"
for sym in _finite _finitef _isnan _isnanf _fpclass _fpclassf; do
    grep -q "Symbol: $sym " "$staging/bench.imports"
done
cp wine/dlls/ucrtbase/x64classify.c "$staging/"
for name in x64classify.c bench.imports bench.dis tests.txt x64-entrypoints.dis build.log oracle.h; do cp "$staging/$name" "out/$name"; done
for name in ucrtbase-optin.dll bench-classify-x64.exe; do mv "$staging/$name" "out/$name"; done
(cd out && shasum -a 256 ucrtbase-optin.dll bench-classify-x64.exe > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
