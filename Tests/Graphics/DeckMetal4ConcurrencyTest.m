// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifdef DECK_MTL4_UNIX_TABLE_INC
#define WINEMETAL_API
#include "winemetal_thunks.h"
#define DECK_MTL4_ENABLE_WMT_TRANSLATOR 1
#endif

#import "DeckMetal4Backend.h"

#ifdef DECK_MTL4_UNIX_TABLE_INC
static os_unfair_lock g_wmt_resset_lock = OS_UNFAIR_LOCK_INIT;
static inline int wmtr_enabled(void) { return 0; }
static inline int madeira_cfg_get(const char *k, char *buf, size_t n) { (void)k; (void)buf; (void)n; return 0; }
static inline void *deck_arch_global(void) { return NULL; }
static inline void deck_arch_maybe_async_warmup(void *a, id<MTLDevice> d) { (void)a; (void)d; }
#include DECK_MTL4_UNIX_TABLE_INC
#else
/* Standalone mirror of winemetal_unix.c handle-table lifetime protocol */
#define DECK_MTL4_MAX_QUEUES 32u
struct madeira_ctl_args { uint32_t op; uint32_t ret; uint64_t ptr; uint64_t len; };
static pthread_mutex_t g_deck_mtl4_tbl_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  g_deck_mtl4_tbl_cond = PTHREAD_COND_INITIALIZER;
static struct {
    DeckMTL4Queue *q;
    uint32_t gen;
    uint32_t inflight;
    uint32_t destroying;
} g_deck_mtl4_queues[DECK_MTL4_MAX_QUEUES];
static uint32_t g_deck_mtl4_next_gen = 1u;
static DeckMTL4Stats g_deck_mtl4_retired_stats;
static DeckMTL4FeedbackQuery g_deck_mtl4_retired_fb;

