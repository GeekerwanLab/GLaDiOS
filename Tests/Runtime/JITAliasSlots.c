// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
static pthread_mutex_t ios_pool_lock = PTHREAD_MUTEX_INITIALIZER;
#define ios_mono_alias_retire(...) ((void)0)
#define ios_mono_alias_publish(...) ((void)0)
#define ERR(...) ((void)0)
#define dprintf(...) ((void)0)
#include "jit_alias.h"

static const uintptr_t base = 0x7000000000ull, rw = 0x120000000ull, rx = 0x180000000ull;
static unsigned notes[IOS_JIT_MAX_ANON_ALIASES];

static void probe(uintptr_t addr)
{
    uintptr_t expected_rw = 0, expected_rx = 0, expected_end = 0, end = 0;
    for (int i = 0; i < ios_jit_anon_alias_count; i++) {
        struct ios_jit_anon_alias *a = &ios_jit_anon_aliases[i];
        if (!a->user_va || addr < a->user_va || addr >= a->user_va_end) continue;
        expected_rw = a->jit_rw_alias + (addr - a->user_va);
        if (a->jit_rx_alias) expected_rx = a->jit_rx_alias + (addr - a->user_va);
        expected_end = a->user_va_end;
        notes[i]++;
        break;
    }
    assert(ios_jit_anon_alias_lookup(addr) == expected_rw);
    assert(ios_jit_anon_alias_lookup_rx(addr) == expected_rx);
    assert(ios_jit_anon_alias_lookup_span(addr, &end) == !!expected_end && end == expected_end);
    assert(ios_jit_anon_alias_lookup_span(addr, NULL) == !!expected_end);
    ios_jit_anon_alias_note_write(addr);
}

static void retire(unsigned slot)
{
    pthread_mutex_lock(&ios_pool_lock);
    __atomic_store_n(&ios_jit_anon_aliases[slot].user_va_end, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&ios_jit_anon_aliases[slot].user_va, 0, __ATOMIC_RELEASE);
    ios_jit_anon_alias_recompute_bounds();
    pthread_mutex_unlock(&ios_pool_lock);
}

static void publish(unsigned i)
{
    uintptr_t a = base + 0x20000 * i;
    assert(ios_jit_anon_alias_add((void *)a, 0x4000, (void *)(rw + i * 0x4000)));
    ios_jit_anon_alias_set_rx((void *)a, (void *)(rx + i * 0x4000));
}

static _Atomic unsigned ready, published, done;

static void *reader(void *arg)
{
    unsigned seed = (unsigned)(uintptr_t)arg;
    atomic_fetch_add(&ready, 1);
    for (unsigned pass = 0; pass < 16384 || !atomic_load(&done); pass++) {
        seed = seed * 1664525u + 1013904223u;
        unsigned i = seed % atomic_load(&published), off = seed & 0x3fff;
        uintptr_t a = base + i * 0x20000 + off;
        assert(ios_jit_anon_alias_lookup(a) == rw + i * 0x4000 + off);
        assert(ios_jit_anon_alias_lookup_rx(a) == rx + i * 0x4000 + off);
    }
    return NULL;
}

// Readers only compare addresses. All entries use synthetic integer ranges.
static _Atomic unsigned overlap_ready;
static void* overlapping_reader(void* unused)
{
    (void)unused;
    unsigned matches = 0;
    atomic_fetch_add(&overlap_ready, 1);
    for (unsigned iteration = 0; iteration < 100000; ++iteration) {
        void *write = NULL, *exec = NULL;
        if (!ios_jit_anon_alias_find_cover((void *)(base + 0x2000), 1, &write, &exec)) {
            // A lookup may decline under sustained replacement.
            continue;
        }
        ++matches;
        assert(((uintptr_t)write == rw + 0x2000 && (uintptr_t)exec == rx + 0x2000) ||
               ((uintptr_t)write == rw + 0x11000 && (uintptr_t)exec == rx + 0x11000));
    }
    assert(matches != 0);
    return NULL;
}

