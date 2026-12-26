// SPDX-License-Identifier: GPL-3.0-only
#include "DeckStackWatch.h"
#include <assert.h>
#include <stdio.h>

static int running;
int wine_process_is_running(void) { return running; }

int main(void) {
    const uint64_t second = 24000000;
    bcd_frame_set_timebase(125, 3);
    bcd_frame_stats_begin();
    assert(!ideck_needs_thread_dump(0, 0, second));
    running = 1;
    assert(ideck_needs_thread_dump(0, 0, second));
    assert(!ideck_needs_thread_dump(1, 0, second));
    uint64_t now = second;
    for (unsigned i = 1; i <= 3600; i++) {
        now += second / 60;
        bcd_frame_ring_push_at(now);
        if (i % 1200 == 0) assert(!ideck_needs_thread_dump(0, 0, now + second / 2));
    }
    assert(!ideck_needs_thread_dump(0, 0, now - 1));
    assert(!ideck_needs_thread_dump(0, 0, now));
    assert(ideck_needs_thread_dump(0, 1, now));
    assert(!ideck_needs_thread_dump(1, 1, now));
    now += 5 * second;
    assert(!ideck_needs_thread_dump(0, 0, now - 1));
    assert(ideck_needs_thread_dump(0, 0, now));
    assert(!ideck_needs_thread_dump(1, 0, now));
    bcd_pause_set(1);
    assert(!ideck_needs_thread_dump(0, 0, now + 20 * second));
    bcd_pause_set(0);
    now += 21 * second;
    bcd_frame_ring_push_at(now);
    assert(!ideck_needs_thread_dump(0, 0, now + 1));
    bcd_frame_stats_begin();
    assert(ideck_needs_thread_dump(0, 0, now + 1));
    running = 0;
    assert(!ideck_needs_thread_dump(0, 0, now + 1));
    puts("PASS compositor diagnostics during startup, gameplay, pause, stalls and session changes");
}