static inline uint64_t deck_mtl4_encode_qhandle(uint32_t idx, uint32_t gen) {
    return ((uint64_t)gen << 8) | (uint64_t)(idx + 1u);
}
static DeckMTL4Queue *deck_mtl4_acquire_qhandle(uint64_t h, uint32_t *out_idx) {
    uint32_t idx = (uint32_t)(h & 0xffu);
    uint32_t gen = (uint32_t)(h >> 8);
    DeckMTL4Queue *q = NULL;
    if (!idx || idx > DECK_MTL4_MAX_QUEUES || !gen) return NULL;
    pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
    if (g_deck_mtl4_queues[idx - 1u].gen == gen &&
        g_deck_mtl4_queues[idx - 1u].q &&
        !g_deck_mtl4_queues[idx - 1u].destroying) {
        q = g_deck_mtl4_queues[idx - 1u].q;
        g_deck_mtl4_queues[idx - 1u].inflight++;
        if (out_idx) *out_idx = idx - 1u;
    }
    pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
    return q;
}
static void deck_mtl4_release_qhandle(uint32_t idx) {
    pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
    if (idx < DECK_MTL4_MAX_QUEUES && g_deck_mtl4_queues[idx].inflight > 0) {
        g_deck_mtl4_queues[idx].inflight--;
        if (g_deck_mtl4_queues[idx].inflight == 0 && g_deck_mtl4_queues[idx].destroying)
            pthread_cond_broadcast(&g_deck_mtl4_tbl_cond);
    }
    pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
}
static uint32_t deck_mtl4_snapshot_active_queues(DeckMTL4Queue **out_qs, uint32_t *out_idxs) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < DECK_MTL4_MAX_QUEUES; i++) {
        if (g_deck_mtl4_queues[i].q && !g_deck_mtl4_queues[i].destroying) {
            g_deck_mtl4_queues[i].inflight++;
            out_qs[n] = g_deck_mtl4_queues[i].q;
            out_idxs[n] = i;
            n++;
        }
    }
    return n;
}
static void deck_mtl4_release_snapshot_queues(const uint32_t *idxs, uint32_t n) {
    if (!n) return;
    int wake = 0;
    pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
    for (uint32_t k = 0; k < n; k++) {
        uint32_t idx = idxs[k];
        if (idx < DECK_MTL4_MAX_QUEUES && g_deck_mtl4_queues[idx].inflight > 0) {
            g_deck_mtl4_queues[idx].inflight--;
            if (g_deck_mtl4_queues[idx].inflight == 0 && g_deck_mtl4_queues[idx].destroying)
                wake = 1;
        }
    }
    if (wake) pthread_cond_broadcast(&g_deck_mtl4_tbl_cond);
    pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
}
static void deck_mtl4_stats_accum(DeckMTL4Stats *dst, const DeckMTL4Stats *src) {
    dst->batches_submitted += src->batches_submitted;
    dst->batches_fallback  += src->batches_fallback;
    dst->copy_ops          += src->copy_ops;
}
static uint32_t madeira_mtl4_ctl(struct madeira_ctl_args *a) {
    if (!a) return 0;
    switch (a->op) {
    case DECK_MTL4_CTL_QUEUE_CREATE: {
        DeckMTL4QueueCreateReq *req = (DeckMTL4QueueCreateReq *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req) || !req->device_handle) return 0;
        req->out_queue_handle = 0;
        DeckMTL4Queue *q = deck_mtl4_queue_create(DECK_MTL4_HANDLE_OBJ(req->device_handle), nil,
                                                  req->allocator_count, req->scratch_bytes);
        if (!q) return 0;
        uint64_t handle = 0;
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        for (uint32_t i = 0; i < DECK_MTL4_MAX_QUEUES; i++) {
            if (!g_deck_mtl4_queues[i].q && !g_deck_mtl4_queues[i].destroying) {
                uint32_t gen = g_deck_mtl4_next_gen++;
                if (!gen) gen = g_deck_mtl4_next_gen++;
                g_deck_mtl4_queues[i].q = q;
                g_deck_mtl4_queues[i].gen = gen;
                g_deck_mtl4_queues[i].inflight = 0;
                g_deck_mtl4_queues[i].destroying = 0;
                handle = deck_mtl4_encode_qhandle(i, gen);
                break;
            }
        }
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        if (!handle) { deck_mtl4_queue_destroy(q); return 0; }
        req->out_queue_handle = handle;
        return 1;
    }
    case DECK_MTL4_CTL_QUEUE_DESTROY: {
        uint64_t h = a->ptr;
        uint32_t idx = (uint32_t)(h & 0xffu);
        uint32_t gen = (uint32_t)(h >> 8);
        DeckMTL4Queue *q = NULL;
        if (!idx || idx > DECK_MTL4_MAX_QUEUES || !gen) return 0;
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        if (g_deck_mtl4_queues[idx - 1u].gen == gen &&
            g_deck_mtl4_queues[idx - 1u].q &&
            !g_deck_mtl4_queues[idx - 1u].destroying) {
            g_deck_mtl4_queues[idx - 1u].destroying = 1u;
            while (g_deck_mtl4_queues[idx - 1u].inflight > 0)
                pthread_cond_wait(&g_deck_mtl4_tbl_cond, &g_deck_mtl4_tbl_lock);
            q = g_deck_mtl4_queues[idx - 1u].q;
            g_deck_mtl4_queues[idx - 1u].q = NULL;
            g_deck_mtl4_queues[idx - 1u].gen = 0;
            g_deck_mtl4_queues[idx - 1u].destroying = 0;
        }
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        if (!q) return 0;
        int drained = deck_mtl4_queue_drain_feedback(q, 10000u, 2000u);
        DeckMTL4Stats st; memset(&st, 0, sizeof(st));
        DeckMTL4FeedbackQuery fb; memset(&fb, 0, sizeof(fb));
        deck_mtl4_queue_get_stats(q, &st);
        deck_mtl4_queue_get_feedback(q, &fb);
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        deck_mtl4_stats_accum(&g_deck_mtl4_retired_stats, &st);
        g_deck_mtl4_retired_fb.batches_completed += fb.batches_completed;
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        deck_mtl4_queue_destroy_ex(q, !drained);
        return 1;
    }
    case DECK_MTL4_CTL_EXECUTE_BATCH: {
        DeckMTL4BatchReq *req = (DeckMTL4BatchReq *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req)) return 0;
        uint32_t qidx = 0;
        DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(req->queue_handle, &qidx);
        if (!q) { req->out_fallback_reason = DECK_MTL4_FB_UNAVAILABLE; return 0; }
        uint32_t rc = deck_mtl4_execute_batch(q, req) ? 1u : 0u;
        deck_mtl4_release_qhandle(qidx);
        return rc;
    }
    case DECK_MTL4_CTL_WAIT_IDLE: {
        DeckMTL4WaitReq *req = (DeckMTL4WaitReq *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req)) return 0;
        uint32_t qidx = 0;
        DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(req->queue_handle, &qidx);
        if (!q) return 0;
        uint32_t rc = deck_mtl4_queue_wait_serial(q, req->serial, req->timeout_ms) ? 1u : 0u;
        deck_mtl4_release_qhandle(qidx);
        return rc;
    }
    case DECK_MTL4_CTL_GET_STATS: {
        DeckMTL4StatsReq *req = (DeckMTL4StatsReq *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req) || !req->out_stats_ptr || req->out_stats_size < sizeof(DeckMTL4Stats)) return 0;
        DeckMTL4Stats *out = (DeckMTL4Stats *)(uintptr_t)req->out_stats_ptr;
        memset(out, 0, sizeof(*out));
        if (req->queue_handle) {
            uint32_t qidx = 0;
            DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(req->queue_handle, &qidx);
            if (!q) return 0;
            deck_mtl4_queue_get_stats(q, out);
            deck_mtl4_release_qhandle(qidx);
            return 1;
        }
        DeckMTL4Queue *qs[DECK_MTL4_MAX_QUEUES];
        uint32_t idxs[DECK_MTL4_MAX_QUEUES];
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        *out = g_deck_mtl4_retired_stats;
        uint32_t n = deck_mtl4_snapshot_active_queues(qs, idxs);
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        for (uint32_t i = 0; i < n; i++) {
            DeckMTL4Stats st; memset(&st, 0, sizeof(st));
            deck_mtl4_queue_get_stats(qs[i], &st);
            deck_mtl4_stats_accum(out, &st);
        }
        deck_mtl4_release_snapshot_queues(idxs, n);
        return 1;
    }
    case DECK_MTL4_CTL_COMMIT_PREPARED: {
        DeckMTL4CommitPreparedReq *req = (DeckMTL4CommitPreparedReq *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req)) return 0;
        req->flags &= ~DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
        uint32_t qidx = 0;
        DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(req->queue_handle, &qidx);
        if (!q) return 0;
        uint32_t rc = deck_mtl4_commit_prepared_ex(q, req) ? 1u : 0u;
        deck_mtl4_release_qhandle(qidx);
        return rc;
    }
    case DECK_MTL4_CTL_GET_FEEDBACK: {
        DeckMTL4FeedbackQuery *req = (DeckMTL4FeedbackQuery *)(uintptr_t)a->ptr;
        if (!req || a->len < sizeof(*req)) return 0;
        uint64_t qh = req->queue_handle;
        memset(req, 0, sizeof(*req));
        req->queue_handle = qh;
        if (qh) {
            uint32_t qidx = 0;
            DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(qh, &qidx);
            if (!q) return 0;
            deck_mtl4_queue_get_feedback(q, req);
            deck_mtl4_release_qhandle(qidx);
            return 1;
        }
        DeckMTL4Queue *qs[DECK_MTL4_MAX_QUEUES];
        uint32_t idxs[DECK_MTL4_MAX_QUEUES];
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        req->batches_completed = g_deck_mtl4_retired_fb.batches_completed;
        uint32_t n = deck_mtl4_snapshot_active_queues(qs, idxs);
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        for (uint32_t i = 0; i < n; i++)
            deck_mtl4_queue_get_feedback(qs[i], req);
        deck_mtl4_release_snapshot_queues(idxs, n);
        return 1;
    }
    case DECK_MTL4_CTL_RESET_STATS: {
        uint64_t h = a->ptr;
        if (h) {
            uint32_t qidx = 0;
            DeckMTL4Queue *q = deck_mtl4_acquire_qhandle(h, &qidx);
            if (!q) return 0;
            deck_mtl4_queue_reset_stats(q);
            deck_mtl4_release_qhandle(qidx);
            return 1;
        }
        DeckMTL4Queue *qs[DECK_MTL4_MAX_QUEUES];
        uint32_t idxs[DECK_MTL4_MAX_QUEUES];
        pthread_mutex_lock(&g_deck_mtl4_tbl_lock);
        memset(&g_deck_mtl4_retired_stats, 0, sizeof(g_deck_mtl4_retired_stats));
        memset(&g_deck_mtl4_retired_fb, 0, sizeof(g_deck_mtl4_retired_fb));
        uint32_t n = deck_mtl4_snapshot_active_queues(qs, idxs);
        pthread_mutex_unlock(&g_deck_mtl4_tbl_lock);
        for (uint32_t i = 0; i < n; i++)
            deck_mtl4_queue_reset_stats(qs[i]);
        deck_mtl4_release_snapshot_queues(idxs, n);
        return 1;
    }
    default:
        return 0;
    }
}
#endif

