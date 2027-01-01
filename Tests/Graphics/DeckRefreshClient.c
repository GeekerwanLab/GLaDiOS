// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

#define WINAPI
typedef void *HWND, *HMODULE;
typedef wchar_t WCHAR, *LPWSTR;
typedef int BOOL;
typedef int32_t LONG;
typedef uint32_t UINT;
typedef struct { LONG left, top, right, bottom; } RECT;
struct mad_swapchain {
    HWND hwnd;
    UINT deck_window_width, deck_window_height;
    LONG deck_client_checked;
    struct { UINT Width, Height; } desc;
};
enum {
    GWL_STYLE = -16, WS_POPUP = 0x80000000u, WS_CHILD = 0x40000000,
    WS_CAPTION = 0xc00000, WS_THICKFRAME = 0x40000,
    SWP_NOSIZE = 1, SWP_NOMOVE = 2, SWP_NOZORDER = 4, SWP_NOACTIVATE = 16,
    SWP_FRAMECHANGED = 32, SWP_NOOWNERZORDER = 512, SWP_ASYNCWINDOWPOS = 16384
};
static int enabled, missing, requests, loads;
static const WCHAR *name = L"_uengine_";
static HWND hwnd = &requests;
static RECT outer = {-32, 0, 1528, 720}, inner = {0, 0, 1554, 688};
static LONG style = (LONG)(WS_POPUP | 0x14000000);
static int mad_deep_env_cfg_on(const char *env, const char *key, int fallback, int *cache) {
    assert(!strcmp(env, "MADEIRA_D3D12_REFRESH_CLIENT"));
    assert(!strcmp(key, "d3d12-refresh-client") && fallback == 0);
    return *cache = enabled;
}
static LONG InterlockedExchange(LONG *p, LONG v) { return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST); }
static HMODULE GetModuleHandleW(const WCHAR *dll) {
    assert(!wcscmp(dll, L"user32.dll"));
    loads++;
    return &loads;
}
static BOOL get_outer(HWND h, RECT *r) { assert(h == hwnd); *r = outer; return 1; }
static BOOL get_inner(HWND h, RECT *r) { assert(h == hwnd); *r = inner; return 1; }
static LONG get_style(HWND h, int i) { assert(h == hwnd && i == GWL_STYLE); return style; }
static int get_class(HWND h, LPWSTR out, int cap) {
    assert(h == hwnd && cap > wcslen(name));
    wcscpy(out, name);
    return (int)wcslen(name);
}
static BOOL set_pos(HWND h, HWND z, int x, int y, int w, int ht, UINT flags) {
    assert(h == hwnd && !z && !x && !y && !w && !ht);
    assert(flags == (SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_ASYNCWINDOWPOS));
    requests++;
    return 1;
}
static void *GetProcAddress(HMODULE module, const char *key) {
    assert(module == &loads);
    if (!strcmp(key, "GetWindowRect")) return (void *)get_outer;
    if (!strcmp(key, "GetClientRect")) return (void *)get_inner;
    if (!strcmp(key, "GetWindowLongW")) return (void *)get_style;
    if (!strcmp(key, "GetClassNameW")) return (void *)get_class;
    assert(!strcmp(key, "SetWindowPos"));
    return missing ? NULL : (void *)set_pos;
}
static void d3d12_log(const char *format, ...) { (void)format; }
#include "../../Runtime/Graphics/DeckRefreshClient.h"

static void check_size(int expected, UINT width, UINT height, UINT buffer_width) {
    struct mad_swapchain s = { hwnd, width, height, 0, { buffer_width, height } };
    requests = loads = 0;
    deck_refresh_client(&s);
    deck_refresh_client(&s);
    assert(requests == expected && loads == (enabled && hwnd));
}

static void check(int expected) {
    check_size(expected, 1560, 720, 1560);
}

int main(void) {
    check(0);
    enabled = 1;
    hwnd = NULL; check(0); hwnd = &requests;
    missing = 1; check(0); missing = 0;
    name = L"_uengine_other"; check(0); name = L"_uengine_";
    for (int i = 0; i < 3; i++) {
        LONG extra = (LONG[]){WS_CHILD, WS_THICKFRAME, WS_CAPTION}[i];
        style |= extra; check(0); style &= ~extra;
    }
    style ^= WS_POPUP; check(0); style ^= WS_POPUP;
    outer.right--; check(0); outer.right++;
    outer.left = INT32_MIN; check(0); outer.left = -32;
    inner.bottom = 720; check(0);
    inner.bottom = 0; check(0);
    inner.bottom = 688; inner.right = 1561; check(0);
    inner.right = 1554; check(1);
    inner.right = 1560; check(1);
    // The game requested 1404x648, then resized only the buffers to 1152x648.
    outer = (RECT){0, 0, 1404, 648};
    inner = (RECT){0, 0, 1398, 616};
    check_size(1, 1404, 648, 1152);
    check_size(0, 1152, 648, 1152);
    inner = outer;
    check_size(0, 1404, 648, 1152);
    puts("PASS: one client refresh per matching borderless swapchain");
}
