#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source ../math/env.sh
mkdir -p build out tmp
if [[ ! -d wine ]]; then
  /bin/cp -cR "$U/wine" wine
  cp "$U/build/madeira_cfg.h" build/
  for k in kernel32 kernelbase; do cp wine/dlls/$k/Makefile.in "$k.original"; done
fi
mkdir -p "$B"
if [[ ! -f "$B/Makefile" ]]; then
  (cd "$B" && ../configure --enable-archs=arm64ec --enable-winegstreamer --without-x --disable-tests --without-freetype --without-gnutls > "$D/configure.log" 2>&1) || { tail -20 configure.log; exit 1; }
fi
for k in kernelbase kernel32; do
 if [[ ! -e out/$k.original.dll ]]; then
  cmp "$k.original" "wine/dlls/$k/Makefile.in"
  bin=dlls/$k/arm64ec-windows/$k.dll
  make -C "$B" -j8 "$bin" > $k.base.log 2>&1 || { tail -20 $k.base.log; exit 1; }
  python3 "$U/tools/wine-fresh-pe.py" finish "$B/$bin" "$D/out/$k.original.dll" "$MINGW/llvm-strip" --keep-symbols
 fi
done
python3 reference.py