/* ---- Test 1: Handle-table concurrent ops vs concurrent QUEUE_DESTROY (BUG-B1) ---- */
typedef struct {
    _Atomic uint64_t qh;
    _Atomic int stop;
    _Atomic uint64_t ops_ok;
    _Atomic uint64_t ops_rejected;
    uint64_t buf_handle;
    uint64_t sig_ev_handle;
    _Atomic uint64_t sig_val;
} HandleHammerShared;

typedef struct {
    HandleHammerShared *shared;
    int worker_id;
} HandleHammerArg;

static void *handle_hammer_worker(void *arg) {
    HandleHammerArg *wa = (HandleHammerArg *)arg;
    HandleHammerShared *ctx = wa->shared;
    int wid = wa->worker_id;
    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = ctx->buf_handle, .length = 256, .value = (uint8_t)(0x20 + wid),
    };
    uint32_t iter = 0;
    while (!atomic_load_explicit(&ctx->stop, memory_order_acquire)) {
        uint64_t h = atomic_load_explicit(&ctx->qh, memory_order_acquire);
        if (!h) { usleep(50); continue; }
        uint32_t rc = 0;
        switch ((iter + (uint32_t)wid) % 6u) {
        case 0: {
            DeckMTL4BatchReq br = {
                .queue_handle = h,
                .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            };
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_EXECUTE_BATCH, .ptr = (uintptr_t)&br, .len = sizeof(br)};
            rc = madeira_mtl4_ctl(&a);
            break;
        }
        case 1: {
            DeckMTL4WaitReq wr = {.queue_handle = h, .serial = 0, .timeout_ms = 2000};
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_WAIT_IDLE, .ptr = (uintptr_t)&wr, .len = sizeof(wr)};
            rc = madeira_mtl4_ctl(&a);
            break;
        }
        case 2: {
            DeckMTL4Stats st = {0};
            DeckMTL4StatsReq sr = {.queue_handle = (iter & 1u) ? h : 0, .out_stats_ptr = (uintptr_t)&st, .out_stats_size = sizeof(st)};
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_GET_STATS, .ptr = (uintptr_t)&sr, .len = sizeof(sr)};
            rc = madeira_mtl4_ctl(&a);
            break;
        }
        case 3: {
            DeckMTL4FeedbackQuery fq = {.queue_handle = (iter & 1u) ? h : 0};
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_GET_FEEDBACK, .ptr = (uintptr_t)&fq, .len = sizeof(fq)};
            rc = madeira_mtl4_ctl(&a);
            break;
        }
        case 4: {
            uint64_t sv = atomic_fetch_add_explicit(&ctx->sig_val, 1ull, memory_order_relaxed) + 1ull;
            DeckMTL4CommitPreparedReq cr = {
                .queue_handle = h,
                .flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY | DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT,
                .signal_event_handle = ctx->sig_ev_handle,
                .signal_value = sv,
            };
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_COMMIT_PREPARED, .ptr = (uintptr_t)&cr, .len = sizeof(cr)};
            rc = madeira_mtl4_ctl(&a);
            assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
            break;
        }
        default: {
            /* Also exercise global RESET_STATS(0) concurrently with QUEUE_DESTROY */
            struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_RESET_STATS, .ptr = (iter & 1u) ? h : 0, .len = 0};
            rc = madeira_mtl4_ctl(&a);
            break;
        }
        }
        if (rc) atomic_fetch_add_explicit(&ctx->ops_ok, 1ull, memory_order_relaxed);
        else atomic_fetch_add_explicit(&ctx->ops_rejected, 1ull, memory_order_relaxed);
        iter++;
    }
    return NULL;
}

