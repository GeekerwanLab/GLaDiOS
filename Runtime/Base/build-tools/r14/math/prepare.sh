#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source env.sh
mkdir -p build out tmp
if [[ ! -d wine ]]; then
    /bin/cp -cR "$U/wine" wine
    cp "$U/build/madeira_cfg.h" build/
    cp wine/dlls/ucrtbase/Makefile.in Makefile.in.original
fi
mkdir -p "$B"
if [[ ! -f "$B/Makefile" ]]; then
    (cd "$B" && ../configure --enable-archs=arm64ec --enable-winegstreamer --without-x --disable-tests --without-freetype --without-gnutls > "$D/configure.log" 2>&1) || { tail -20 configure.log; exit 1; }
fi
if [[ ! -e out/retained.dll ]]; then
    cmp Makefile.in.original wine/dlls/ucrtbase/Makefile.in
    make -C "$B" -j10 "$BIN" > base.log 2>&1 || { tail -20 base.log; exit 1; }
    python3 "$U/tools/wine-fresh-pe.py" finish "$B/$BIN" "$D/out/retained.dll" "$MINGW/llvm-strip" --keep-symbols
fi
python3 reference.py
