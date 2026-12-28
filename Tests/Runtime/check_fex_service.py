# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the restored C helpers on the host. No Wine, device or real environment."""
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 2:
    raise SystemExit('请指定 bcd-games 源码根目录。 Provide the bcd-games source root.')
native = Path(sys.argv[1])
process_file = native / 'build/ntdll-unix/process_ios.c'
bridge_file = native / 'app/Madeira/WineProcessBridge.m'
if not process_file.is_file() or not bridge_file.is_file():
    raise SystemExit('缺少运行时源码，请检查 BCD_GAMES。 Missing runtime sources. Check BCD_GAMES.')
source = process_file.read_text()
if 'static WCHAR *ios_fex_service_env(' not in source:
    raise SystemExit('请使用包含服务修订的 bcd-games 源码。 Use a bcd-games checkout with the service fix.')


def function(signature):
    start = source.index(signature)
    return source[start:source.index('\n}', start) + 2] + '\n'


request = source[source.index('SERVER_START_REQ( new_process )'):]
request = request[:request.index('SERVER_END_REQ;')]
assert request.index('ios_fex_service_env(') < request.index('wine_server_add_data( req, service_env, env_size );')
assert 'wine_server_add_data( req, params->Environment, env_size );' in request
assert request.index('wine_server_call( req )') < request.index('free( service_env );')
bridge = bridge_file.read_text()
end = bridge[bridge.index('static void wine_session_end(void)\n{'):]
end = end[:end.index('\n}')]
# Exercise the restored cleanup in the part of session_end that owns these settings.
setting_reset = 'unsetenv("MADEIRA_FEX_HOST_INHERIT");'
assert end.index('g_session_end_claim') < end.index(setting_reset)
assert end.count(setting_reset) == 1
clear = end[end.index('unsetenv("FEX_X87REDUCEDPRECISION");'):end.index('unsetenv("MADEIRA_DINPUT_PAD");')]
# Older service-only trees have no secondary translator to clear.
secondary = '#include "DeckRDRTranslator.h"' in bridge
assert end.count('deck_rdr2_translator_reset();') == int(secondary)

