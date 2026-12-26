// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#include <stdint.h>
#include <stdatomic.h>
#include <time.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int game, other;
static const char *image;
static unsigned owner, style;
static int swapchain, topLevel;
static void *foreground;
static uint64_t elapsed;
static _Thread_local uint32_t lastError;
static _Atomic unsigned shows;

static int winios_swapchain_hwnd(void *hwnd) { return hwnd == &game && swapchain; }
static int winios_drv_census_owner(void *hwnd, unsigned *pid, unsigned *bits) {
    assert(hwnd == &game);
    lastError = 1;
    *pid = owner;
    *bits = style;
    return topLevel;
}
static int winios_drv_process_image(unsigned pid, char *out, unsigned size) {
    assert(pid == owner);
    if (!image) return 0;
    snprintf(out, size, "%s", image);
    return 1;
}
static int test_time(clockid_t id, struct timespec *t) {
    assert(id == CLOCK_MONOTONIC);
    *t = (struct timespec){(time_t)(elapsed / 1000), (long)(elapsed % 1000) * 1000000};
    return 0;
}

#define clock_gettime test_time
#include "DeckNFSWindow.h"
#undef clock_gettime

uint32_t RtlGetLastWin32Error(void) { return lastError; }
void RtlSetLastWin32Error(uint32_t value) { lastError = value; }
void *NtUserGetForegroundWindow(void) { return foreground; }
int32_t NtUserShowWindowAsync(void *hwnd, int32_t command) {
    assert(hwnd == &game && command == 5);
    assert(atomic_fetch_add(&shows, 1) == 0);
    lastError = 2;
    deck_nfs_poll(); // Simulate reentrancy from SW_SHOW.
    return 0;
}

static void reset(void) {
    deck_nfs_reset();
    setenv("MADEIRA_NFS13_WINDOW", "1", 1);
    image = "c:\\games\\most wanted\\nfs13.exe";
    owner = 23;
    foreground = NULL;
    elapsed = 1000;
    topLevel = swapchain = 1;
    shows = 0;
    lastError = 42;
}
static void frame(int visible) {
    style = visible ? 0x14000000 : 0x04ca0000;
    deck_nfs_frame(&game, 0, 0, 1560, 720, visible);
    assert(lastError == 42);
}
static void draw(void) {
    for (int i = 0; i < 4; i++) deck_nfs_drawable((uintptr_t)&game);
}
static void *pump(void *data) {
    lastError = 42;
    deck_nfs_poll();
    assert(lastError == 42);
    return data;
}
static void noShow(void) {
    draw();
    pump(NULL);
    assert(!shows);
}

int main(void) {
    reset();
    frame(0); noShow(); // Merely hidden when created.
    frame(1); frame(0);
    deck_nfs_drawable((uintptr_t)&other);
    deck_nfs_drawable((uintptr_t)&game);
    deck_nfs_drawable((uintptr_t)&game);
    pump(NULL);
    assert(!shows);
    draw();
    pthread_t threads[12];
    for (int i = 0; i < 12; i++) assert(!pthread_create(&threads[i], NULL, pump, NULL));
    for (int i = 0; i < 12; i++) assert(!pthread_join(threads[i], NULL));
    assert(shows == 1);
    frame(1); frame(0); draw(); pump(NULL);
    assert(shows == 1);

    reset(); unsetenv("MADEIRA_NFS13_WINDOW"); frame(1); frame(0); noShow();
    reset(); setenv("MADEIRA_NFS13_WINDOW", "0", 1); frame(1); frame(0); noShow();
    reset(); image = "c:\\ea\\eadesktop.exe"; frame(1); frame(0); noShow();
    reset(); image = "c:\\games\\notnfs13.exe"; frame(1); frame(0); noShow();
    reset(); image = NULL; frame(1); frame(0); noShow();
    reset(); topLevel = 0; frame(1); frame(0); noShow();
    reset(); swapchain = 0; frame(1); frame(0); noShow();
    reset(); frame(1); elapsed += 2001; frame(0); noShow();
    reset(); frame(1); frame(0); draw(); elapsed += 30001; noShow();
    reset(); frame(1); frame(0); draw(); deck_nfs_destroy(&game); noShow();
    reset(); frame(1); frame(0); draw(); deck_nfs_reset(); noShow();
    reset(); frame(1); frame(0); draw(); frame(1); noShow();
    reset(); frame(1); frame(0); draw(); owner++; noShow();
    reset(); frame(1); frame(0); draw(); swapchain = 0; noShow();
    reset(); frame(1); frame(0); draw(); style |= 0x20000000; noShow(); // WS_MINIMIZE
    reset(); frame(1); frame(0); draw(); style |= 0x08000000; noShow(); // WS_DISABLED
    reset(); frame(1); frame(0); draw(); foreground = &other; noShow();
    foreground = NULL; noShow(); // Never retry a rejected focus request.
    reset(); frame(1); frame(0); draw(); deck_nfs_destroy(&other);
    foreground = &game; pump(NULL); assert(shows == 1);
    puts("PASS NFS launch window, identity, focus, cancellation and concurrent pumps");
}