typedef struct {
    uint64_t qh;
    _Atomic uint32_t wins;
} DestroyRaceCtx;

static void *destroy_racer(void *arg) {
    DestroyRaceCtx *d = (DestroyRaceCtx *)arg;
    struct madeira_ctl_args a = {.op = DECK_MTL4_CTL_QUEUE_DESTROY, .ptr = d->qh, .len = 0};
    if (madeira_mtl4_ctl(&a))
        atomic_fetch_add_explicit(&d->wins, 1u, memory_order_relaxed);
    return NULL;
}

static void test1_handle_table_concurrent_destroy(id<MTLDevice> dev) {
    printf("[Conc 1] Handle-table concurrent ops vs racing QUEUE_DESTROY (BUG-B1)...\n");
    id<MTLBuffer> buf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> sigEv = [dev newSharedEvent];
    assert(buf && sigEv);

    struct madeira_ctl_args rst = {.op = DECK_MTL4_CTL_RESET_STATS, .ptr = 0, .len = 0};
    assert(madeira_mtl4_ctl(&rst) == 1);

    enum { NWORKERS = 6, CYCLES = 24 };
    HandleHammerShared shared = {0};
    shared.buf_handle = DECK_MTL4_OBJ_HANDLE(buf);
    shared.sig_ev_handle = DECK_MTL4_OBJ_HANDLE(sigEv);
    HandleHammerArg wargs[NWORKERS];
    pthread_t th[NWORKERS];
    for (int i = 0; i < NWORKERS; i++) {
        wargs[i].shared = &shared;
        wargs[i].worker_id = i;
        assert(pthread_create(&th[i], NULL, handle_hammer_worker, &wargs[i]) == 0);
    }

    for (int c = 0; c < CYCLES; c++) {
        DeckMTL4QueueCreateReq qc = {.device_handle = DECK_MTL4_OBJ_HANDLE(dev), .allocator_count = 4};
        struct madeira_ctl_args ca = {.op = DECK_MTL4_CTL_QUEUE_CREATE, .ptr = (uintptr_t)&qc, .len = sizeof(qc)};
        assert(madeira_mtl4_ctl(&ca) == 1 && qc.out_queue_handle != 0);
        atomic_store_explicit(&shared.qh, qc.out_queue_handle, memory_order_release);
        usleep(4000); /* let all 6 workers actively hammer the handle */

        /* Race TWO threads calling QUEUE_DESTROY simultaneously while workers keep calling! */
        DestroyRaceCtx dr = {.qh = qc.out_queue_handle, .wins = 0};
        pthread_t d1, d2;
        assert(pthread_create(&d1, NULL, destroy_racer, &dr) == 0);
        assert(pthread_create(&d2, NULL, destroy_racer, &dr) == 0);
        pthread_join(d1, NULL);
        pthread_join(d2, NULL);
        assert(atomic_load(&dr.wins) == 1u);
        atomic_store_explicit(&shared.qh, 0, memory_order_release);
    }

    atomic_store_explicit(&shared.stop, 1, memory_order_release);
    for (int i = 0; i < NWORKERS; i++) pthread_join(th[i], NULL);

    uint64_t ok = atomic_load(&shared.ops_ok);
    uint64_t rej = atomic_load(&shared.ops_rejected);
    assert(ok > 0 && rej > 0);
    printf("  PASS (%d create/race-destroy cycles, ops_ok=%llu ops_rejected=%llu, 0 UAF/races)\n",
           CYCLES, (unsigned long long)ok, (unsigned long long)rej);

    DECK_MTL4_LOCAL_RELEASE(sigEv);
    DECK_MTL4_LOCAL_RELEASE(buf);
}

/* ---- Test 2: q->lock unlocked across acquire_slot_locked GPU wait ---- */
typedef struct {
    DeckMTL4Queue *q;
    DeckMTL4CmdFillBuffer fill;
    _Atomic int done;
    _Atomic int rc;
} SlotWaiterArg;

static void *slot_waiter_thread(void *arg) {
    SlotWaiterArg *a = (SlotWaiterArg *)arg;
    DeckMTL4BatchReq req = {
        .cmds_ptr = (uintptr_t)&a->fill, .cmds_bytes = sizeof(a->fill),
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
    };
    int rc = deck_mtl4_execute_batch(a->q, &req);
    atomic_store_explicit(&a->rc, rc, memory_order_release);
    atomic_store_explicit(&a->done, 1, memory_order_release);
    return NULL;
}