code = r'''
#include <assert.h>
#include <stdlib.h>
#include <string.h>
typedef unsigned short WCHAR;
typedef unsigned int ULONG;
typedef size_t SIZE_T;
typedef struct { struct { WCHAR *Buffer; SIZE_T Length; } ImagePathName; WCHAR *Environment; }
    RTL_USER_PROCESS_PARAMETERS;
static unsigned int fail_alloc, logged, allowed, present;
static char *app = "1174180", *dock = "1", *launch = "1", *exe = "explorer.exe", *install, *setting;
static char *host_value(const char *name)
{
    if (!strcmp(name, "MADEIRA_STEAM_HOST_APPID")) return app;
    if (!strcmp(name, "MADEIRA_DOCK_SESSION")) return dock;
    if (!strcmp(name, "MADEIRA_STEAM_HOST_LAUNCH")) return launch;
    if (!strcmp(name, "MADEIRA_EXE")) return exe;
    if (!strcmp(name, "MADEIRA_DOCK_INSTALLS_SESSION")) return install;
    if (!strcmp(name, "MADEIRA_FEX_HOST_INHERIT")) return setting;
    unsigned int key = !strcmp(name, "FEX_MADEIRA_HOST_CORES") ? 1 :
                       !strcmp(name, "FEX_MADEIRA_HOSTPROBE") ? 2 : 0;
    assert(key & allowed);
    if (!(key & present)) return NULL;
    return key == 1 ? "6" : "LRCPC2=1";
}
#define getenv host_value
#define malloc(size) (fail_alloc ? NULL : malloc(size))
#define dprintf(fd, format, mode, bits) (logged = (bits))
'''
code += r'''
static unsigned int cleared, translator_resets;
#define deck_rdr2_translator_reset() (++translator_resets)
static void fixture_unset(const char *name)
{
    if (!strcmp(name, "MADEIRA_FEX_HOST_INHERIT")) { cleared++; setting = NULL; }
}
#define unsetenv fixture_unset
static void end_settings(void)
{
''' + clear + r'''
}
#undef unsetenv
'''
code += function('static int ios_image_name_is(')
code += function('static WCHAR *ios_env_with(')
code += function('static WCHAR *ios_fex_service_env(')
code += r'''
static void widen(WCHAR *dst, const char *text)
{
    do { *dst++ = *text == '|' ? 0 : (unsigned char)*text; } while (*text++);
}
#define SCM "C:/Windows/System32/SERVICES.EXE"
#define SVC "C:\\Games\\RockstarService.exe"
#define BASE "A=0|"
#define CORES "FEX_MADEIRA_HOST_CORES=6|"
#define PROBE "FEX_MADEIRA_HOSTPROBE=LRCPC2=1|"
static void test(const char *parent, const char *child, const char *mode, unsigned int keys,
                 const char *in, const char *out, unsigned int expected)
{
    WCHAR p[128], c[128], env[256], original[256], want[256];
    ULONG bytes = (strlen(in) + 1) * sizeof(WCHAR);
    widen(p, parent); widen(c, child); widen(env, in); widen(original, in);
    RTL_USER_PROCESS_PARAMETERS a = {{p, strlen(parent)*2}, NULL}, b = {{c, strlen(child)*2}, env};
    setting = (char *)mode;
    logged = 0;
    allowed = keys;
    WCHAR *copy = ios_fex_service_env(&a, &b, &bytes);
    assert(b.Environment == env && !memcmp(env, original, (strlen(in) + 1) * sizeof(WCHAR)));
    assert(logged == expected && !!copy == !!out);
    if (!out) out = in;
    widen(want, out);
    assert(bytes == (strlen(out) + 1) * sizeof(WCHAR));
    assert(!memcmp(copy ? copy : env, want, bytes));
    free(copy);
}
int main(void)
{
    const char *off[] = { "", "0", "4", "01", "10", "2 ", "-1", "on" };
    present = 3;
    for (unsigned int i=0; i<sizeof(off)/sizeof(*off); ++i) test(SCM,SVC,off[i],0,BASE,NULL,0);
    test(SCM,SVC,"0",0,BASE,NULL,0);
    end_settings();
    assert(cleared == 1 && setting == NULL);
    assert(translator_resets == EXPECTED_RESETS);
    test(SCM,SVC,setting,3,BASE,BASE CORES PROBE,3);
    {
        WCHAR p[128], c[128], env[32];
        widen(p, SCM); widen(c, SVC); widen(env, BASE);
        RTL_USER_PROCESS_PARAMETERS parent = {{p, (sizeof(SCM) - 1) * 2}, NULL};
        RTL_USER_PROCESS_PARAMETERS child = {{c, (sizeof(SVC) - 1) * 2}, env};
        ULONG bytes = sizeof(BASE) * sizeof(WCHAR);
        allowed = logged = 0;
        assert(!ios_fex_service_env(NULL, &child, &bytes));
        assert(!ios_fex_service_env(&parent, NULL, &bytes));
        parent.ImagePathName.Length--;
        assert(!ios_fex_service_env(&parent, &child, &bytes));
        parent.ImagePathName.Length++;
        child.ImagePathName.Length--;
        assert(!ios_fex_service_env(&parent, &child, &bytes));
        child.ImagePathName.Length++;
        child.ImagePathName.Buffer = NULL;
        assert(!ios_fex_service_env(&parent, &child, &bytes));
        assert(!logged && bytes == sizeof(BASE) * sizeof(WCHAR));
    }
    test(SCM,SVC,NULL,3,BASE,BASE CORES PROBE,3);
    test("Launcher.exe",SVC,"3",0,BASE,NULL,0);
    test("myservices.exe",SVC,NULL,0,BASE,NULL,0);
    test(SCM,"fakeRockstarService.exe",NULL,0,BASE,NULL,0);
    test(SCM,"RockstarService.exe.bak",NULL,0,BASE,NULL,0);
    test(SCM,"",NULL,0,BASE,NULL,0);
    test("",SVC,NULL,0,BASE,NULL,0);
    test(SCM,"OtherService.exe","3",0,BASE,NULL,0);
    app = "271590"; test(SCM,SVC,NULL,0,BASE,NULL,0);
    app = "11741800"; test(SCM,SVC,"3",0,BASE,NULL,0);
    app = NULL; test(SCM,SVC,"1",0,BASE,NULL,0);
    app = "1174180";
    dock = NULL; test(SCM,SVC,NULL,0,BASE,NULL,0);
    dock = "0"; test(SCM,SVC,"3",0,BASE,NULL,0);
    dock = "1";
    launch = "0"; test(SCM,SVC,NULL,0,BASE,NULL,0);
    launch = NULL; test(SCM,SVC,"2",0,BASE,NULL,0);
    launch = "1";
    exe = NULL; test(SCM,SVC,NULL,0,BASE,NULL,0);
    exe = "other.exe"; test(SCM,SVC,NULL,0,BASE,NULL,0);
    exe = "explorer.exe";
    install = "1"; test(SCM,SVC,NULL,0,BASE,NULL,0);
    install = "0"; test(SCM,SVC,NULL,3,BASE,BASE CORES PROBE,3);
    install = NULL;
    test(SCM,SVC,"3",3,"|",CORES PROBE,3);
    test(SCM,SVC,"1",1,BASE,BASE CORES,1);
    test(SCM,SVC,"2",2,BASE,BASE PROBE,2);
    test(SCM,SVC,"3",3,BASE,BASE CORES PROBE,3);
    test(SCM,SVC,"3",3,"fex_madeira_host_cores=0|","fex_madeira_host_cores=0|" PROBE,2);
    test(SCM,SVC,"3",3,"FEX_MADEIRA_HOSTPROBE=|","FEX_MADEIRA_HOSTPROBE=|" CORES,1);
    test(SCM,SVC,"3",3,"FEX_MADEIRA_HOST_CORES=0|FEX_MADEIRA_HOSTPROBE=0|",NULL,0);
    test(SCM,SVC,"1",1,"FEX_MADEIRA_HOST_CORES_EXTRA=4|","FEX_MADEIRA_HOST_CORES_EXTRA=4|" CORES,1);
    fail_alloc = 1;
    test(SCM,SVC,"3",3,BASE,NULL,0);
    test(SCM,SVC,"3",3,"FEX_MADEIRA_HOST_CORES=0|",NULL,0);
    fail_alloc = 0;
    present = 2;
    test(SCM,SVC,"3",3,BASE,BASE PROBE,2);
    present = 1;
    test(SCM,SVC,NULL,3,BASE,BASE CORES,1);
    present = 0;
    test(SCM,SVC,"3",3,BASE,NULL,0);
    present = 3;
    test(SCM,SVC,NULL,3,"WINE_IOS_JIT_RX=0|", "WINE_IOS_JIT_RX=0|" CORES PROBE,3);
    return 0;
}
'''
with tempfile.TemporaryDirectory() as work:
    exe = Path(work) / 'check-service-env'
    subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', '-std=c11', '-Wall', '-Wextra', '-Werror',
                    '-DEXPECTED_RESETS=' + str(int(secondary)), '-O1', '-fsanitize=address,undefined', '-fno-sanitize-recover=all', '-x', 'c', '-', '-o', exe],
                   input=code, text=True, check=True)
    subprocess.run([exe], check=True)
