/* SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 GeekerwanLab
 * Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
 *
 * Included once by the Madeira PE implementation. No public ABI. Only
 * allocated on devices with an active Metal 4 queue.
 *
 * Recording owns the references. A successful commit moves the entire
 * list, without allocating, to a per-device FIFO. Completion requires
 * that exact M3 command buffer or an exact M4 feedback entry. Neither a
 * predicted serial nor a CPU-advanced shared event proves completion.
 * Keep the existing two-batch grace period, counting confirmed commits.
 */
#ifndef DECK_M4_LIFETIME_H
#define DECK_M4_LIFETIME_H

#define MAD_M4_PAGE_REFS 32u
#define MAD_M4_RESERVE 32u
/* The host feedback ring has 256 entries. Stop before an unseen receipt
 * could be evicted. WMT submits one feedback entry per PE batch. */
#define MAD_M4_MAX_FEEDBACK 128
#define MAD_M4_MAX_PENDING 1024u

struct mad_m4_batch {
    struct mad_m4_batch *next, *more;
    struct mad_device *device;
    struct mad_queue *owner;          /* checked only before commit */
    obj_handle_t cb;
    UINT64 opened, serial, after;
    unsigned n, spare;
    obj_handle_t obj[MAD_M4_PAGE_REFS];
    UINT8 unres[MAD_M4_PAGE_REFS];
};
struct mad_m4_life {
    SRWLOCK lock;
    struct mad_m4_batch *active, *head, *tail, *old, *grace;
    struct mad_m4_batch *cache, *spares;
    unsigned cached;
    UINT64 opened, posted, done;
    volatile LONG collecting, receipts, fatal;
    volatile LONG draining, active_users;
    volatile LONG retries, recovered, discarded, emergency;
    struct mad_m4_batch reserve[MAD_M4_RESERVE];
};

static int mad_m4_collect_ex(struct mad_device *d, int shutdown, int *did_run);
static int mad_m4_collect(struct mad_device *d, int shutdown);

static struct mad_m4_life *mad_m4_life_new(void) {
    struct mad_m4_life *l = calloc(1, sizeof *l);
    if (!l) return NULL;
    InitializeSRWLock(&l->lock);
    for (unsigned k = 0; k < MAD_M4_RESERVE; k++) {
        l->reserve[k].next = l->spares;
        l->spares = &l->reserve[k];
    }
    return l;
}

/* A void ExecuteCommandLists cannot return an HRESULT. Make terminal
 * encoding failures visible through GetDeviceRemovedReason and Present.
 * Do not let a later Signal disguise a partially submitted recording. */
static void mad_m4_stop(struct mad_device *d, const char *why) {
    struct mad_m4_life *l;
    if (!d) return;
    InterlockedExchange(&d->mtl4_faulted, 1);
    InterlockedExchange(&d->device_lost, 1);
    l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    if (l && !InterlockedExchange(&l->fatal, 1)) {
        InterlockedIncrement(&d->mtl4_fatal_stops);
        d3d12_log("[mtl4-lifetime] device removed: %s\n", why);
    }
}
static int mad_m4_stopped(struct mad_device *d) {
    struct mad_m4_life *l = d ? __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE) : NULL;
    return l && __atomic_load_n(&l->fatal, __ATOMIC_ACQUIRE);
}

static struct mad_m4_batch *mad_m4_take(struct mad_device *d) {
    struct mad_m4_life *l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    struct mad_m4_batch *b;
    int spare = 0;
    if (!l) return NULL;
    AcquireSRWLockExclusive(&l->lock);
    b = l->cache;
    if (b) { l->cache = b->next; l->cached--; }
    ReleaseSRWLockExclusive(&l->lock);
    if (!b) b = malloc(sizeof *b);
    if (!b) {
        AcquireSRWLockExclusive(&l->lock);
        b = l->spares;
        if (b) l->spares = b->next;
        ReleaseSRWLockExclusive(&l->lock);
        if (!b) { mad_m4_stop(d, "out of retirement storage"); return NULL; }
        spare = 1;
        InterlockedIncrement(&l->emergency);
    }
    memset(b, 0, sizeof *b);
    b->device = d;
    b->spare = spare;
    return b;
}
static void mad_m4_put(struct mad_m4_batch *b) {
    struct mad_m4_life *l = __atomic_load_n(&b->device->m4life, __ATOMIC_ACQUIRE);
    if (!l) {
        if (!b->spare) free(b);
        return;
    }
    AcquireSRWLockExclusive(&l->lock);
    if (b->spare) { b->next = l->spares; l->spares = b; }
    else if (l->cached < 64) { b->next = l->cache; l->cache = b; l->cached++; }
    else {
        ReleaseSRWLockExclusive(&l->lock);
        free(b);
        return;
    }
    ReleaseSRWLockExclusive(&l->lock);
}

