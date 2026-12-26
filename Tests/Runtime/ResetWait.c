/* SPDX-License-Identifier: GPL-3.0-only
 * Exercise the same registration, predicate and last-replay logic as the PE.
 * A condition variable models the compare-and-wait operation under its lock.
 */
#include <assert.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>

typedef int32_t LONG;
#define LOAD(p) __atomic_load_n((p), __ATOMIC_SEQ_CST)
#define STORE(p, n) __atomic_store_n((p), (n), __ATOMIC_SEQ_CST)
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static volatile LONG jobs, waiting, calls, wakes, generation, parked;
static int script, hold_until_signal, payload[3];

static int deck_wait_addr(volatile LONG *address, LONG expected) {
    LONG call = __atomic_add_fetch(&calls, 1, __ATOMIC_SEQ_CST);
    assert(address == &jobs && expected > 0);
    if (script) {
        if (call == 1) return 0;  /* early wake */
        if (call == 2) return 1;  /* timeout */
        return -1;               /* fallback */
    }
    assert(!pthread_mutex_lock(&lock));
    if (LOAD(address) == expected) {
        if (hold_until_signal) __atomic_add_fetch(&parked, 1, __ATOMIC_SEQ_CST);
        do {
            assert(!pthread_cond_wait(&changed, &lock));
        } while (hold_until_signal && !LOAD(&wakes));
    }
    assert(!pthread_mutex_unlock(&lock));
    return 0;
}
static void deck_wake_all(volatile LONG *address) {
    assert(address == &jobs);
    __atomic_add_fetch(&wakes, 1, __ATOMIC_SEQ_CST);
    assert(!pthread_mutex_lock(&lock));
    assert(!pthread_cond_broadcast(&changed));
    assert(!pthread_mutex_unlock(&lock));
}
#include "../../Tools/Build/ResetWait.h"

static void *reader(void *unused) {
    (void)unused;
    assert(!deck_wait_reset(&jobs, &waiting));
    assert(!LOAD(&jobs) && payload[0] == 42);
    return NULL;
}
static void *replay(void *data) {
    int slot = *(int *)data;
    for (int i = 1; i <= 4096; ++i) {
        while (LOAD(&generation) != i) sched_yield();
        payload[slot] = i;
        deck_complete_reset(&jobs, &waiting);
    }
    return NULL;
}
int main(void) {
    pthread_t threads[3];
    int slots[] = {0, 1, 2};
    assert(!deck_wait_reset(&jobs, &waiting) && !calls);
    jobs = script = 1;
    assert(deck_wait_reset(&jobs, &waiting) == 3);
    assert(!waiting && jobs == 1 && calls == 3);
    deck_complete_reset(&jobs, &waiting);
    assert(!jobs && !wakes);

    script = calls = 0;
    jobs = 2;
    // Make all three waiters enter the wait before advancing the counter.
    // Registration alone does not guarantee the worker needs to wake them.
    hold_until_signal = 1;
    for (int i = 0; i < 3; ++i) assert(!pthread_create(threads + i, NULL, reader, NULL));
    while (LOAD(&parked) != 3) sched_yield();
    deck_complete_reset(&jobs, &waiting);
    assert(!LOAD(&wakes) && LOAD(&waiting) == 3);
    payload[0] = 42;
    deck_complete_reset(&jobs, &waiting);
    for (int i = 0; i < 3; ++i) assert(!pthread_join(threads[i], NULL));
    assert(!waiting && wakes == 1);
    hold_until_signal = 0;

    for (int i = 0; i < 3; ++i) assert(!pthread_create(threads + i, NULL, replay, slots + i));
    for (int i = 1; i <= 4096; ++i) {
        STORE(&jobs, 3);
        STORE(&generation, i);
        if (i % 11 == 0) sched_yield();
        assert(!deck_wait_reset(&jobs, &waiting));
        for (int j = 0; j < 3; ++j) assert(payload[j] == i);
    }
    for (int i = 0; i < 3; ++i) assert(!pthread_join(threads[i], NULL));
    assert(!waiting && !jobs);
    puts("PASS Reset registration, early return, timeout, fallback and 12288 replays");
}