static void test2_unlock_q_lock_during_slot_wait(id<MTLDevice> dev) {
    printf("[Conc 2] q->lock unlocked across acquire_slot_locked GPU wait...\n");
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 2, 0);
    id<MTLBuffer> buf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> gate = [dev newSharedEvent];
    id<MTLSharedEvent> aux = [dev newSharedEvent];
    assert(q && buf && gate && aux);

    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = DECK_MTL4_OBJ_HANDLE(buf), .length = 256, .value = 0x5A,
    };
    /* Occupy BOTH allocator slots with GPU work blocked on gate == 1 */
    for (int i = 0; i < 2; i++) {
        DeckMTL4BatchReq r = {
            .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
            .wait_event_handle = DECK_MTL4_OBJ_HANDLE(gate), .wait_value = 1,
            .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
        };
        assert(deck_mtl4_execute_batch(q, &r) == 1);
    }

    /* Spawn waiter thread that MUST block in deck_mtl4_acquire_slot_locked */
    SlotWaiterArg wa = {.q = q, .fill = fill, .done = 0, .rc = 0};
    pthread_t th;
    assert(pthread_create(&th, NULL, slot_waiter_thread, &wa) == 0);

    /* Wait until allocator_waits == 1 (which itself proves q->lock is NOT held by waiter!) */
    uint64_t t0 = deck_mtl4_now_ns();
    DeckMTL4Stats st = {0};
    for (int i = 0; i < 500; i++) {
        deck_mtl4_queue_get_stats(q, &st);
        if (st.allocator_waits >= 1) break;
        usleep(1000);
    }
    assert(st.allocator_waits >= 1 && atomic_load(&wa.done) == 0);

    /* Measure q->lock-taking ops while waiter is STILL blocked on GPU */
    uint64_t lock_t0 = deck_mtl4_now_ns();
    deck_mtl4_queue_get_stats(q, &st);
    DeckMTL4FeedbackQuery fq = {0};
    deck_mtl4_queue_get_feedback(q, &fq);
    DeckMTL4CommitPreparedReq sig = {
        .flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(aux),
        .signal_value = 1,
    };
    assert(deck_mtl4_commit_prepared_ex(q, &sig) == 1);
    double lock_ms = (double)(deck_mtl4_now_ns() - lock_t0) / 1e6;
    assert(lock_ms < 50.0); /* Would have blocked until gate release if q->lock were held! */
    assert(atomic_load(&wa.done) == 0);

    /* Now release gate and confirm waiter finishes cleanly */
    usleep(80000);
    assert(atomic_load(&wa.done) == 0);
    gate.signaledValue = 1;
    pthread_join(th, NULL);
    assert(atomic_load(&wa.done) == 1 && atomic_load(&wa.rc) == 1);
    assert([aux waitUntilSignaledValue:1 timeoutMS:3000] && aux.signaledValue == 1);
    assert(deck_mtl4_queue_drain_feedback(q, 3000, 3000));
    deck_mtl4_queue_get_stats(q, &st);
    assert(st.batches_submitted == 3 && st.allocator_waits >= 1);
    for (int i = 0; i < 256; i++) assert(((uint8_t *)buf.contents)[i] == 0x5A);

    printf("  PASS (concurrent get_stats+get_feedback+signal_only=%.3fms while slot waiter blocked %.1fms)\n",
           lock_ms, (double)(deck_mtl4_now_ns() - t0) / 1e6);

    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(aux);
    DECK_MTL4_LOCAL_RELEASE(gate);
    DECK_MTL4_LOCAL_RELEASE(buf);
}

/* ---- Test 3: auto_res reallocation aliasing fix + Negative Control ---- */
static int old_pointer_cache_track(uint64_t *table, uint64_t key) {
    uint32_t h = (uint32_t)(((key >> 4) * 2654435761u) & 2047u);
    for (uint32_t p = 0; p < 32; p++) {
        uint32_t idx = (h + p) & 2047u;
        if (table[idx] == key) return 0; /* BUG: false hit on reused pointer */
        if (table[idx] == 0) { table[idx] = key; return 1; }
    }
    return 1;
}

static void test3_auto_res_reallocation_aliasing(id<MTLDevice> dev) {
    printf("[Conc 3] auto_res reallocation aliasing fix + negative control...\n");
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 2, 0);
    assert(q && q->internal_rset);
    id<MTLResidencySet> rset = DECK_MTL4_BORROW(q->internal_rset);

    uint64_t old_cache[2048] = {0};

    /* Part A (deterministic under ASan quarantine and normal allocators):
     * Remove an allocation from internal_rset while keeping its address; the old
     * raw-pointer cache falsely treats it as resident whereas the fixed backend
     * queries MTLResidencySet and re-adds it cleanly. */
    {
        id<MTLBuffer> buf = [dev newBufferWithLength:4096 options:MTLResourceStorageModeShared];
        assert(buf);
        memset(buf.contents, 0x11, 4096);
        uint64_t ptr = DECK_MTL4_OBJ_HANDLE(buf);
        assert(old_pointer_cache_track(old_cache, ptr) == 1);

        DeckMTL4CmdFillBuffer fill = {
            .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
            .buffer = ptr, .length = 4096, .value = 0x33,
        };
        DeckMTL4BatchReq r = {
            .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
            .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
        };
        uint64_t adds0 = q->stats.residency_auto_adds;
        assert(deck_mtl4_execute_batch(q, &r) == 1);
        assert([rset containsAllocation:buf] && q->stats.residency_auto_adds == adds0 + 1);
        assert(((uint8_t *)buf.contents)[0] == 0x33);

        [rset removeAllocation:buf];
        [rset commit];
        assert(![rset containsAllocation:buf]);
        /* Negative control: old pointer-only cache falsely reports hit (0) */
        assert(old_pointer_cache_track(old_cache, ptr) == 0);

        /* Fixed backend: MUST detect removal, re-add, commit and fill 4096B */
        uint64_t adds1 = q->stats.residency_auto_adds;
        fill.value = 0x66;
        assert(deck_mtl4_execute_batch(q, &r) == 1);
        assert([rset containsAllocation:buf] && q->stats.residency_auto_adds == adds1 + 1);
        for (int b = 0; b < 4096; b++) assert(((uint8_t *)buf.contents)[b] == 0x66);
        [rset removeAllocation:buf];
        [rset commit];
        DECK_MTL4_LOCAL_RELEASE(buf);
    }

    /* Part B (true free + heap reallocation at exact same ObjC pointer):
     * ASan intentionally quarantines freed heap blocks, so assert guaranteed
     * address reuse on non-ASan builds (normal and TSan). */
    int aliased = 0;
    uint64_t reused_ptr = 0;
    for (int attempt = 0; attempt < 64 && !aliased; attempt++) {
        uint64_t ptrA = 0;
        uint64_t adds_before = q->stats.residency_auto_adds;
        @autoreleasepool {
            id<MTLBuffer> bufA = [dev newBufferWithLength:4096 options:MTLResourceStorageModeShared];
            assert(bufA);
            memset(bufA.contents, 0x11, 4096);
            ptrA = DECK_MTL4_OBJ_HANDLE(bufA);
            old_pointer_cache_track(old_cache, ptrA);

            DeckMTL4CmdFillBuffer fillA = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fillA)},
                .buffer = ptrA, .length = 4096, .value = 0x33,
            };
            DeckMTL4BatchReq rA = {
                .cmds_ptr = (uintptr_t)&fillA, .cmds_bytes = sizeof(fillA),
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
            };
            assert(deck_mtl4_execute_batch(q, &rA) == 1);
            assert([rset containsAllocation:bufA]);
            assert(((uint8_t *)bufA.contents)[0] == 0x33);

            [rset removeAllocation:bufA];
            [rset commit];
            DECK_MTL4_LOCAL_RELEASE(bufA);
        }
        id<MTLBuffer> held[64];
        int nheld = 0;
        for (int k = 0; k < 64; k++) {
            id<MTLBuffer> bufB = [dev newBufferWithLength:4096 options:MTLResourceStorageModeShared];
            assert(bufB);
            held[nheld++] = bufB;
            uint64_t ptrB = DECK_MTL4_OBJ_HANDLE(bufB);
            if (ptrB == ptrA) {
                aliased = 1;
                reused_ptr = ptrB;
                assert(![rset containsAllocation:bufB]);
                assert(old_pointer_cache_track(old_cache, ptrB) == 0);

                memset(bufB.contents, 0x22, 4096);
                uint64_t adds_mid = q->stats.residency_auto_adds;
                assert(adds_mid >= adds_before + 1);
                DeckMTL4CmdFillBuffer fillB = {
                    .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fillB)},
                    .buffer = ptrB, .length = 4096, .value = 0x77,
                };
                DeckMTL4BatchReq rB = {
                    .cmds_ptr = (uintptr_t)&fillB, .cmds_bytes = sizeof(fillB),
                    .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
                };
                assert(deck_mtl4_execute_batch(q, &rB) == 1);
                assert([rset containsAllocation:bufB]);
                assert(q->stats.residency_auto_adds == adds_mid + 1);
                for (int b = 0; b < 4096; b++) assert(((uint8_t *)bufB.contents)[b] == 0x77);
                break;
            }
        }
        for (int k = 0; k < nheld; k++) {
            [rset removeAllocation:held[k]];
            DECK_MTL4_LOCAL_RELEASE(held[k]);
        }
        [rset commit];
    }
