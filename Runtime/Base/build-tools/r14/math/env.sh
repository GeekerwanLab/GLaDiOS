D="$(pwd -P)"
U="${BCD_UPSTREAM:-$D/../project}"
V="${FIN_DR:-$D/../../finitebuild}"
export D U V
export TMPDIR="$D/tmp"
export BISON_PKGDATADIR="$V/bison/3.8.2/share/bison"
export CLANG_MODULE_CACHE_PATH="$D/tmp/modulecache"
export MINGW="$V/llvm-mingw-20260421-ucrt-macos-universal/bin"
export PATH="$V/bison/3.8.2/bin:$MINGW:$PATH"
export B="$D/wine/build-arm64ec"
export BIN=dlls/ucrtbase/arm64ec-windows/ucrtbase.dll
export SHIP="${BCD_SHIP:-$D/../original/Payload/Madeira.app/arm64ec-windows}"
export PYTHONDONTWRITEBYTECODE=1
