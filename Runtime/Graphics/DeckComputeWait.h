// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#ifndef DECK_COMPUTE_WAIT_H
#define DECK_COMPUTE_WAIT_H

/* In synchronous replay the render thread may be responsible for both a
 * compute queue wait and the later direct queue signal. Retain fresh fences
 * until the first consumer. The commit check and serial propagation are the
 * same ones used by the submission worker. Never advance the fence here. */
struct mad_queue;
static void mad_wait_committed(struct mad_fence *, UINT64);
static void mad_queue_note_wait(struct mad_queue *, struct mad_fence *, UINT64);

enum { deck_max_compute_waits = 8 };
struct deck_compute_waits {
    int enabled;
    CRITICAL_SECTION lock;
    unsigned count;
    struct { ID3D12Fence *fence; UINT64 value; } entries[deck_max_compute_waits];
};

static void deck_wait_init(struct deck_compute_waits *w) {
    InitializeCriticalSection(&w->lock);
    w->enabled = 1;
}

/* Only the unsubmitted, initially zero path is eligible. Ineligible waits
 * (including overflow) retain the original queue_Wait behavior. */
static int deck_wait_defer(struct deck_compute_waits *w, struct mad_fence *f, UINT64 value) {
    int queued = 0;
    if (!w->enabled || !value || f->flags ||
        __atomic_load_n(&f->value, __ATOMIC_ACQUIRE) ||
        __atomic_load_n(&f->submitted, __ATOMIC_ACQUIRE) ||
        __atomic_load_n(&f->committed, __ATOMIC_ACQUIRE)) return 0;
    EnterCriticalSection(&w->lock);
    if (w->count < deck_max_compute_waits) {
        ID3D12Fence *fence = (ID3D12Fence *)f;
        ID3D12Fence_AddRef(fence);
        w->entries[w->count].fence = fence;
        w->entries[w->count++].value = value;
        queued = 1;
    }
    LeaveCriticalSection(&w->lock);
    return queued;
}

/* Do not hold the Metal submission lock while awaiting another queue. The
 * private lock prevents a second consumer from racing past a pending wait. */
static void deck_wait_consume(struct deck_compute_waits *w, struct mad_queue *q) {
    if (!w->enabled) return;
    ID3D12Fence *release[deck_max_compute_waits];
    EnterCriticalSection(&w->lock);
    unsigned count = w->count;
    for (unsigned i = 0; i < count; ++i) {
        struct mad_fence *f = (struct mad_fence *)w->entries[i].fence;
        if (q) {
            mad_wait_committed(f, w->entries[i].value);
            mad_queue_note_wait(q, f, w->entries[i].value);
        }
        release[i] = w->entries[i].fence;
    }
    w->count = 0;
    if (!q) w->enabled = 0;
    LeaveCriticalSection(&w->lock);
    /* Final Release may call an application-owned private data interface. */
    for (unsigned i = 0; i < count; ++i) ID3D12Fence_Release(release[i]);
}

static void deck_wait_destroy(struct deck_compute_waits *w) {
    if (!w->enabled) return;
    deck_wait_consume(w, NULL);
    DeleteCriticalSection(&w->lock);
}
#endif