#if !__has_feature(address_sanitizer)
    assert(aliased == 1);
#endif
    printf("  PASS (evict+readd NC OK; heap-reuse aliased=%d ptr=0x%llx)\n",
           aliased, (unsigned long long)reused_ptr);
    deck_mtl4_queue_destroy(q);
}

/* ---- Test 4: O(1)/bidirectional op 63 feedback ring lookup + silent-stall ---- */
static void test4_ring_lookup_and_silent_stall(id<MTLDevice> dev) {
    printf("[Conc 4] O(1) FIFO feedback ring lookup, non-monotonic fallback & silent-stall...\n");
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 4, 0);
    id<MTLBuffer> buf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    id<MTLSharedEvent> stallGate = [dev newSharedEvent];
    assert(q && buf && ev && stallGate);

    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = DECK_MTL4_OBJ_HANDLE(buf), .length = 256, .value = 0x61,
    };
    /* Submit 200 monotonic serials (1001..1200) */
    for (uint64_t s = 1001; s <= 1200; s++) {
        DeckMTL4BatchReq r = {
            .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
            .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            .signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev), .signal_value = s,
        };
        assert(deck_mtl4_execute_batch(q, &r) == 1);
    }
    assert(deck_mtl4_queue_drain_feedback(q, 5000, 3000));
    assert(q->fb->ring_nonmonotonic == 0);

    /* Sequential FIFO lookup must find all 200 entries and advance ring_lookup_hint */
    for (uint64_t s = 1001; s <= 1200; s++) {
        DeckMTL4FeedbackQuery fq = {.lookup_serial = s};
        deck_mtl4_queue_get_feedback(q, &fq);
        assert(fq.lookup_found == 1 && fq.lookup_error_code == 0);
    }
    assert(q->fb->ring_lookup_hint == q->fb->ring_head);

    /* Non-monotonic duplicate serial must flip ring_nonmonotonic and return newest entry */
    DeckMTL4BatchReq dup = {
        .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(ev), .signal_value = 1050,
    };
    assert(deck_mtl4_execute_batch(q, &dup) == 1);
    assert(deck_mtl4_queue_drain_feedback(q, 5000, 3000));
    assert(q->fb->ring_nonmonotonic == 1u);
    DeckMTL4FeedbackQuery fqDup = {.lookup_serial = 1050};
    deck_mtl4_queue_get_feedback(q, &fqDup);
    assert(fqDup.lookup_found == 1 && fqDup.lookup_error_code == 0);

    /* Silent-stall helper verification (timed == 0 AND timed == 1) + live 2.1s stall batch */
    assert(deck_mtl4_is_silent_stall(0, 0, 2100.0, -1.0) == 1);
    assert(deck_mtl4_is_silent_stall(0, 1, 2100.0, 2.0) == 1);
    assert(deck_mtl4_is_silent_stall(0, 1, 2100.0, 600.0) == 0);
    assert(deck_mtl4_is_silent_stall(1, 0, 2500.0, -1.0) == 0);

    DeckMTL4BatchReq sr = {
        .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
        .wait_event_handle = DECK_MTL4_OBJ_HANDLE(stallGate), .wait_value = 1,
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
    };
    assert(deck_mtl4_execute_batch(q, &sr) == 1);
    usleep(2150000);
    stallGate.signaledValue = 1;
    assert(deck_mtl4_queue_drain_feedback(q, 5000, 3000));
    DeckMTL4FeedbackQuery fqStall = {0};
    deck_mtl4_queue_get_feedback(q, &fqStall);
    assert(fqStall.batches_silent_stalls >= 1 && !fqStall.faulted);

    printf("  PASS (200/200 FIFO O(1) hits, dup fallback OK, live 2.15s silent_stalls=%llu)\n",
           (unsigned long long)fqStall.batches_silent_stalls);

    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(stallGate);
    DECK_MTL4_LOCAL_RELEASE(ev);
    DECK_MTL4_LOCAL_RELEASE(buf);
}

