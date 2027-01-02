// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once

/* Metro Exodus changes its window to WS_POPUP without recalculating the
 * non-client area. Wine still reports a 1554x688 client in a 1560x720
 * window. Match the size at creation. The game can ResizeBuffers to 16:9
 * before the first frame without resizing its wider window. Ask the owner
 * to recompute the client, preserving size, focus and order.
 * This runs on the caller of Present, before taking any submit locks. */
static void deck_refresh_client(struct mad_swapchain *s) {
    static int enabled = -1;
    typedef BOOL (WINAPI *rect_fn)(HWND, RECT *);
    typedef LONG (WINAPI *style_fn)(HWND, int);
    typedef int (WINAPI *class_fn)(HWND, LPWSTR, int);
    typedef BOOL (WINAPI *pos_fn)(HWND, HWND, int, int, int, int, UINT);
    if (!s->hwnd || __atomic_load_n(&s->deck_client_checked, __ATOMIC_RELAXED) ||
        !mad_deep_env_cfg_on("MADEIRA_D3D12_REFRESH_CLIENT",
            "d3d12-refresh-client", 0, &enabled) ||
        InterlockedExchange(&s->deck_client_checked, 1)) return;

    HMODULE u = GetModuleHandleW(L"user32.dll");
    if (!u) return;
    rect_fn window = (rect_fn)(void *)GetProcAddress(u, "GetWindowRect");
    rect_fn client = (rect_fn)(void *)GetProcAddress(u, "GetClientRect");
    style_fn style = (style_fn)(void *)GetProcAddress(u, "GetWindowLongW");
    class_fn cls = (class_fn)(void *)GetProcAddress(u, "GetClassNameW");
    pos_fn pos = (pos_fn)(void *)GetProcAddress(u, "SetWindowPos");
    if (!window || !client || !style || !cls || !pos) return;

    WCHAR name[32] = {0};
    RECT w, c;
    if (!cls(s->hwnd, name, 32) || memcmp(name, L"_uengine_", sizeof L"_uengine_")) return;
    LONG flags = style(s->hwnd, GWL_STYLE);
    if (!(flags & WS_POPUP) || (flags & (WS_CHILD | WS_CAPTION | WS_THICKFRAME)) ||
        !window(s->hwnd, &w) || !client(s->hwnd, &c) ||
        w.right <= w.left || w.bottom <= w.top ||
        (UINT)w.right - (UINT)w.left != s->deck_window_width ||
        (UINT)w.bottom - (UINT)w.top != s->deck_window_height ||
        c.right <= 0 || c.bottom <= 0 || (UINT)c.right > s->deck_window_width ||
        (UINT)c.bottom >= s->deck_window_height) return;
    BOOL ok = pos(s->hwnd, NULL, 0, 0, 0, 0,
                  SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                  SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_ASYNCWINDOWPOS);
    d3d12_log("[madeira-d3d12] d3d12-refresh-client: %ldx%ld in %ux%u, request=%d\n",
              c.right, c.bottom, s->deck_window_width, s->deck_window_height, ok);
}
