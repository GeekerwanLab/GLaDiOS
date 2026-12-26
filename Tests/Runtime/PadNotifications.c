// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include "WiniosGamepad.h"
#include "DeckPadChange.h"

static _Atomic unsigned sent;
static _Thread_local uint32_t last_error = 42;
static int expect_slot_zero;
uint32_t RtlGetLastWin32Error(void) { return last_error; }
void RtlSetLastWin32Error(uint32_t error) { last_error = error; }

int32_t NtUserPostMessage(void *window, uint32_t msg, uintptr_t w, intptr_t l)
{
    assert((uintptr_t)window == 0xffff && msg == 0x219 && w == 7 && !l);
    struct winios_gamepad state;
    assert(winios_gamepad_get_state(0, &state) == expect_slot_zero);
    assert(!ideck_post_pad_change());  // cannot recursively claim the same edge
    last_error = 5;
    atomic_fetch_add(&sent, 1);
    return 1;
}

static void *pump(void *unused)
{
    (void)unused;
    ideck_post_pad_change();
    assert(last_error == 42);
    return NULL;
}

int main(void)
{
    struct winios_gamepad p = { .connected = 1, .buttons = 0x1000, .lx = 1000 }, read;
    struct winios_hidpad h = { .connected = 1 };
    winios_gamepad_set_state(-1, &p);
    winios_gamepad_set_state(4, &p);
    winios_gamepad_set_state(0, NULL);
    assert(!ideck_post_pad_change() && !sent);
    winios_gamepad_set_state(0, &p);
    expect_slot_zero = 1;
    assert(ideck_post_pad_change() && sent == 1 && last_error == 42);
    for (int i = 0; i < 10000; ++i) {
        p.lx = (int16_t)i;
        p.buttons ^= 0x1000;
        winios_gamepad_set_state(0, &p);
        assert(!ideck_post_pad_change());
    }
    assert(winios_gamepad_get_state(0, &read) && read.lx == 9999 && read.buttons == 0x1000);
    uint32_t old = read.packet;
    winios_gamepad_set_state(0, NULL);
    expect_slot_zero = 0;
    assert(ideck_post_pad_change() && sent == 2);
    assert(!winios_gamepad_get_state(0, &read) && !read.buttons && !read.lx);
    p.buttons = p.lx = 0;
    for (int i = 0; i < 4; ++i) winios_gamepad_set_state(i, &p);
    expect_slot_zero = 1;
    assert(winios_gamepad_get_state(0, &read) && read.packet > old && !read.buttons && !read.lx);
    pthread_t threads[16];
    for (int i = 0; i < 16; ++i) assert(!pthread_create(&threads[i], NULL, pump, NULL));
    for (int i = 0; i < 16; ++i) assert(!pthread_join(threads[i], NULL));
    assert(sent == 3);
    winios_gamepad_set_state(3, NULL);
    assert(ideck_post_pad_change() && sent == 4);
    winios_hidpad_set_state(&h);
    assert(ideck_post_pad_change() && sent == 5);
    h.buttons = 4;
    winios_hidpad_set_state(&h);
    assert(!ideck_post_pad_change());
    winios_hidpad_set_state(NULL);
    assert(ideck_post_pad_change() && sent == 6);
    puts("PASS XInput/HID snapshots, reconnect, coalescing, input traffic and concurrent Wine pumps");
}
