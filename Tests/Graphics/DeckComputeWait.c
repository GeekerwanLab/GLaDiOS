// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

/* Stand-ins for the PE types, refcounts and worker timeline. */
typedef uint64_t UINT64;
typedef pthread_mutex_t CRITICAL_SECTION;
#define InitializeCriticalSection(m) assert(!pthread_mutex_init((m), NULL))
#define EnterCriticalSection(m) assert(!pthread_mutex_lock(m))
#define LeaveCriticalSection(m) assert(!pthread_mutex_unlock(m))
#define DeleteCriticalSection(m) assert(!pthread_mutex_destroy(m))

typedef struct mad_fence {
    unsigned refs, flags;
    UINT64 value, submitted, committed, serial;
} ID3D12Fence;
struct mad_queue { UINT64 serial, waits; };
static void ID3D12Fence_AddRef(ID3D12Fence *f) { assert(f->refs); ++f->refs; }
static void ID3D12Fence_Release(ID3D12Fence *f);

#include "../../Runtime/Graphics/DeckComputeWait.h"

static pthread_mutex_t timeline = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static int pending;
static void mad_wait_committed(struct mad_fence *f, UINT64 value) {
    EnterCriticalSection(&timeline);
    while (f->committed < value && f->value < value) {
        pending = 1;
        assert(!pthread_cond_broadcast(&changed));
        assert(!pthread_cond_wait(&changed, &timeline));
    }
    LeaveCriticalSection(&timeline);
}
static void mad_queue_note_wait(struct mad_queue *q, struct mad_fence *f, UINT64 value) {
    assert(f->value >= value || f->committed >= value);
    if (f->value < value && f->serial > q->serial) q->serial = f->serial;
    ++q->waits;
}

static struct deck_compute_waits waits;
static struct mad_queue compute;
static int check_release;
static void ID3D12Fence_Release(ID3D12Fence *f) {
    assert(f->refs);
    if (--f->refs == 0 && check_release) {
        /* A private-data destructor can re-enter the queue. */
        assert(!pthread_mutex_trylock(&waits.lock));
        assert(!waits.count);
        LeaveCriticalSection(&waits.lock);
        check_release = 0;
    }
}
static void *consume(void *arg) {
    deck_wait_consume(&waits, arg);
    return NULL;
}

int main(void) {
    ID3D12Fence f = {.refs = 1};
    assert(!deck_wait_defer(&waits, &f, 1));
    deck_wait_init(&waits);
    assert(!deck_wait_defer(&waits, &f, 0));
    f.flags = 1;
    assert(!deck_wait_defer(&waits, &f, 2));
    f.flags = 0; f.value = 1;
    assert(!deck_wait_defer(&waits, &f, 2));
    f.value = 0; f.submitted = 1;
    assert(!deck_wait_defer(&waits, &f, 2));
    f.submitted = 0; f.committed = 1;
    assert(!deck_wait_defer(&waits, &f, 2));
    f.committed = 0;

    /* Same render thread issues Wait before producing the direct Signal. */
    assert(deck_wait_defer(&waits, &f, 41));
    assert(f.refs == 2 && !compute.waits);
    f.serial = 171; f.submitted = f.committed = 41;
    deck_wait_consume(&waits, &compute);
    deck_wait_consume(&waits, &compute);
    assert(f.refs == 1 && !f.value && compute.serial == 171 && compute.waits == 1);

    /* Submitted alone cannot release the consumer. Two simultaneous
     * consumers must both observe the serial and release only once. */
    f = (ID3D12Fence){.refs=1};
    assert(deck_wait_defer(&waits, &f, 1024));
    f.submitted = 1024;
    ID3D12Fence_Release(&f);
    pthread_t a, b;
    assert(!pthread_create(&a, NULL, consume, &compute));
    EnterCriticalSection(&timeline);
    while (!pending) assert(!pthread_cond_wait(&changed, &timeline));
    assert(!pthread_create(&b, NULL, consume, &compute));
    assert(f.refs == 1 && compute.waits == 1);
    f.serial = 229; f.committed = 1024;
    assert(!pthread_cond_broadcast(&changed));
    LeaveCriticalSection(&timeline);
    assert(!pthread_join(a, NULL));
    assert(!pthread_join(b, NULL));
    assert(!f.refs && compute.waits == 2 && compute.serial == 229);

    /* Mixed signals, overflow, and destruction without a consumer. */
    ID3D12Fence cpu = {.refs=1}, gpu = {.refs=1};
    assert(deck_wait_defer(&waits, &cpu, 1));
    assert(deck_wait_defer(&waits, &gpu, 2));
    ID3D12Fence_Release(&cpu);
    check_release = 1;
    cpu.value = 1; cpu.serial = 450; gpu.committed = 2; gpu.serial = 207;
    deck_wait_consume(&waits, &compute);
    assert(!check_release && !cpu.refs && compute.waits == 4 && compute.serial == 229);
    f = (ID3D12Fence){.refs=1};
    for (unsigned i = 1; i <= 8; ++i) assert(deck_wait_defer(&waits, &f, i));
    assert(!deck_wait_defer(&waits, &f, 9) && f.refs == 9);
    deck_wait_destroy(&waits);
    assert(f.refs == 1 && compute.waits == 4 && !waits.count && !waits.enabled);
    puts("PASS deferred compute wait ordering, commit, two consumers, overflow and lifetime");
}