static int mad_m4_pin(struct mad_m4_batch *b, obj_handle_t o, UINT8 unres) {
    if (!o) return 1;
    if (!b) return 0;
    struct mad_m4_batch *p = b->more ? b->more : b;
    if (p->n == MAD_M4_PAGE_REFS) {
        p = mad_m4_take(b->device);
        if (!p) return 0;
        p->more = b->more;
        b->more = p;
    }
    p->unres[p->n] = unres;
    p->obj[p->n++] = o;
    return 1;
}

/* An object replaced outside a recording can have several readers.
 * Its cut includes every open recording that could still name it. */
static void mad_m4_old(struct mad_device *d, obj_handle_t o, UINT8 unres) {
    struct mad_m4_life *l;
    struct mad_m4_batch *b;
    if (!d || !o) return;
    l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    if (!l) return;
    InterlockedIncrement(&l->active_users);
    if (__atomic_load_n(&l->draining, __ATOMIC_ACQUIRE)) {
        InterlockedDecrement(&l->active_users);
        return; /* teardown active: quarantine the reference, never free it early */
    }
    b = mad_m4_take(d);
    if (!b) {
        InterlockedDecrement(&l->active_users);
        return; /* terminal OOM: quarantine the reference, never free it early */
    }
    mad_m4_pin(b, o, unres);
    AcquireSRWLockExclusive(&l->lock);
    b->opened = l->opened;
    b->next = l->old;
    l->old = b;
    ReleaseSRWLockExclusive(&l->lock);
    InterlockedDecrement(&l->active_users);
}

static struct mad_m4_batch *mad_m4_begin(struct mad_queue *q) {
    struct mad_device *d = q->device;
    struct mad_m4_life *l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    struct mad_m4_batch *b;
    if (!l || mad_m4_stopped(d)) return NULL;
    InterlockedIncrement(&l->active_users);
    if (__atomic_load_n(&l->draining, __ATOMIC_ACQUIRE)) {
        InterlockedDecrement(&l->active_users);
        return NULL;
    }
    b = mad_m4_take(d);
    if (!b) {
        InterlockedDecrement(&l->active_users);
        return NULL;
    }
    b->owner = q;
    AcquireSRWLockExclusive(&l->lock);
    for (unsigned tries = 0; tries < 8 && l->posted - l->done >= MAD_M4_MAX_PENDING; tries++) {
        int ran = 0;
        ReleaseSRWLockExclusive(&l->lock);
        mad_m4_collect_ex(d, 0, &ran);
        AcquireSRWLockExclusive(&l->lock);
        if (l->posted - l->done < MAD_M4_MAX_PENDING) break;
        if (ran) break; /* we ran a real collect pass and head is still unconfirmed */
        ReleaseSRWLockExclusive(&l->lock);
        Sleep(1);
        AcquireSRWLockExclusive(&l->lock);
    }
    if (__atomic_load_n(&l->draining, __ATOMIC_ACQUIRE) || mad_m4_stopped(d)) {
        ReleaseSRWLockExclusive(&l->lock);
        mad_m4_put(b);
        InterlockedDecrement(&l->active_users);
        return NULL;
    }
    if (l->posted - l->done >= MAD_M4_MAX_PENDING) {
        ReleaseSRWLockExclusive(&l->lock);
        mad_m4_put(b);
        mad_m4_stop(d, "completion queue exhausted");
        InterlockedDecrement(&l->active_users);
        return NULL;
    }
    b->opened = ++l->opened;
    b->next = l->active;
    l->active = b;
    ReleaseSRWLockExclusive(&l->lock);
    InterlockedDecrement(&l->active_users);
    return b;
}
static int mad_m4_unlink_locked(struct mad_m4_life *l, struct mad_m4_batch *b) {
    struct mad_m4_batch **p = &l->active;
    while (*p && *p != b) p = &(*p)->next;
    if (!*p) return 0;
    *p = b->next;
    b->next = NULL;
    return 1;
}
static void mad_m4_abandon(struct mad_m4_batch **slot) {
    struct mad_m4_batch *b = *slot;
    if (!b) return;
    struct mad_m4_life *l = __atomic_load_n(&b->device->m4life, __ATOMIC_ACQUIRE);
    if (!l) { *slot = NULL; return; }
    InterlockedIncrement(&l->active_users);
    AcquireSRWLockExclusive(&l->lock);
    if (!mad_m4_unlink_locked(l, b)) {
        ReleaseSRWLockExclusive(&l->lock);
        mad_m4_stop(b->device, "unknown recording");
        InterlockedDecrement(&l->active_users);
        return;
    }
    *slot = NULL;
    b->owner = NULL;
    b->opened = l->opened;
    b->next = l->old;
    l->old = b;
    ReleaseSRWLockExclusive(&l->lock);
    InterlockedDecrement(&l->active_users);
}