/* ---- Test 5: Concurrent prepare/commit/cancel/signal_only + REJECTED_PRECOMMIT ---- */
typedef struct {
    DeckMTL4Queue *q;
    uint64_t buf_handle;
    uint64_t ev_handle;
    _Atomic uint64_t *next_sig;
    int tid;
} PrepWorkerArg;

static void *prep_stress_worker(void *arg) {
    PrepWorkerArg *a = (PrepWorkerArg *)arg;
    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = a->buf_handle, .length = 256, .value = (uint8_t)(0x40 + a->tid),
    };
    for (int i = 0; i < 32; i++) {
        DeckMTL4BatchReq r = {
            .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
            .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
        };
        uint32_t tok = 0;
        if (!deck_mtl4_execute_batch_impl(a->q, &r, &tok)) {
            /* Busy pool or faulted is legal; just retry */
            usleep(200);
            continue;
        }
        assert(tok != 0);
        DeckMTL4CommitPreparedReq cr = {.prepared_token = tok};
        if ((i & 3) == 0) {
            cr.flags = DECK_MTL4_COMMIT_FLAG_CANCEL | DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
            assert(deck_mtl4_commit_prepared_ex(a->q, &cr) == 1);
            assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
            /* Double-consume after cancel must return 0 with REJECTED_PRECOMMIT clear */
            cr.flags = DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
            assert(deck_mtl4_commit_prepared_ex(a->q, &cr) == 0);
            assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
        } else {
            uint64_t sv = atomic_fetch_add_explicit(a->next_sig, 1ull, memory_order_relaxed) + 1ull;
            cr.signal_event_handle = a->ev_handle;
            cr.signal_value = sv;
            assert(deck_mtl4_commit_prepared_ex(a->q, &cr) == 1);
            assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
            /* Also issue a SIGNAL_ONLY on the same queue concurrently */
            uint64_t sv2 = atomic_fetch_add_explicit(a->next_sig, 1ull, memory_order_relaxed) + 1ull;
            DeckMTL4CommitPreparedReq so = {
                .flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY,
                .signal_event_handle = a->ev_handle,
                .signal_value = sv2,
            };
            assert(deck_mtl4_commit_prepared_ex(a->q, &so) == 1);
            assert((so.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
        }
    }
    return NULL;
}

static void test5_concurrent_prepare_commit_and_precommit_flag(id<MTLDevice> dev) {
    printf("[Conc 5] 4-thread concurrent prepare/commit/cancel/signal_only + REJECTED_PRECOMMIT...\n");
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 8, 0);
    id<MTLBuffer> buf = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLSharedEvent> ev = [dev newSharedEvent];
    assert(q && buf && ev);

    _Atomic uint64_t next_sig = 0;
    enum { NTH = 4 };
    PrepWorkerArg args[NTH];
    pthread_t th[NTH];
    for (int i = 0; i < NTH; i++) {
        args[i].q = q;
        args[i].buf_handle = DECK_MTL4_OBJ_HANDLE(buf);
        args[i].ev_handle = DECK_MTL4_OBJ_HANDLE(ev);
        args[i].next_sig = &next_sig;
        args[i].tid = i;
        assert(pthread_create(&th[i], NULL, prep_stress_worker, &args[i]) == 0);
    }
    for (int i = 0; i < NTH; i++) pthread_join(th[i], NULL);
    assert(deck_mtl4_queue_drain_feedback(q, 5000, 3000));

    /* Verify REJECTED_PRECOMMIT exact semantics on faulted queue */
    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = DECK_MTL4_OBJ_HANDLE(buf), .length = 256, .value = 0x99,
    };
    DeckMTL4BatchReq r = {.cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill), .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY};
    uint32_t tok = 0;
    assert(deck_mtl4_execute_batch_impl(q, &r, &tok) == 1 && tok != 0);
    deck_mtl4_host_fault(q->fb, DECK_MTL4_FB_QUEUE_FAULTED, 1);

    DeckMTL4CommitPreparedReq cr = {.prepared_token = tok};
    assert(deck_mtl4_commit_prepared_ex(q, &cr) == 0);
    assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) != 0);
    /* Second attempt (double-consume) must NOT set REJECTED_PRECOMMIT */
    assert(deck_mtl4_commit_prepared_ex(q, &cr) == 0);
    assert((cr.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);

    printf("  PASS (4x32 concurrent prepare/commit/cancel/signal_only + exact REJECTED_PRECOMMIT)\n");
    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(ev);
    DECK_MTL4_LOCAL_RELEASE(buf);
}

