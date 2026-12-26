#!/bin/bash
# Rebuild the virtual display adapter after engine_cache.install and media_audio.build.
# Reuse the Wine host tools and generated headers in the restored tree.
set -euo pipefail
umask 077
cd "$1"
src=build/win32u-unix
host=wine/build-native
out="$src/ideck-kmt"
lib=app/Madeira/libwin32u_unix.a
test -x "$host/tools/widl/widl"
test -f "$lib"
test ! -L "$lib"
test "$(xcrun ar -t "$lib" | grep -Fxc d3dkmt.o)" = 1
mkdir "$out"
xcrun ar -p "$lib" d3dkmt.o > "$out/original.o"
make -s -C "$host" -j4 include/all

# Match build/win32u-unix/build.sh, using the checked-out Wine headers.
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -miphoneos-version-min=17.0 -O2 -fPIC -fvisibility=hidden -fno-stack-protector \
    -fno-strict-aliasing -Werror=implicit-function-declaration -Werror=int-conversion \
    -Werror=incompatible-pointer-types "-ffile-prefix-map=$PWD=/build/native" \
    -include "$src/config_ios.h" -include build/ntdll-unix/shims/wine_ios_exit.h \
    -I"$src" -I"$host/include" -Ibuild/ntdll-unix/shims \
    -I"$host/dlls/win32u" -Iwine/dlls/win32u -Iwine/include \
    -D__WINESRC__ -D_WIN32U_ -D_ACRTIMP= -DWINBASEAPI= -DSYSTEMDLLPATH=\"\" \
    -DWINE_UNIX_LIB -DWINE_IOS=1 -D__wine_unix_lib_init=win32u_unix_lib_init \
    -c "$src/d3dkmt_ios.c" -o "$out/d3dkmt.o"

for unit in original d3dkmt; do
    xcrun nm -gjU "$out/$unit.o" | LC_ALL=C sort > "$out/$unit.exports"
done
grep -Fxq _NtGdiDdDDIQueryAdapterInfo "$out/d3dkmt.exports"
diff -u "$out/original.exports" "$out/d3dkmt.exports"
LC_ALL=C grep -aFq '[fx-path] NGX service parameters supplied' "$out/d3dkmt.o"
ZERO_AR_DATE=1 xcrun ar -rs "$lib" "$out/d3dkmt.o"
xcrun ar -p "$lib" d3dkmt.o | cmp - "$out/d3dkmt.o"