static void check_replacement(void)
{
    pthread_t readers[4];
    struct ios_jit_anon_alias prior = ios_jit_anon_aliases[0], next = {
        .user_va = base + 0x1000, .user_va_end = base + 0x5000,
        .jit_rw_alias = rw + 0x10000, .jit_rx_alias = rx + 0x10000
    };
    uintptr_t probe = base + 0x2000;
    // A reader must not wait for an interrupted writer. Simulate stops
    // after staging, during replacement and after the final publication.
    pthread_mutex_lock(&ios_pool_lock);
    uint64_t version = ios_alias_generation[0];
    assert(!(version & 1));
    ios_alias_pending = next;
    assert(ios_jit_anon_alias_lookup(probe) == rw + 0x2000);
    ios_alias_generation[0] = version + 1;
    ios_jit_anon_aliases[0].jit_rw_alias = next.jit_rw_alias;
    assert(ios_jit_anon_alias_lookup(probe) == rw + 0x11000);
    assert(ios_jit_anon_alias_lookup_rx(probe) == rx + 0x11000);
    ios_jit_anon_aliases[0] = next;
    ios_alias_generation[0] = version + 2;
    ios_alias_pending = prior;
    assert(ios_jit_anon_alias_lookup(probe) == rw + 0x11000);
    pthread_mutex_unlock(&ios_pool_lock);

    for (int i = 0; i < 4; ++i) assert(!pthread_create(&readers[i], NULL, overlapping_reader, NULL));
    while (atomic_load(&overlap_ready) < 4) sched_yield();
    for (unsigned i = 0; i < 50000; ++i) {
        struct ios_jit_anon_alias a = (i & 1) ? prior : next;
        assert(ios_jit_anon_alias_add_pair((void *)a.user_va, a.user_va_end - a.user_va,
                                           (void *)a.jit_rw_alias, (void *)a.jit_rx_alias));
    }
    for (int i = 0; i < 4; ++i) assert(!pthread_join(readers[i], NULL));
    assert(ios_jit_anon_alias_lookup(probe) == rw + 0x2000);
    uintptr_t lo, hi;
    assert(ios_jit_anon_alias_overlaps((void *)(base - 1), 2, &lo, &hi));
    assert(lo == base && hi == base + 0x4000);
    assert(!ios_jit_anon_alias_overlaps((void *)(base - 1), 1, NULL, NULL));
    assert(!ios_jit_anon_alias_overlaps((void *)base, 0, NULL, NULL));
}

int main(void)
{
    pthread_t threads[4];
    assert(!ios_jit_anon_alias_may_overlap(0, UINTPTR_MAX));
    assert(!ios_jit_anon_alias_add((void *)base, 0, (void *)rw));
    assert(!ios_jit_anon_alias_add((void *)(UINTPTR_MAX - 1), 2, (void *)rw));
    publish(0);
    published = 1;
    for (unsigned i = 0; i < 4; i++) assert(!pthread_create(&threads[i], NULL, reader, (void *)(uintptr_t)i));
    while (atomic_load(&ready) < 4) sched_yield();
    for (unsigned i = 1; i < 1024; i++) {
        publish(i);
        atomic_store(&published, i + 1);
    }
    /* Each of the first 128 aliases occupies a separate bucket in this layout.
     * Check the work bound independently of host scheduling and timer precision. */
    unsigned candidates = 0;
    for (int i = 0; i < 128; ++i) {
        int first, end = ios_alias_candidates(base + 0x20000 * i, &first);
        assert(first <= i && i < end);
        candidates += end - first;
    }
    assert(candidates == 128);
    /* Recycle another slot while existing mappings remain in use. */
    for (unsigned i = 0; i < 256; i++) {
        publish(1024 + i);
        retire(1024);
    }
    done = 1;
    for (unsigned i = 0; i < 4; i++) assert(!pthread_join(threads[i], NULL));
    check_replacement();
    for (unsigned i = 1024; i < IOS_JIT_MAX_ANON_ALIASES; i++) publish(i);
    assert(!ios_jit_anon_alias_add((void *)(base - 0x10000), 1, (void *)rw));
    for (unsigned i = 0; i < IOS_JIT_MAX_ANON_ALIASES; i++) {
        uintptr_t p = base + 0x20000 * i;
        probe(p - 1);
        probe(p);
        probe(p + 0x3fff);
        probe(p + 0x4000);
    }
    /* Replace a slot with a range spanning the following entry. First match wins. */
    uintptr_t p = base + 0x20000 * 13;
    assert(ios_jit_anon_alias_add((void *)(p + 1), 0x20002, (void *)rw));
    probe(p);
    probe(p + 1);
    probe(p + 0x20000);
    probe(p + 0x20003);
    retire(13);
    probe(p + 0x20000);
    uintptr_t hi = UINTPTR_MAX, lo = hi - 0x20010000;
    assert(ios_jit_anon_alias_add((void *)lo, hi - lo, (void *)rw));
    probe(lo - 1);
    probe(lo);
    probe(hi - 1);
    probe(hi);
    for (unsigned i = 0; i < 8192; i++) probe(lo + i * 65536);
    for (unsigned i = 0; i < IOS_JIT_MAX_ANON_ALIASES; i++) assert(notes[i] == ios_alias_write_gen[i]);
    puts("Wine JIT alias publication, overlap, retirement and writes passed (128 candidates for 128 sparse hits)");
}