#ifdef DECK_MTL4_UNIX_TABLE_INC
/* ---- Test 6 (WMT translator mode): Empty BLIT segment between two COMPUTE dispatches ---- */
static void test6_empty_blit_wmt_barrier(id<MTLDevice> dev) {
    printf("[Conc 6] WMT COMPUTE -> empty BLIT -> COMPUTE preserves DISPATCH->DISPATCH barrier...\n");
    NSError *err = nil;
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\n"
                    @"kernel void k_add(device uint *buf [[buffer(0)]], uint id [[thread_position_in_grid]]) { buf[id] = buf[id] * 2u + 1u; }\n";
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    assert(lib && !err);
    id<MTLFunction> fn = [lib newFunctionWithName:@"k_add"];
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    assert(pso && !err);

    enum { N = 4096 };
    id<MTLBuffer> buf = [dev newBufferWithLength:N * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    assert(buf);
    uint32_t *p = (uint32_t *)buf.contents;
    for (int i = 0; i < N; i++) p[i] = (uint32_t)i;

    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 4, 0);
    assert(q);

    /* Case A: force_serial == 0, COMPUTE(flags=0) -> empty BLIT(flags=1, Nop) -> COMPUTE(flags=0)
     * Case B: force_serial == 0, COMPUTE(flags=0) -> empty BLIT(flags=0, WaitForFence) -> COMPUTE(flags=0)
     * Case C: force_serial == 1, COMPUTE(flags=0) -> empty BLIT(flags=0, Nop) -> COMPUTE(flags=0) */
    for (int tc = 0; tc < 3; tc++) {
        for (int i = 0; i < N; i++) p[i] = (uint32_t)i;
        deck_mtl4_queue_reset_stats(q);
        deck_mtl4_set_serial_dispatch(tc == 2 ? 1 : 0);

        struct wmtcmd_compute_setpso spso1 = {.type = WMTComputeCommandSetPSO, .pso = DECK_MTL4_OBJ_HANDLE(pso), .threadgroup_size = {64, 1, 1}};
        struct wmtcmd_compute_setbuffer sbuf1 = {.type = WMTComputeCommandSetBuffer, .buffer = DECK_MTL4_OBJ_HANDLE(buf), .offset = 0, .index = 0};
        struct wmtcmd_compute_dispatch dsp1 = {.type = WMTComputeCommandDispatch, .size = {N / 64, 1, 1}};
        spso1.next.ptr = &sbuf1; sbuf1.next.ptr = &dsp1; dsp1.next.ptr = NULL;

        struct wmtcmd_base empty_blit_nop = {.type = WMTBlitCommandNop};
        empty_blit_nop.next.ptr = NULL;
        struct wmtcmd_blit_fence_op empty_blit_fence = {.type = WMTBlitCommandWaitForFence};
        empty_blit_fence.next.ptr = NULL;

        struct wmtcmd_compute_setpso spso2 = {.type = WMTComputeCommandSetPSO, .pso = DECK_MTL4_OBJ_HANDLE(pso), .threadgroup_size = {64, 1, 1}};
        struct wmtcmd_compute_setbuffer sbuf2 = {.type = WMTComputeCommandSetBuffer, .buffer = DECK_MTL4_OBJ_HANDLE(buf), .offset = 0, .index = 0};
        struct wmtcmd_compute_dispatch dsp2 = {.type = WMTComputeCommandDispatch, .size = {N / 64, 1, 1}};
        spso2.next.ptr = &sbuf2; sbuf2.next.ptr = &dsp2; dsp2.next.ptr = NULL;

        DeckMTL4WmtSegment segs[3] = {
            {.kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 0, .cmd_head_ptr = (uintptr_t)&spso1},
            {.kind = DECK_MTL4_WMT_SEG_BLIT,    .flags = (tc == 0) ? 1u : 0u,
             .cmd_head_ptr = (tc == 1) ? (uintptr_t)&empty_blit_fence : (uintptr_t)&empty_blit_nop},
            {.kind = DECK_MTL4_WMT_SEG_COMPUTE, .flags = 0, .cmd_head_ptr = (uintptr_t)&spso2},
        };
        DeckMTL4WmtBatchReq wr = {
            .segments_ptr = (uintptr_t)segs, .segment_count = 3,
            .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
        };
        assert(deck_mtl4_execute_wmt_batch(q, &wr) == 1);
        DeckMTL4Stats st = {0};
        deck_mtl4_queue_get_stats(q, &st);
        /* Must coalesce into 1 compute encoder and emit exactly 1 barrier across empty BLIT */
        assert(st.compute_encoders == 1 && st.compute_dispatches == 2 && st.intra_encoder_barriers == 1);
        for (int i = 0; i < N; i++) {
            uint32_t expected = ((uint32_t)i * 2u + 1u) * 2u + 1u;
            assert(p[i] == expected);
        }
    }
    deck_mtl4_set_serial_dispatch(-1);
    printf("  PASS (3/3 cases: force_serial=0 flags=1, force_serial=0 WaitForFence, force_serial=1; 1 encoder + 1 barrier, %d/4096 exact)\n", N);

    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(buf);
    DECK_MTL4_LOCAL_RELEASE(pso);
    DECK_MTL4_LOCAL_RELEASE(fn);
    DECK_MTL4_LOCAL_RELEASE(lib);
}
#endif

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev && deck_mtl4_available(dev));
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
        test1_handle_table_concurrent_destroy(dev);
        test2_unlock_q_lock_during_slot_wait(dev);
        test3_auto_res_reallocation_aliasing(dev);
        test4_ring_lookup_and_silent_stall(dev);
        test5_concurrent_prepare_commit_and_precommit_flag(dev);
#ifdef DECK_MTL4_UNIX_TABLE_INC
        test6_empty_blit_wmt_barrier(dev);
#endif
        puts("PASS DeckMetal4ConcurrencyTest");
    }
    return 0;
}