/* Check the owner and buffer before issuing a real commit. publish() is
 * called inside fence_lock after commit and cannot allocate or wait. */
static int mad_m4_owned(struct mad_queue *q, struct mad_m4_batch *b, obj_handle_t cb) {
    return b && b->owner == q && b->device == q->device && b->cb == cb;
}
static int mad_m4_publish(struct mad_queue *q, struct mad_m4_batch **slot, obj_handle_t cb, UINT64 serial) {
    struct mad_m4_batch *b = *slot;
    struct mad_m4_life *l = __atomic_load_n(&q->device->m4life, __ATOMIC_ACQUIRE);
    if (!l || !mad_m4_owned(q, b, cb) || !serial) return 0;
    InterlockedIncrement(&l->active_users);
    AcquireSRWLockExclusive(&l->lock);
    if (!mad_m4_unlink_locked(l, b)) {
        ReleaseSRWLockExclusive(&l->lock);
        InterlockedDecrement(&l->active_users);
        return 0;
    }
    *slot = NULL;
    b->owner = NULL;
    b->serial = serial;
    b->after = ++l->posted;
    if (!cb) InterlockedIncrement(&l->receipts);
    if (l->tail) l->tail->next = b;
    else l->head = b;
    l->tail = b;
    ReleaseSRWLockExclusive(&l->lock);
    InterlockedDecrement(&l->active_users);
    return 1;
}

static int mad_m4_confirm(struct mad_device *d, struct mad_m4_batch *b) {
    if (b->cb) {
        enum WMTCommandBufferStatus st = MTLCommandBuffer_status(b->cb);
        if (st == WMTCommandBufferStatusError) {
            mad_mtl4_trip_fault(d, -21, b->serial, "m3-retire");
            return 1;
        }
        return st == WMTCommandBufferStatusCompleted;
    }
    struct mad_mtl4_feedback_req fq;
    if (!mad_mtl4_query_feedback(d, &fq, b->serial) || !fq.lookup_found) return 0;
    if (fq.faulted || fq.lookup_error_code)
        mad_mtl4_trip_fault(d, fq.lookup_error_code ? fq.lookup_error_code : fq.last_error_code,
                            b->serial, "m4-retire");
    return 1;
}

/* One collector, many producers. No Metal/Unix calls with the list lock
 * held. A published head remains valid until this collector removes it. */
