#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ../math/env.sh
bash prepare.sh
python3 "$U"/tools/patch-wine-kernel32-usd-direct.py
if [[ ! -f out/kernel32.usd.dll ]]; then
  bin=dlls/kernel32/arm64ec-windows/kernel32.dll
  cmp kernel32.original wine/dlls/kernel32/Makefile.in
  make -C "$B" -j6 "$bin" > kernel32.usd.log 2>&1 || { tail -20 kernel32.usd.log; exit 1; }
  python3 "$U/tools/wine-fresh-pe.py" finish "$B/$bin" "$D/out/kernel32.usd.dll" "$MINGW/llvm-strip" --keep-symbols
fi
python3 reference.py
python3 apply.py
for k in kernelbase kernel32; do
 bin=dlls/$k/arm64ec-windows/$k
 make -C "$B" -j6 "$bin.dll" > $k.local.log 2>&1 || { tail -16 $k.local.log; exit 1; }
 python3 "$U/tools/wine-fresh-pe.py" finish "$B/$bin.dll" "$D/out/$k.thread.dll" "$MINGW/llvm-strip" --keep-symbols
 llvm-objdump -d "$B/dlls/$k/arm64ec-windows/x64thread.o" > out/$k.thread.dis
done
tmp/host/bin/python verify.py | tee out/verified.txt
