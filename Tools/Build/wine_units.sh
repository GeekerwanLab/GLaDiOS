#!/bin/bash
# Rebuild Wine loader.o, process.o and optional local diagnostic objects with the
# generated host headers already used by kmt_native.sh. Never edit the cache.
set -euo pipefail
cd "$1"
src=build/ntdll-unix
host=wine/build-native
flags=(-O2 -fPIC -fvisibility=hidden -fno-stack-protector)
case "$2" in
    loader) name=loader; source="$src/loader_ios.c"; symbol=_load_builtin; mark='[fx-xess] Wine SR builtin' ;;
    file) name=file; source=wine/dlls/ntdll/unix/file.c; symbol=_NtReadFile; mark='[fx-file]' ;;
    process) name=process; source="$src/process_ios.c"; symbol=_NtCreateUserProcess; mark='[fex-host] mode=%c added=%u steam=%s'
             flags+=(-fno-strict-aliasing) ;;
    *) exit 2 ;;
esac
out="$src/ideck-$name"
lib=app/Madeira/libntdll_unix.a
test -f "$lib" && test ! -L "$lib" || exit 1
test "$(xcrun ar -t "$lib" | grep -Fxc "$name.o")" = 1
mkdir "$out"
# Match the iOS file system defines in build/wine12/build-engine.sh.
# The host configuration itself must remain usable by the Mac tools.
cat > "$out/ios.h" <<'EOF'
#undef HAVE_PIPE2
#undef HAVE_GETATTRLIST
#ifndef D_TAPE
#define D_TAPE 1
#define D_DISK 2
#define D_TTY 3
#endif
EOF
xcrun ar -p "$lib" "$name.o" > "$out/original.o"
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
    -miphoneos-version-min=17.0 "${flags[@]}" \
    -Wno-implicit-function-declaration -Wno-int-conversion "-ffile-prefix-map=$PWD=/build/native" \
    -include "$host/include/config.h" -include "$out/ios.h" -include "$src/shims/wine_ios_exit.h" \
    -I"$src/shims" -Ibuild/madsync -DHAVE_LINUX_NTSYNC_H=1 \
    -I"$host/dlls/ntdll" -Iwine/dlls/ntdll -Iwine/dlls/ntdll/unix -I"$host/include" -Iwine/include \
    -D__WINESRC__ -DLTC_NO_PROTOTYPES -DLTC_SOURCE -D_NTSYSTEM_ -D_ACRTIMP= -DWINBASEAPI= \
    -DBINDIR=\"/usr/local/bin\" -DLIBDIR=\"/usr/local/lib\" -DDATADIR=\"/usr/local/share\" \
    -DSYSTEMDLLPATH=\"\" -DWINE_UNIX_LIB -DWINE_IOS=1 \
    -Dget_thread_context=ntdll_get_thread_context -Dset_thread_context=ntdll_set_thread_context \
    -c "$source" -o "$out/$name.o"
for unit in original "$name"; do
    xcrun nm -gjU "$out/$unit.o" | LC_ALL=C sort > "$out/$unit.exports"
done
grep -Fxq "$symbol" "$out/$name.exports"
diff -u "$out/original.exports" "$out/$name.exports"
if [[ $name == process ]]; then
    for unit in original process; do
        xcrun nm -uj "$out/$unit.o" | LC_ALL=C sort > "$out/$unit.imports"
    done
    diff -u "$out/original.imports" "$out/process.imports"
fi
LC_ALL=C grep -aFq "$mark" "$out/$name.o"
ZERO_AR_DATE=1 xcrun ar -rs "$lib" "$out/$name.o"
xcrun ar -p "$lib" "$name.o" | cmp - "$out/$name.o"