static int mad_m4_collect_ex(struct mad_device *d, int shutdown, int *did_run) {
    struct mad_m4_life *l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    struct mad_m4_batch *b, *ready = NULL, **p;
    int empty;
    if (did_run) *did_run = 0;
    if (!l) return 1;
    if (!shutdown) {
        InterlockedIncrement(&l->active_users);
        if (__atomic_load_n(&l->draining, __ATOMIC_ACQUIRE)) {
            InterlockedDecrement(&l->active_users);
            return 0;
        }
    }
    if (InterlockedCompareExchange(&l->collecting, 1, 0)) {
        if (!shutdown) InterlockedDecrement(&l->active_users);
        return 0;
    }
    if (did_run) *did_run = 1;
    for (unsigned k = 0; k < (shutdown ? MAD_M4_MAX_PENDING * 2u : 64u); k++) {
        AcquireSRWLockExclusive(&l->lock);
        b = l->head;
        ReleaseSRWLockExclusive(&l->lock);
        if (!b || !mad_m4_confirm(d,b)) break;
        if (b->cb) { (NSObject_release)(b->cb); b->cb = 0; }
        else InterlockedDecrement(&l->receipts);
        AcquireSRWLockExclusive(&l->lock);
        l->head = b->next;
        if (!l->head) l->tail = NULL;
        l->done = b->after;
        b->next = l->grace;
        l->grace = b;
        ReleaseSRWLockExclusive(&l->lock);
    }
    AcquireSRWLockExclusive(&l->lock);
    empty = !l->head && !l->active;
    if (l->old) {
        UINT64 oldest = l->opened + 1;
        for (b=l->active; b; b=b->next) if (b->opened < oldest) oldest = b->opened;
        for (p=&l->old; (b=*p); ) {
            if (b->opened >= oldest) { p=&b->next; continue; }
            *p = b->next;
            b->after = l->posted;
            b->next = l->grace;
            l->grace = b;
        }
    }
    for (p=&l->grace; (b=*p); ) {
        if (!(shutdown && empty) && (b->after > l->done || l->done-b->after < 2)) {
            p=&b->next;
            continue;
        }
        *p = b->next;
        b->next = ready;
        ready = b;
    }
    ReleaseSRWLockExclusive(&l->lock);
    /* Release views before removing their backing allocations. Bypass
     * mad_es_release: polling may run while another list is recording. */
    for (unsigned pass=0; pass<2; pass++)
        for (b=ready; b; b=b->next)
            for (struct mad_m4_batch *page=b; page; page=page->more)
                for (unsigned i=0; i<page->n; i++) {
                    if (!!page->unres[i] != pass) continue;
                    if (pass) mad_unresident(d, page->obj[i]);
                    (NSObject_release)(page->obj[i]);
                }
    while (ready) {
        b = ready;
        ready = b->next;
        while (b) {
            struct mad_m4_batch *next = b->more;
            mad_m4_put(b);
            b = next;
        }
    }
    if (shutdown && empty) {
        AcquireSRWLockExclusive(&l->lock);
        empty = !l->head && !l->active && !l->old && !l->grace;
        ReleaseSRWLockExclusive(&l->lock);
    }
    InterlockedExchange(&l->collecting, 0);
    if (!shutdown) InterlockedDecrement(&l->active_users);
    return empty;
}
static int mad_m4_collect(struct mad_device *d, int shutdown) {
    return mad_m4_collect_ex(d, shutdown, NULL);
}
/* Final device owner only (called from device_Release after d->refs == 0 and
 * background fence/retire workers have been joined, so no new caller may race
 * d->m4life loads against free(l)). A deadline never constitutes completion. */
static int mad_m4_drain(struct mad_device *d, DWORD budget_ms) {
    struct mad_m4_life *l = __atomic_load_n(&d->m4life, __ATOMIC_ACQUIRE);
    if (!l) return 1;
    InterlockedExchange(&l->draining, 1);
    DWORD t0 = mad_tick_ms();
    for (;;) {
        int ok = mad_m4_collect(d, 1);
        if (ok && __atomic_load_n(&l->active_users, __ATOMIC_ACQUIRE) == 0 &&
            __atomic_load_n(&l->collecting, __ATOMIC_ACQUIRE) == 0) {
            int still_empty;
            AcquireSRWLockExclusive(&l->lock);
            still_empty = !l->head && !l->active && !l->old && !l->grace;
            ReleaseSRWLockExclusive(&l->lock);
            if (still_empty) break;
        }
        if ((DWORD)(mad_tick_ms() - t0) >= budget_ms) {
            mad_m4_stop(d, "missing completion on teardown, retaining device");
            return 0;
        }
        Sleep(1);
    }
    d3d12_log("[mtl4-lifetime] posted=%llu confirmed=%llu retries=%ld recovered=%ld discarded=%ld emergency=%ld\n",
              (unsigned long long)l->posted, (unsigned long long)l->done,
              (long)__atomic_load_n(&l->retries, __ATOMIC_ACQUIRE),
              (long)__atomic_load_n(&l->recovered, __ATOMIC_ACQUIRE),
              (long)__atomic_load_n(&l->discarded, __ATOMIC_ACQUIRE),
              (long)__atomic_load_n(&l->emergency, __ATOMIC_ACQUIRE));
    __atomic_store_n(&d->m4life, NULL, __ATOMIC_RELEASE);
    while (l->cache) {
        struct mad_m4_batch *b = l->cache;
        l->cache = b->next;
        free(b);
    }
    free(l);
    return 1;
}
#endif
