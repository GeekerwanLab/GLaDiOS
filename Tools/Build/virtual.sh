#!/bin/bash
# Rebuild Wine's virtual.o and signal_arm64.o with the iOS flags from BCD 0.1.1023
# build/ntdll-unix/build.sh. Work only in a freshly restored tree.
set -euo pipefail
cd "$1"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
lib=app/Madeira/libntdll_unix.a
src=build/ntdll-unix
obj="$src/ideck-obj"
mkdir "$obj"
# Only the configure values used by this translation unit. No host paths.
cat > "$obj/config.h" <<'EOF'
#ifndef __WINE_CONFIG_H
#define __WINE_CONFIG_H
#define HAVE_SYS_PARAM_H 1
#define HAVE_SYS_QUEUE_H 1
#define HAVE_SYS_SYSCALL_H 1
#define HAVE_SYS_SYSCTL_H 1
#define PACKAGE_NAME "Wine"
#define PACKAGE_VERSION "12.0-rc2"
#ifndef D_DISK
#define D_DISK 2
#endif
#endif
EOF
for unit in virtual signal_arm64; do
xcrun --sdk iphoneos clang -arch arm64 -isysroot "$sdk" -miphoneos-version-min=17.0 \
    -O2 -fPIC -fvisibility=hidden -fno-stack-protector -fno-strict-aliasing \
    -Wno-implicit-function-declaration -Wno-int-conversion \
    -include "$obj/config.h" -include "$src/shims/wine_ios_exit.h" \
    -I"$src/shims" -Ibuild/madsync -DHAVE_LINUX_NTSYNC_H=1 \
    -Iwine/dlls/ntdll -Iwine/dlls/ntdll/unix -I"$obj" -Iwine/include \
    -D__WINESRC__ -DLTC_NO_PROTOTYPES -DLTC_SOURCE -D_NTSYSTEM_ -D_ACRTIMP= -DWINBASEAPI= \
    -DBINDIR=\"/usr/local/bin\" -DLIBDIR=\"/usr/local/lib\" -DDATADIR=\"/usr/local/share\" \
    -DSYSTEMDLLPATH=\"\" -DWINE_UNIX_LIB -DWINE_IOS=1 \
    -Dget_thread_context=ntdll_get_thread_context -Dset_thread_context=ntdll_set_thread_context \
    -c "$src/${unit}_ios.c" -o "$obj/$unit.o"
done
# A v2 cache intentionally omits this checkout-dependent object.
if xcrun ar -t "$lib" | grep -x virtual.o > /dev/null; then
    echo 'Unexpected prebuilt virtual.o in the engine cache' >&2
    exit 1
fi
test "$(xcrun ar -t "$lib" | grep -Fxc signal_arm64.o)" = 1
ZERO_AR_DATE=1 xcrun ar -rs "$lib" "$obj/virtual.o" "$obj/signal_arm64.o"
for unit in virtual signal_arm64; do
    xcrun ar -p "$lib" "$unit.o" | cmp - "$obj/$unit.o"
done
