// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Multi-threaded pthread concurrency & stress harness for DeckM4Lifetime.h + PE control flow.
// Compiles cleanly under BOTH -fsanitize=thread (TSan) and -fsanitize=address,undefined (ASan/UBSan).
#include <assert.h>
#include <os/lock.h>
#include <pthread.h>
#include <sched.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#ifdef NDEBUG
#error Tests require assertions
#endif

typedef int32_t LONG, INT32, HRESULT;
typedef int64_t LONG64;
typedef uint16_t UINT16;
typedef uint32_t DWORD, UINT, UINT32;
typedef uint64_t UINT64, obj_handle_t;
typedef uintptr_t ULONG_PTR;
typedef uint8_t UINT8;
#define S_OK ((HRESULT)0)
#define DXGI_ERROR_DEVICE_REMOVED ((HRESULT)0x887A0005L)

/* ---- Lock-order DAG verifier ---------------------------------------------
 * Strict lock order enforced per thread:
 *   RANK_SUBMIT (1) -> RANK_FENCE / RANK_FX (2) -> RANK_LIFE (3)
 * Recursive re-entry of the exact same CRITICAL_SECTION is permitted; any
 * inversion or out-of-order nesting aborts immediately. */
enum { RANK_NONE = 0, RANK_SUBMIT = 1, RANK_FENCE = 2, RANK_FX = 2, RANK_LIFE = 3 };
typedef struct {
    pthread_mutex_t mu;
    int rank;
} CRITICAL_SECTION;
typedef struct {
    os_unfair_lock l;
    int rank;
} SRWLOCK;

struct lock_frame {
    const void *lock;
    int rank;
};
static _Thread_local struct lock_frame tl_locks[16];
static _Thread_local int tl_lock_depth;

static int tl_holds_rank(int rank) {
    for (int i = 0; i < tl_lock_depth; i++)
        if (tl_locks[i].rank == rank) return 1;
    return 0;
}
static void lock_push(const void *lock, int rank, int allow_reenter) {
    if (tl_lock_depth > 0) {
        int top_rank = tl_locks[tl_lock_depth - 1].rank;
        const void *top_lock = tl_locks[tl_lock_depth - 1].lock;
        if (allow_reenter && top_lock == lock) {
            /* Recursive re-entry on same CS. */
        } else {
            assert(rank > top_rank && "lock-order DAG violation");
        }
    }
    assert(tl_lock_depth < 16);
    tl_locks[tl_lock_depth].lock = lock;
    tl_locks[tl_lock_depth].rank = rank;
    tl_lock_depth++;
}
static void lock_pop(const void *lock) {
    assert(tl_lock_depth > 0 && tl_locks[tl_lock_depth - 1].lock == lock);
    tl_lock_depth--;
}
static void init_cs(CRITICAL_SECTION *cs, int rank) {
    pthread_mutexattr_t attr;
    assert(pthread_mutexattr_init(&attr) == 0);
    assert(pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE) == 0);
    assert(pthread_mutex_init(&cs->mu, &attr) == 0);
    pthread_mutexattr_destroy(&attr);
    cs->rank = rank;
}
static void destroy_cs(CRITICAL_SECTION *cs) {
    assert(pthread_mutex_destroy(&cs->mu) == 0);
}
static void EnterCriticalSection(CRITICAL_SECTION *cs) {
    lock_push(cs, cs->rank, 1);
    assert(pthread_mutex_lock(&cs->mu) == 0);
}
static void LeaveCriticalSection(CRITICAL_SECTION *cs) {
    assert(pthread_mutex_unlock(&cs->mu) == 0);
    lock_pop(cs);
}
static void init_srw_rank(SRWLOCK *s, int rank) {
    s->l = (os_unfair_lock)OS_UNFAIR_LOCK_INIT;
    s->rank = rank;
}
#define InitializeSRWLock(p) init_srw_rank((p), RANK_LIFE)
static void AcquireSRWLockExclusive(SRWLOCK *s) {
    lock_push(s, s->rank, 0);
    os_unfair_lock_lock(&s->l);
}
static void ReleaseSRWLockExclusive(SRWLOCK *s) {
    os_unfair_lock_unlock(&s->l);
    lock_pop(s);
}

#define InterlockedIncrement(p) __atomic_add_fetch((p), 1, __ATOMIC_SEQ_CST)
#define InterlockedDecrement(p) __atomic_sub_fetch((p), 1, __ATOMIC_SEQ_CST)
#define InterlockedIncrement64 InterlockedIncrement
#define InterlockedExchange(p, n) __atomic_exchange_n((p), (n), __ATOMIC_SEQ_CST)
#define InterlockedExchange64 InterlockedExchange
#define InterlockedExchangeAdd64(p, n) __atomic_fetch_add((p), (n), __ATOMIC_SEQ_CST)
static LONG InterlockedCompareExchange(volatile LONG *p, LONG n, LONG expected) {
    __atomic_compare_exchange_n(p, &expected, n, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    return expected;
}
static DWORD mt_tick_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (DWORD)((uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u);
}
static void mt_sleep_ms(DWORD ms) {
    struct timespec req = { (time_t)(ms / 1000u), (long)((ms % 1000u) * 1000000u) };
    nanosleep(&req, NULL);
}
#define mad_tick_ms() mt_tick_ms()
#define Sleep(ms) mt_sleep_ms(ms)

#define MAD_MTL4_MULTI_LIST_MAX 48u
#define MAD_MTL4_MULTI_SEG_MAX 256u
#define MAD_EB_ALIGN(n) (((n)+15u)&~(size_t)15u)
#define BCD_FX_TAG 0xbc170000u
enum { WMTStoreActionUnknown=99, MC_QUERY_END, MC_QUERY_RESOLVE, MC_BCD_FX, MC_DRAW, MC_DRAW_INDEXED,
       MC_DRAW_INDIRECT, MC_DRAW_INDEXED_INDIRECT, D3D12_QUERY_TYPE_TIMESTAMP };
enum WMTCommandBufferStatus { WMTCommandBufferStatusCommitted=2, WMTCommandBufferStatusCompleted=4,
                              WMTCommandBufferStatusError=5 };
struct WMTRenderPassInfo { struct { UINT64 texture; UINT store_action; } colors[8], depth, stencil; };
struct wmtcmd_base { UINT type; union { void *ptr; } next; };
#include "requests.inc"
enum WMTPixelFormat { RGBA = 1 };
struct bcd_wmt_info {
    struct {
        unsigned color_format, depth_format, motion_format, output_format;
        unsigned input_width, input_height, output_width, output_height;
        int auto_exposure, input_content_properties_enabled, requires_synchronous_initialization;
        float input_content_min_scale, input_content_max_scale;
    } base;
    unsigned output_motion, jittered, mask_format;
};
struct bcd_wmt_props {
    struct {
        unsigned input_content_width, input_content_height, reset, depth_reversed;
        float jitter_offset_x, jitter_offset_y, motion_vector_scale_x, motion_vector_scale_y, pre_exposure;
    } base;
    UINT32 cx, cy, dx, dy, mx, my, ox, oy;
    obj_handle_t mask;
    UINT32 rx, ry;
};
struct bcd_fx_cache {
    SRWLOCK lock; int has_frame;
    UINT32 history;
    obj_handle_t scaler;
    struct bcd_wmt_info descriptor;
};
struct mad_device {
    struct mad_m4_life *m4life;
    struct bcd_fx_cache bcd_fx;
    struct mad_mhret { obj_handle_t heap; UINT64 serial; void *mem; obj_handle_t obj; } *mhret;
    unsigned nmhret, mhret_cap;
    volatile LONG device_lost, mtl4_m3_open, mtl4_m3_busy, mtl4_faulted, mtl4_fault_dumped, resset_dirty;
    volatile LONG mtl4_rec_fail, mtl4_rec_ok, mtl4_batches_ok, mtl4_batches_fb, mtl4_not_ready;
    volatile LONG mtl4_sw_abort, mtl4_sw_ts, mtl4_sw_fx, mtl4_sw_gstess, mtl4_sw_other, mtl4_handoffs;
    volatile LONG mtl4_early_m3, mtl4_candidates;
    volatile LONG mtl4_precheck_rej_faulted, mtl4_precheck_rej_fb_cap, mtl4_precheck_rej_m3_open, mtl4_precheck_rej_m3_inflight;
    volatile LONG mtl4_lock_rej_fb_cap, mtl4_lock_rej_m3_open, mtl4_lock_rej_m3_inflight;
    volatile LONG mtl4_m3_replays, mtl4_prepare_ok, mtl4_prepare_fail, mtl4_prepare_cancel, mtl4_wasted_prepare;
    volatile LONG mtl4_op58_retry, mtl4_op58_retry_elided, mtl4_sw_resume_skipped_ready, mtl4_fatal_stops;
    volatile LONG mtl4_m3_gated_open, mtl4_precheck_rej_pega_cost, mtl4_pega_gpu_signals, mtl4_pega_cpu_signals;
    volatile LONG mtl4_pega_gate_fails, mtl4_rp_discard_patched, mtl4_fx_v2_segs;
    volatile LONG64 gpu_serial, gpu_serial_committed, gpu_serial_failed, mtl4_sw_wait_ns;
    volatile LONG64 mtl3_last_serial, mtl4_last_serial, mtl4_waited_mtl3, mtl3_waited_mtl4;
    CRITICAL_SECTION fence_lock, heap_lock;
    int mtl4_ready_only, mtl4_record_guard, mtl4_pega_on, mtl4_mesh_on, nvis_pending, mtl4_active;
    int mtl4_fx_last_path, mtl4_fx_has_key;
    UINT32 mtl4_pega_min_score, mtl4_fx_last_key[10], mtl4_host_features;
    UINT64 mtl_device, mtl_queue, mtl4_queue, gpu_event, resset;
};
struct mad_rp_carry { obj_handle_t renc; };
struct mad_list {
    int closed, recorded_generation, detached, is_snap, nrings;
    struct { int generation; } *alloc;
    unsigned ncmds;
    UINT16 m4_work_score;
    UINT64 ring_batch;
    const char *script;
    unsigned refs;
};
typedef struct mad_list ID3D12CommandList;
typedef struct mad_queue {
    struct mad_device *device;
    struct mad_m4_batch *m4_open_batch;
    struct mad_rp_carry *rp_carry;
    struct { int active; } *vis;
    ID3D12CommandList *const *rp_lists;
    const struct mad_list *rp_next;
    UINT rp_nlists, rp_idx;
    UINT64 last_serial, batch_serial[64], batches, open_cb, executed, rejected;
    UINT64 pending[16], pending_serial[16], open_ticket, open_cmds;
    unsigned open_lists, npending;
    int type, f6_npend, nring_parked, wbi_flush;
    CRITICAL_SECTION submit_lock;
    LONG64 open_cb_waited_mtl4;
    obj_handle_t m4_gate_event;
    UINT64 m4_gate_seq, open_cb_gate_val, m4_gate_gpu_pending;
} ID3D12CommandQueue;
struct madeira_ctl_args { UINT32 op, ret; UINT64 ptr, len; };
struct mad_eb { struct mad_mtl4_rec mtl4_rec; };
struct mad_cmd { int kind; struct { struct { int type; } query; } u; };

/* ---- Thread-safe simulated GPU & premature-free detector ----------------- */
enum { MAX_CB = 65536, GATE_EV_BASE = 180000, MAX_GATE_EV = 1024, RESOURCE = 200000, MAX_REF = 131072, GPU_Q_CAP = 16384, FB_RING = 256, NQUEUES = 4 };
static struct mad_device g_dev;
static struct mad_queue g_qs[NQUEUES];
static _Thread_local struct mad_eb tl_eb;

struct sim_cb {
    volatile LONG refs;
    volatile int committed;
    volatile int status;
    UINT64 signal;
    unsigned obj_count;
    unsigned obj_ids[8];
};
struct gpu_item {
    int is_m4;
    int is_gate_sig;
    obj_handle_t cb;
    obj_handle_t gate_ev;
    UINT64 serial;
    int error_cb;
    unsigned obj_count;
    unsigned obj_ids[8];
};
struct fb_slot { UINT64 serial; INT32 err; };

static struct sim_cb g_cb[MAX_CB];
static struct {
    os_unfair_lock gpu_lock;
    os_unfair_lock fb_lock;
    volatile LONG cb_next;
    volatile LONG ref_next;
    volatile LONG token_next;
    volatile LONG gate_ev_next;
    volatile LONG64 gpu_completed;
    volatile LONG m4_commits, m3_commits, prepares, cancels, released, unres, premature_frees, double_frees;
    volatile LONG gate_cpu_overtakes, gate_ev_released_total, gate_ev_retired_total;
    volatile LONG gpu_stop, gpu_pause, inject_m3_error, fail_pages, neg_control, neg_caught;
    volatile LONG split_mode, accept_m4, delay_us;
    struct gpu_item gpu_q[GPU_Q_CAP];
    unsigned gpu_head, gpu_tail;
    struct fb_slot fb_ring[FB_RING];
    unsigned fb_head;
    volatile LONG64 gate_signaled[MAX_GATE_EV];
    volatile LONG64 gate_gpu_queued[MAX_GATE_EV];
    volatile LONG gate_inflight[MAX_GATE_EV];
    volatile LONG gate_released[MAX_GATE_EV];
    volatile LONG obj_inflight[MAX_REF];
    volatile LONG obj_released[MAX_REF];
    volatile LONG obj_unres[MAX_REF];
} g_sim;

static _Thread_local unsigned tl_batch_objs[8];
static _Thread_local unsigned tl_batch_nobjs;

static int g_sd_state, g_desc_guard, g_fence_strict, g_gpu_sync, g_ic_frames, g_upload_guard, g_sd_gpu_syncs;
static int g_capture_on, g_mtl4_any_active = 1;
static UINT64 g_cap_bytes;

static void sim_gpu_enqueue(int is_m4, obj_handle_t cb, UINT64 serial, int err_cb) {
    os_unfair_lock_lock(&g_sim.gpu_lock);
    unsigned idx = g_sim.gpu_tail % GPU_Q_CAP;
    assert(g_sim.gpu_tail - g_sim.gpu_head < GPU_Q_CAP);
    struct gpu_item *it = &g_sim.gpu_q[idx];
    it->is_m4 = is_m4;
    it->is_gate_sig = 0;
    it->cb = cb;
    it->gate_ev = 0;
    it->serial = serial;
    it->error_cb = err_cb;
    it->obj_count = tl_batch_nobjs;
    for (unsigned i = 0; i < tl_batch_nobjs; i++) {
        it->obj_ids[i] = tl_batch_objs[i];
        InterlockedIncrement(&g_sim.obj_inflight[tl_batch_objs[i]]);
    }
    tl_batch_nobjs = 0;
    g_sim.gpu_tail++;
    os_unfair_lock_unlock(&g_sim.gpu_lock);
}
static void sim_gpu_enqueue_gate(obj_handle_t gate_ev, UINT64 val) {
    assert(gate_ev >= GATE_EV_BASE && gate_ev < GATE_EV_BASE + MAX_GATE_EV);
    unsigned gid = (unsigned)(gate_ev - GATE_EV_BASE);
    os_unfair_lock_lock(&g_sim.gpu_lock);
    unsigned idx = g_sim.gpu_tail % GPU_Q_CAP;
    assert(g_sim.gpu_tail - g_sim.gpu_head < GPU_Q_CAP);
    struct gpu_item *it = &g_sim.gpu_q[idx];
    memset(it, 0, sizeof *it);
    it->is_gate_sig = 1;
    it->gate_ev = gate_ev;
    it->serial = val;
    InterlockedIncrement(&g_sim.gate_inflight[gid]);
    {
        LONG64 cur;
        do {
            cur = __atomic_load_n(&g_sim.gate_gpu_queued[gid], __ATOMIC_ACQUIRE);
        } while ((LONG64)val > cur &&
                 !__atomic_compare_exchange_n(&g_sim.gate_gpu_queued[gid], &cur, (LONG64)val,
                                               0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST));
    }
    g_sim.gpu_tail++;
    os_unfair_lock_unlock(&g_sim.gpu_lock);
}

static void *gpu_worker_fn(void *arg) {
    (void)arg;
    while (!__atomic_load_n(&g_sim.gpu_stop, __ATOMIC_ACQUIRE)) {
        if (__atomic_load_n(&g_sim.gpu_pause, __ATOMIC_ACQUIRE)) {
            mt_sleep_ms(1);
            continue;
        }
        struct gpu_item it;
        int have = 0;
        os_unfair_lock_lock(&g_sim.gpu_lock);
        if (g_sim.gpu_head < g_sim.gpu_tail) {
            it = g_sim.gpu_q[g_sim.gpu_head % GPU_Q_CAP];
            g_sim.gpu_head++;
            have = 1;
        }
        os_unfair_lock_unlock(&g_sim.gpu_lock);
        if (!have) {
            sched_yield();
            continue;
        }
        LONG d_us = __atomic_load_n(&g_sim.delay_us, __ATOMIC_ACQUIRE);
        if (d_us > 0) usleep((useconds_t)d_us);
        if (it.is_gate_sig) {
            unsigned gid = (unsigned)(it.gate_ev - GATE_EV_BASE);
            LONG64 cur;
            do {
                cur = __atomic_load_n(&g_sim.gate_signaled[gid], __ATOMIC_ACQUIRE);
            } while ((LONG64)it.serial > cur &&
                     !__atomic_compare_exchange_n(&g_sim.gate_signaled[gid], &cur, (LONG64)it.serial,
                                                   0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST));
            InterlockedDecrement(&g_sim.gate_inflight[gid]);
            continue;
        }
        /* GPU finishes reading every object of this batch before signaling completion. */
        for (unsigned i = 0; i < it.obj_count; i++)
            InterlockedDecrement(&g_sim.obj_inflight[it.obj_ids[i]]);
        if (it.is_m4) {
            os_unfair_lock_lock(&g_sim.fb_lock);
            g_sim.fb_ring[g_sim.fb_head % FB_RING].serial = it.serial;
            g_sim.fb_ring[g_sim.fb_head % FB_RING].err = 0;
            g_sim.fb_head++;
            os_unfair_lock_unlock(&g_sim.fb_lock);
        } else {
            __atomic_store_n(&g_cb[it.cb].status,
                             it.error_cb ? WMTCommandBufferStatusError : WMTCommandBufferStatusCompleted,
                             __ATOMIC_RELEASE);
        }
        /* Advance shared event monotonically (unless M3 error CB skipped signal). */
        if (!it.error_cb) {
            LONG64 cur;
            do {
                cur = __atomic_load_n(&g_sim.gpu_completed, __ATOMIC_ACQUIRE);
            } while ((LONG64)it.serial > cur &&
                     !__atomic_compare_exchange_n(&g_sim.gpu_completed, &cur, (LONG64)it.serial,
                                                   0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST));
        }
    }
    return NULL;
}

static void NSObject_retain(obj_handle_t o) {
    if (o < MAX_CB) {
        assert(o > 0);
        InterlockedIncrement(&g_cb[o].refs);
    } else {
        assert(o >= GATE_EV_BASE);
    }
}
static void NSObject_release(obj_handle_t o) {
    assert(!tl_holds_rank(RANK_FENCE) && !tl_holds_rank(RANK_LIFE));
    if (o < MAX_CB) {
        assert(o > 0);
        LONG r = InterlockedDecrement(&g_cb[o].refs);
        assert(r >= 0);
        return;
    }
    if (o >= GATE_EV_BASE && o < GATE_EV_BASE + MAX_GATE_EV) {
        unsigned gid = (unsigned)(o - GATE_EV_BASE);
        if (__atomic_load_n(&g_sim.gate_inflight[gid], __ATOMIC_ACQUIRE) > 0) {
            InterlockedIncrement(&g_sim.premature_frees);
            assert(0 && "PREMATURE FREE of m4_gate_event while GPU signal in flight!");
        }
        LONG prev = __atomic_fetch_add(&g_sim.gate_released[gid], 1, __ATOMIC_SEQ_CST);
        if (prev != 0) {
            InterlockedIncrement(&g_sim.double_frees);
            assert(0 && "DOUBLE FREE of m4_gate_event!");
        }
        InterlockedIncrement(&g_sim.gate_ev_released_total);
        return;
    }
    assert(o > RESOURCE && o < RESOURCE + MAX_REF);
    unsigned id = (unsigned)(o - RESOURCE);
    if (__atomic_load_n(&g_sim.obj_inflight[id], __ATOMIC_ACQUIRE) > 0) {
        LONG pf = InterlockedIncrement(&g_sim.premature_frees);
        if (__atomic_load_n(&g_sim.neg_control, __ATOMIC_ACQUIRE)) {
            if (pf == 1) {
                printf("NEG_CONTROL_CAUGHT premature_free obj=%u inflight=%ld\n",
                       id, (long)__atomic_load_n(&g_sim.obj_inflight[id], __ATOMIC_ACQUIRE));
                fflush(stdout);
                __atomic_store_n(&g_sim.neg_caught, 1, __ATOMIC_RELEASE);
            }
            /* Skip the release count in neg-control so teardown doesn't trip double-free asserts. */
            return;
        }
        assert(0 && "PREMATURE FREE while GPU still reading object!");
    }
    LONG prev = __atomic_fetch_add(&g_sim.obj_released[id], 1, __ATOMIC_SEQ_CST);
    if (prev != 0) {
        InterlockedIncrement(&g_sim.double_frees);
        assert(0 && "DOUBLE FREE detected!");
    }
    assert(__atomic_load_n(&g_sim.obj_unres[id], __ATOMIC_ACQUIRE) == (LONG)(id % 2));
    InterlockedIncrement(&g_sim.released);
}
static void mad_unresident(struct mad_device *d, obj_handle_t o) {
    assert(d == &g_dev && !tl_holds_rank(RANK_FENCE) && !tl_holds_rank(RANK_LIFE));
    assert(o > RESOURCE && o < RESOURCE + MAX_REF);
    unsigned id = (unsigned)(o - RESOURCE);
    assert(id % 2 == 1);
    assert(__atomic_fetch_add(&g_sim.obj_unres[id], 1, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_sim.obj_released[id], __ATOMIC_ACQUIRE) == 0);
    InterlockedIncrement(&g_sim.unres);
}
static enum WMTCommandBufferStatus MTLCommandBuffer_status(obj_handle_t h) {
    assert(!tl_holds_rank(RANK_FENCE));
    assert(h > 0 && h < MAX_CB && __atomic_load_n(&g_cb[h].refs, __ATOMIC_ACQUIRE) > 0);
    if (__atomic_load_n(&g_sim.neg_control, __ATOMIC_ACQUIRE))
        return WMTCommandBufferStatusCompleted; /* negative control: trust fake completion early */
    return (enum WMTCommandBufferStatus)__atomic_load_n(&g_cb[h].status, __ATOMIC_ACQUIRE);
}
static obj_handle_t MTLCommandQueue_commandBuffer(obj_handle_t queue) {
    assert(queue == g_dev.mtl_queue && !tl_holds_rank(RANK_FENCE));
    LONG h = InterlockedIncrement(&g_sim.cb_next);
    assert(h > 0 && h < MAX_CB);
    __atomic_store_n(&g_cb[h].refs, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_cb[h].committed, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_cb[h].status, WMTCommandBufferStatusCommitted, __ATOMIC_RELAXED);
    g_cb[h].signal = 0;
    return (obj_handle_t)h;
}
static obj_handle_t MTLDevice_newSharedEvent(obj_handle_t d) {
    assert(d == g_dev.mtl_device && !tl_holds_rank(RANK_FENCE));
    LONG idx = __atomic_fetch_add(&g_sim.gate_ev_next, 1, __ATOMIC_SEQ_CST);
    assert(idx >= 0 && idx < MAX_GATE_EV);
    __atomic_store_n(&g_sim.gate_signaled[idx], 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_sim.gate_gpu_queued[idx], 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_sim.gate_inflight[idx], 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_sim.gate_released[idx], 0, __ATOMIC_RELEASE);
    return (obj_handle_t)(GATE_EV_BASE + idx);
}
static UINT64 mt_event_signaled(obj_handle_t ev) {
    if (ev == g_dev.gpu_event) return (UINT64)__atomic_load_n(&g_sim.gpu_completed, __ATOMIC_ACQUIRE);
    assert(ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV);
    return (UINT64)__atomic_load_n(&g_sim.gate_signaled[ev - GATE_EV_BASE], __ATOMIC_ACQUIRE);
}
static void MTLSharedEvent_signalValue(obj_handle_t ev, UINT64 val) {
    assert(ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV);
    unsigned gid = (unsigned)(ev - GATE_EV_BASE);
    LONG64 queued = __atomic_load_n(&g_sim.gate_gpu_queued[gid], __ATOMIC_ACQUIRE);
    LONG64 done = __atomic_load_n(&g_sim.gate_signaled[gid], __ATOMIC_ACQUIRE);
    if (queued > done) {
        InterlockedIncrement(&g_sim.gate_cpu_overtakes);
        assert(0 && "PEGA CPU overtake detected on m4_gate_event!");
    }
    LONG64 cur;
    do {
        cur = __atomic_load_n(&g_sim.gate_signaled[gid], __ATOMIC_ACQUIRE);
    } while ((LONG64)val > cur &&
             !__atomic_compare_exchange_n(&g_sim.gate_signaled[gid], &cur, (LONG64)val,
                                           0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST));
}
static void MTLCommandBuffer_encodeWaitForEvent(obj_handle_t h, obj_handle_t ev, UINT64 val) {
    assert(h && !tl_holds_rank(RANK_FENCE));
    assert(ev == g_dev.gpu_event || (ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV));
    (void)val;
}
static void MTLCommandBuffer_encodeSignalEvent(obj_handle_t h, obj_handle_t ev, UINT64 val) {
    assert(h && ev == g_dev.gpu_event && tl_holds_rank(RANK_FENCE));
    g_cb[h].signal = val;
}
static void MTLCommandBuffer_commit(obj_handle_t h) {
    assert(tl_holds_rank(RANK_FENCE) && h > 0 && h < MAX_CB);
    assert(__atomic_exchange_n(&g_cb[h].committed, 1, __ATOMIC_SEQ_CST) == 0);
    int err = __atomic_load_n(&g_sim.inject_m3_error, __ATOMIC_ACQUIRE) &&
              (__atomic_fetch_add(&g_sim.m3_commits, 1, __ATOMIC_RELAXED) % 5 == 0);
    if (!__atomic_load_n(&g_sim.inject_m3_error, __ATOMIC_ACQUIRE))
        InterlockedIncrement(&g_sim.m3_commits);
    sim_gpu_enqueue(0, h, g_cb[h].signal, err);
}
static obj_handle_t MTLCommandBuffer_renderCommandEncoder(obj_handle_t h, struct WMTRenderPassInfo *rp) {
    (void)rp; return h ? h + 1 : 0;
}
static obj_handle_t MTLCommandBuffer_computeCommandEncoder(obj_handle_t h, bool c) {
    (void)c; return h ? h + 1 : 0;
}
static obj_handle_t MTLCommandBuffer_blitCommandEncoder(obj_handle_t h) { return h ? h + 1 : 0; }
static void MTLRenderCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { (void)h; (void)p; }
static void MTLComputeCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { (void)h; (void)p; }
static void MTLBlitCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { (void)h; (void)p; }
static void MTLCommandEncoder_endEncoding(obj_handle_t h) { (void)h; }
static obj_handle_t MTLDevice_newTemporalScaler(obj_handle_t d, const void *desc) { (void)d; (void)desc; return 0; }
static void MTLCommandBuffer_encodeTemporalScale(obj_handle_t h, obj_handle_t s, obj_handle_t a, obj_handle_t o,
    obj_handle_t dp, obj_handle_t m, obj_handle_t ex, obj_handle_t xt, const void *pr) {
    (void)h; (void)s; (void)a; (void)o; (void)dp; (void)m; (void)ex; (void)xt; (void)pr;
}
static void MadeiraCtl(struct madeira_ctl_args *a) {
    if (a->op == 63) {
        struct mad_mtl4_feedback_req *f = (void *)(uintptr_t)a->ptr;
        assert(!tl_holds_rank(RANK_FENCE) && f->queue_handle == g_dev.mtl4_queue);
        if (f->lookup_serial) {
            if (__atomic_load_n(&g_sim.neg_control, __ATOMIC_ACQUIRE)) {
                /* Negative control: falsely report M4 feedback found before GPU finishes! */
                f->lookup_found = 1;
            } else {
                os_unfair_lock_lock(&g_sim.fb_lock);
                unsigned count = g_sim.fb_head < FB_RING ? g_sim.fb_head : FB_RING;
                unsigned start = g_sim.fb_head - count;
                for (unsigned i = start; i < g_sim.fb_head; i++) {
                    if (g_sim.fb_ring[i % FB_RING].serial == f->lookup_serial) {
                        f->lookup_found = 1;
                        f->lookup_error_code = g_sim.fb_ring[i % FB_RING].err;
                        break;
                    }
                }
                os_unfair_lock_unlock(&g_sim.fb_lock);
            }
        }
        a->ret = 1;
    } else if (a->op == 61) {
        assert(!tl_holds_rank(RANK_FENCE));
        InterlockedIncrement(&g_sim.prepares);
        if (__atomic_load_n(&g_sim.accept_m4, __ATOMIC_ACQUIRE))
            a->ret = (UINT32)InterlockedIncrement(&g_sim.token_next);
        else
            a->ret = 0;
    } else if (a->op == 58) {
        struct mad_mtl4_wmt_batch *r = (void *)(uintptr_t)a->ptr;
        assert(tl_holds_rank(RANK_FENCE));
        if (__atomic_load_n(&g_sim.accept_m4, __ATOMIC_ACQUIRE)) {
            InterlockedIncrement(&g_sim.m4_commits);
            sim_gpu_enqueue(1, 0, r->signal_value, 0);
            a->ret = 1;
        } else {
            a->ret = 0;
        }
    } else if (a->op == 62) {
        struct mad_mtl4_commit_prepared_req *r = (void *)(uintptr_t)a->ptr;
        if (r->flags & MAD_MTL4_COMMIT_FLAG_SIGNAL_ONLY) {
            assert(tl_holds_rank(RANK_FENCE));
            assert(r->queue_handle == g_dev.mtl4_queue && r->signal_value > 0);
            sim_gpu_enqueue_gate((obj_handle_t)r->signal_event_handle, r->signal_value);
            a->ret = 1;
        } else if (r->flags & MAD_MTL4_COMMIT_FLAG_CANCEL) {
            assert(!tl_holds_rank(RANK_FENCE));
            InterlockedIncrement(&g_sim.cancels);
            a->ret = 1;
        } else {
            assert(tl_holds_rank(RANK_FENCE));
            InterlockedIncrement(&g_sim.m4_commits);
            sim_gpu_enqueue(1, 0, r->signal_value, 0);
            a->ret = 1;
        }
    }
}
#define mad_mtl4_split_submit_on() (__atomic_load_n(&g_sim.split_mode, __ATOMIC_ACQUIRE))
#define mad_mtl4_now_ns_pe() 1ull
#define MTLSharedEvent_signaledValue(e) mt_event_signaled(e)
#define mad_m4_trace_push_locked(...) assert(tl_holds_rank(RANK_FENCE))
#define mad_m4_trace_dump_locked(...) assert(tl_holds_rank(RANK_FENCE))
#define mad_ring_unpark(...) abort()
#define mad_vis_retire_serial(...) ((void)0)
#define mad_vis_flush(...) assert(tl_holds_rank(RANK_FENCE))
#define mad_vis_flush_mtl4(...) assert(tl_holds_rank(RANK_FENCE))
#define mad_ticket_commit(...) abort()
#define mad_ug_gpu_copy(...) abort()
#define mad_cbmeta_put(...) ((void)0)
#define mad_queue_revive(d) assert((d)==&g_dev)
#define mad_grow(...) (abort(), 0)
#define mad_fault_info_on() 0
#define MTLResidencySet_commit(e) assert((e)==g_dev.resset)
#define f6_join(q) ((q)->f6_npend = 0)
#define mad_rolling_retire_on() 1
#define mad_eb_cur() (&tl_eb)
#define mad_eb_flush_cur(...) ((void)0)
#define mad_eb_repoint(...) abort()
#define mad_mtl4_wmt_op_ok(kind, op, mesh) ((void)(kind), (void)(op), (void)(mesh), 1)
#define mad_eb_size(...) (sizeof(struct wmtcmd_base))
static void mad_m4_replay_ts_fallback(struct mad_queue *q, struct mad_mtl4_rec *r) { (void)q; (void)r; }
static void d3d12_log(const char *fmt, ...) { (void)fmt; }
static void mad_queue_retire_pending(struct mad_queue *q, int rolling) {
    (void)rolling;
    for (unsigned i = 0; i < q->npending; i++) NSObject_release(q->pending[i]);
    q->npending = 0;
}
static void *mt_checked_malloc(size_t n);
static void *mt_checked_realloc(void *p, size_t n);
#define malloc mt_checked_malloc
#define realloc mt_checked_realloc
#include "logic.inc"
#undef malloc
#undef realloc
static void *mt_checked_malloc(size_t n) {
    if (n == sizeof(struct mad_m4_batch) && __atomic_load_n(&g_sim.fail_pages, __ATOMIC_ACQUIRE))
        return NULL;
    return malloc(n);
}
static void *mt_checked_realloc(void *p, size_t n) { return realloc(p, n); }

#define mad_mtl4_cmd_needs_mtl3_state_d(d, c, ...) ((c)->kind == 'M')
#define mad_mtl4_cmd_is_gpu_work(c) ((c)->kind != 'M')
#define mad_ring_park(...) ((void)0)
#define mad_ring_share_on() 0
#define exec_end(e) ((void)(e))
#define exec_flush_clear(...) ((void)0)
#define mad_skin_end(e) ((void)(e))
static void mt_record_op(struct mad_mtl4_rec *r, char op) {
    struct WMTRenderPassInfo rp = {0};
    rp.colors[0].texture = 1;
    unsigned kind = op == 'R' ? 0 : op == 'C' ? 1 : 2;
    obj_handle_t enc = mad_mtl4_rec_open(r, kind, kind == 1 ? 2 : 0, kind == 0 ? &rp : NULL);
    if (!enc) return;
    struct wmtcmd_base cmd = { .type = (unsigned)op };
    mad_mtl4_rec_push(r, enc, (int)kind, &cmd);
}
static void mad_exec_list(struct mad_queue *q, struct mad_list *l, obj_handle_t buffer) {
    struct mad_eb *m4_eb = &tl_eb;
    int m4_mode = buffer == MAD_MTL4_VCB_HANDLE, m4_in_mtl3 = 0;
    unsigned m4_handoffs = 0;
    struct { int npend, sk, fence_needed, f6_sync_needed, f6_list_start, f6_enc_synced; UINT64 cb, vis_prev; } e = { .cb = buffer };
    for (unsigned i = 0; i < l->ncmds; i++) {
        struct mad_cmd x = { .kind = l->script[i] }, *c = &x;
#include "handoff.inc"
        if (e.cb == MAD_MTL4_VCB_HANDLE) {
            mt_record_op(&tl_eb.mtl4_rec, (char)c->kind);
            if (!i) {
                for (unsigned k = 0; k < l->refs && tl_batch_nobjs < 8; k++) {
                    LONG id = InterlockedIncrement(&g_sim.ref_next);
                    assert(id > 0 && id < MAX_REF);
                    tl_batch_objs[tl_batch_nobjs++] = (unsigned)id;
                    if (id % 2) mad_es_release_ex(RESOURCE + (obj_handle_t)id, 1);
                    else mad_mtl4_rec_retain_def(&tl_eb.mtl4_rec, RESOURCE + (obj_handle_t)id);
                }
            }
        } else {
            if (!i && tl_batch_nobjs < 8) {
                for (unsigned k = 0; k < l->refs && tl_batch_nobjs < 8; k++) {
                    LONG id = InterlockedIncrement(&g_sim.ref_next);
                    assert(id > 0 && id < MAX_REF);
                    tl_batch_objs[tl_batch_nobjs++] = (unsigned)id;
                    if (q->m4_open_batch) mad_m4_pin(q->m4_open_batch, RESOURCE + (obj_handle_t)id, (UINT8)(id % 2));
                }
            }
        }
    }
}
#define NSAutoreleasePool_alloc_init() 0
static struct mad_eb *mad_es_begin(void) { return &tl_eb; }
#define mad_es_finish(b) assert(!(b)->mtl4_rec.recording)
#define mad_mtl4_multi_list_on() 0
#define mad_m4_rp_carry_on() 0
#define mad_rs_on() 0
#define mad_tick() 0
#define mad_rs_step(which, t) ((void)*(t))
#define mad_sync_diag_load() abort()
#define mad_prebuild_lists(...) ((void)0)
#define mad_mtl4_list_eligible(q, l) ((l) && (l)->script[0] != '3')
#define mad_mtl4_list_eligible_ex(q, l, la) ((void)(la), (l) && (l)->script[0] != '3')
#define mad_mtl4_pega_cost_ok(q, lists, start, count, multi) ((void)(q), (void)(lists), (void)(start), (void)(count), (void)(multi), 1)
#define mad_rp_close(q) assert(!(q)->rp_carry->renc)
#define mad_rp_next(...) NULL
#define mad_strict_cb_wait(...) abort()
#define mad_ticket_new() 0
#define mad_strict_drain(...) abort()
#define mad_capture_drain(...) abort()
#include "run.inc"

/* ---- Scenario Harness Helpers -------------------------------------------- */
static void mt_setup(int split, int accept_m4, int ready_only, LONG delay_us, int neg_ctrl) {
    memset(&g_dev, 0, sizeof g_dev);
    memset(g_qs, 0, sizeof g_qs);
    memset(&g_sim, 0, sizeof g_sim);
    memset(g_cb, 0, sizeof g_cb);
    g_sim.gpu_lock = (os_unfair_lock)OS_UNFAIR_LOCK_INIT;
    g_sim.fb_lock = (os_unfair_lock)OS_UNFAIR_LOCK_INIT;
    g_sim.split_mode = split;
    g_sim.accept_m4 = accept_m4;
    g_sim.delay_us = delay_us;
    g_sim.neg_control = neg_ctrl;
    init_cs(&g_dev.fence_lock, RANK_FENCE);
    init_cs(&g_dev.heap_lock, RANK_FENCE);
    init_srw_rank(&g_dev.bcd_fx.lock, RANK_FX);
    g_dev.m4life = mad_m4_life_new();
    assert(g_dev.m4life);
    g_dev.mtl_device = 1; g_dev.mtl_queue = 2; g_dev.mtl4_queue = 3; g_dev.gpu_event = 4; g_dev.resset = 5;
    g_dev.mtl4_record_guard = 1;
    g_dev.mtl4_ready_only = ready_only;
    g_dev.mtl4_active = 1;
    g_dev.gpu_serial = g_dev.gpu_serial_committed = g_sim.gpu_completed = 100;
    for (int i = 0; i < NQUEUES; i++) {
        g_qs[i].device = &g_dev;
        g_qs[i].type = i;
        init_cs(&g_qs[i].submit_lock, RANK_SUBMIT);
    }
}
static void mt_teardown(int expect_clean_drain) {
    for (int i = 0; i < NQUEUES; i++) {
        mad_queue_flush(&g_qs[i]);
        mad_queue_retire_pending(&g_qs[i], 1);
    }
    if (expect_clean_drain) {
        assert(mad_m4_drain(&g_dev, 3000));
        assert(!g_dev.m4life);
        assert(__atomic_load_n(&g_sim.premature_frees, __ATOMIC_ACQUIRE) == 0);
        assert(__atomic_load_n(&g_sim.double_frees, __ATOMIC_ACQUIRE) == 0);
        assert(__atomic_load_n(&g_sim.released, __ATOMIC_ACQUIRE) ==
               __atomic_load_n(&g_sim.ref_next, __ATOMIC_ACQUIRE));
    }
    for (int i = 0; i < NQUEUES; i++) destroy_cs(&g_qs[i].submit_lock);
    destroy_cs(&g_dev.fence_lock);
    destroy_cs(&g_dev.heap_lock);
}

struct prod_arg {
    int idx;
    int iters;
    int do_old;
    int m3_every; /* 0 = M4-only/handoffs; N > 0 = issue "3" every Nth iter (starting at N-1) */
};
static void *producer_fn(void *p) {
    struct prod_arg *a = (struct prod_arg *)p;
    struct mad_queue *q = &g_qs[a->idx];
    tl_batch_nobjs = 0;
    memset(&tl_eb, 0, sizeof tl_eb);
    for (int i = 0; i < a->iters; i++) {
        if (mad_m4_stopped(&g_dev) || __atomic_load_n(&g_sim.neg_caught, __ATOMIC_ACQUIRE)) break;
        if (!q->open_cb) tl_batch_nobjs = 0;
        const char *ops = (a->m3_every > 0 && ((i + 1) % a->m3_every == 0))
                        ? "3"
                        : ((a->m3_every > 0 && (i % 7 == 3)) ? "RBMCB" : "RCB");
        struct mad_list l = { .closed = 1, .script = ops, .ncmds = (unsigned)strlen(ops), .refs = 2 };
        struct mad_list *lp = &l;
        mad_ecl_run(q, 1, &lp);
        if ((i & 1) == 0 || ops[0] == '3' || ops[2] == 'M') mad_queue_flush(q);
        if (g_dev.mtl4_ready_only && a->m3_every > 0 && (ops[0] == '3' || ops[2] == 'M'))
            mt_sleep_ms(1);
        if (a->do_old && (i % 4 == 0)) {
            LONG id = InterlockedIncrement(&g_sim.ref_next);
            assert(id > 0 && id < MAX_REF);
            if (i % 8 == 0) mad_mtl4_defer_free(&g_dev, RESOURCE + (obj_handle_t)id, (UINT8)(id % 2));
            else mad_m4_old(&g_dev, RESOURCE + (obj_handle_t)id, (UINT8)(id % 2));
        }
        if ((i % 7) == 0) {
            LONG64 m4s = __atomic_load_n(&g_dev.mtl4_last_serial, __ATOMIC_ACQUIRE);
            if (m4s > 0) mad_mtl4_sync_publish_mtl3_atomic(&g_dev, m4s);
        }
        /* Pace bursts below MAD_M4_MAX_FEEDBACK so fast builds don't starve the async GPU thread. */
        if (!__atomic_load_n(&g_sim.gpu_pause, __ATOMIC_ACQUIRE) &&
            !__atomic_load_n(&g_sim.neg_control, __ATOMIC_ACQUIRE)) {
            struct mad_m4_life *ml = __atomic_load_n(&g_dev.m4life, __ATOMIC_ACQUIRE);
            if (ml && __atomic_load_n(&ml->receipts, __ATOMIC_ACQUIRE) >= 96) {
                mad_m4_collect(&g_dev, 0);
                sched_yield();
            }
        }
        if ((i % 32) == 31) {
            mad_m4_collect(&g_dev, 0);
            if (g_dev.mtl4_ready_only && !__atomic_load_n(&g_sim.gpu_pause, __ATOMIC_ACQUIRE)) {
                LONG64 target = __atomic_load_n(&g_dev.mtl3_last_serial, __ATOMIC_ACQUIRE);
                for (int w = 0; w < 200 && __atomic_load_n(&g_sim.gpu_completed, __ATOMIC_ACQUIRE) < target; w++)
                    sched_yield();
            }
        }
    }
    mad_queue_flush(q);
    tl_batch_nobjs = 0;
    mad_mtl4_rec_free(&tl_eb.mtl4_rec);
    return NULL;
}

static volatile LONG g_collector_stop;
static void *collector_fn(void *arg) {
    (void)arg;
    while (!__atomic_load_n(&g_collector_stop, __ATOMIC_ACQUIRE)) {
        mad_m4_collect(&g_dev, 0);
        sched_yield();
    }
    return NULL;
}

/* ---- B1: 4 Producers + Independent Collector + Old Churn + Async GPU --- */
static void test_b1_producers_collector(int neg_ctrl) {
    /* B1a: ready_only=0 -> heavy concurrent M4 (op 61/62/63) + M3 + handoffs + mad_m4_old. */
    mt_setup(1, 1, 0, neg_ctrl ? 5000 : 0, neg_ctrl);
    pthread_t gpu_t, col_t, prods[NQUEUES];
    struct prod_arg args[NQUEUES];
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct prod_arg){
            .idx = i, .iters = neg_ctrl ? 40 : 160, .do_old = 1,
            .m3_every = (i == NQUEUES - 1) ? 3 : 0
        };
        assert(pthread_create(&prods[i], NULL, producer_fn, &args[i]) == 0);
    }
    for (int i = 0; i < NQUEUES; i++) pthread_join(prods[i], NULL);
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    if (neg_ctrl) {
        __atomic_store_n(&g_sim.delay_us, 0, __ATOMIC_RELEASE);
        mt_teardown(0);
        assert(mad_m4_drain(&g_dev, 3000));
        __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
        pthread_join(gpu_t, NULL);
        return;
    }
    mt_teardown(1);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    assert(g_sim.m4_commits >= 120 && g_sim.m3_commits >= 40 && g_sim.prepares >= 120);
    printf("PASS mt_B1a_m4_heavy m4=%ld m3=%ld prepares=%ld cancels=%ld refs=%ld released=%ld premature=0\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits, (long)g_sim.prepares, (long)g_sim.cancels,
           (long)g_sim.ref_next, (long)g_sim.released);

    /* B1b: ready_only=1 -> interleaved M3 open/in-flight precheck & op 62 cancel contention. */
    mt_setup(1, 1, 1, 0, 0);
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct prod_arg){
            .idx = i, .iters = 160, .do_old = 1,
            .m3_every = (i == NQUEUES - 1) ? 16 : 0
        };
        assert(pthread_create(&prods[i], NULL, producer_fn, &args[i]) == 0);
    }
    for (int i = 0; i < NQUEUES; i++) pthread_join(prods[i], NULL);
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    if (neg_ctrl) {
        __atomic_store_n(&g_sim.delay_us, 0, __ATOMIC_RELEASE);
        mt_teardown(0);
        assert(mad_m4_drain(&g_dev, 3000));
        __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
        pthread_join(gpu_t, NULL);
        return;
    }
    mt_teardown(1);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    assert(g_sim.m4_commits >= 10 && g_sim.m3_commits >= 10);
    printf("PASS mt_B1b_ready_only m4=%ld m3=%ld prepares=%ld cancels=%ld refs=%ld released=%ld premature=0\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits, (long)g_sim.prepares, (long)g_sim.cancels,
           (long)g_sim.ref_next, (long)g_sim.released);
}

/* ---- B2: Concurrent mad_m4_stop Storm ---------------------------------- */
static void *stopper_fn(void *arg) {
    (void)arg;
    /* Wait until real M4 + M3 commits are actively in flight before tripping stop! */
    for (int k = 0; k < 500 && __atomic_load_n(&g_sim.m4_commits, __ATOMIC_ACQUIRE) < 16; k++)
        mt_sleep_ms(1);
    mad_m4_stop(&g_dev, "concurrent stress stop");
    return NULL;
}
static void test_b2_stop_storm(void) {
    mt_setup(1, 1, 0, 20, 0);
    pthread_t gpu_t, col_t, stop_t, prods[NQUEUES];
    struct prod_arg args[NQUEUES];
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct prod_arg){ .idx = i, .iters = 250, .do_old = 1, .m3_every = (i == 3) ? 1 : 0 };
        assert(pthread_create(&prods[i], NULL, producer_fn, &args[i]) == 0);
    }
    assert(pthread_create(&stop_t, NULL, stopper_fn, NULL) == 0);
    pthread_join(stop_t, NULL);
    for (int i = 0; i < NQUEUES; i++) pthread_join(prods[i], NULL);
    assert(mad_m4_stopped(&g_dev) && __atomic_load_n(&g_dev.device_lost, __ATOMIC_ACQUIRE) == 1);
    assert(__atomic_load_n(&g_dev.mtl4_fatal_stops, __ATOMIC_ACQUIRE) == 1);
    assert(g_sim.m4_commits >= 16);
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    mt_teardown(1);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    printf("PASS mt_B2_stop_storm m4=%ld m3=%ld fatal_stops=%ld refs=%ld released=%ld premature=0\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits,
           (long)g_dev.mtl4_fatal_stops, (long)g_sim.ref_next, (long)g_sim.released);
}

/* ---- B3: Concurrent Collector + Shutdown Collect + Drain & Late Callback */
static void test_b3_teardown_and_late_callback(void) {
    /* B3a: Live collector_fn (mad_m4_collect(d, 0)) genuinely races shutdown collector
     * (mad_m4_collect(d, 1)) while GPU completes final batches; then join col_t before
     * single-owner mad_m4_drain frees l (matching device_Release teardown contract). */
    mt_setup(1, 1, 0, 15, 0);
    pthread_t gpu_t, col_t, prods[NQUEUES];
    struct prod_arg args[NQUEUES];
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct prod_arg){ .idx = i, .iters = 80, .do_old = 1, .m3_every = (i == 3) ? 4 : 0 };
        assert(pthread_create(&prods[i], NULL, producer_fn, &args[i]) == 0);
    }
    for (int i = 0; i < NQUEUES; i++) pthread_join(prods[i], NULL);
    for (int i = 0; i < NQUEUES; i++) {
        mad_queue_flush(&g_qs[i]);
        mad_queue_retire_pending(&g_qs[i], 1);
    }
    assert(g_sim.m4_commits >= 50);
    /* Race mad_m4_collect(&g_dev, 1) against live col_t calling mad_m4_collect(&g_dev, 0)! */
    {
        DWORD t0 = mt_tick_ms();
        while (!mad_m4_collect(&g_dev, 1)) {
            assert((DWORD)(mt_tick_ms() - t0) < 3000u);
            sched_yield();
        }
    }
    /* Now join background collector (single-owner precondition) and finalize mad_m4_drain. */
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    assert(mad_m4_drain(&g_dev, 3000));
    assert(!g_dev.m4life && g_sim.released == g_sim.ref_next && !g_sim.premature_frees && !g_sim.double_frees);
    for (int i = 0; i < NQUEUES; i++) destroy_cs(&g_qs[i].submit_lock);
    destroy_cs(&g_dev.fence_lock);
    destroy_cs(&g_dev.heap_lock);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);

    /* B3b: GPU paused -> mad_m4_drain times out and retains device -> GPU unpauses -> second drain succeeds! */
    mt_setup(1, 1, 0, 10, 0);
    __atomic_store_n(&g_sim.gpu_pause, 1, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    struct prod_arg one = { .idx = 0, .iters = 16, .do_old = 1, .m3_every = 4 };
    assert(pthread_create(&prods[0], NULL, producer_fn, &one) == 0);
    pthread_join(prods[0], NULL);
    for (int i = 0; i < NQUEUES; i++) {
        mad_queue_flush(&g_qs[i]);
        mad_queue_retire_pending(&g_qs[i], 1);
    }
    assert(g_sim.m4_commits >= 8 && g_sim.m3_commits >= 2);
    assert(!mad_m4_drain(&g_dev, 25)); /* must NOT free unconfirmed GPU work! */
    assert(g_dev.m4life != NULL && mad_m4_stopped(&g_dev) && g_sim.released == 0 && !g_sim.premature_frees);
    /* Late GPU callback arrives -> now second drain completes cleanly. */
    __atomic_store_n(&g_sim.gpu_pause, 0, __ATOMIC_RELEASE);
    assert(mad_m4_drain(&g_dev, 3000));
    assert(!g_dev.m4life && g_sim.released == g_sim.ref_next && !g_sim.premature_frees);
    for (int i = 0; i < NQUEUES; i++) destroy_cs(&g_qs[i].submit_lock);
    destroy_cs(&g_dev.fence_lock);
    destroy_cs(&g_dev.heap_lock);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    printf("PASS mt_B3_teardown m4=%ld m3=%ld clean_drain=1 timeout_quarantine=1 late_recovery=1\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits);
}

/* ---- B4: Multi-Thread Reserve OOM + M3 Error + CPU Shared-Event Advance - */
static void test_b4_oom_and_m3_error_cpu_advance(void) {
    mt_setup(1, 1, 0, 20, 0);
    __atomic_store_n(&g_sim.fail_pages, 1, __ATOMIC_RELEASE);
    __atomic_store_n(&g_sim.inject_m3_error, 1, __ATOMIC_RELEASE);
    pthread_t gpu_t, col_t, prods[NQUEUES];
    struct prod_arg args[NQUEUES];
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct prod_arg){ .idx = i, .iters = 60, .do_old = 0, .m3_every = (i == 3) ? 1 : 0 };
        assert(pthread_create(&prods[i], NULL, producer_fn, &args[i]) == 0);
    }
    /* Concurrently advance CPU shared event far ahead of actual GPU completion (simulating ml1062 CPU signal). */
    for (int k = 0; k < 20; k++) {
        __atomic_store_n(&g_sim.gpu_completed, 999999, __ATOMIC_RELEASE);
        mt_sleep_ms(1);
    }
    for (int i = 0; i < NQUEUES; i++) pthread_join(prods[i], NULL);
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    for (int i = 0; i < NQUEUES; i++) {
        mad_queue_flush(&g_qs[i]);
        mad_queue_retire_pending(&g_qs[i], 1);
    }
    /* Drain: every confirmed object released with ZERO premature frees despite CPU-advanced event! */
    assert(mad_m4_drain(&g_dev, 3000));
    assert(!g_dev.m4life && !g_sim.premature_frees && !g_sim.double_frees);
    for (int i = 0; i < NQUEUES; i++) destroy_cs(&g_qs[i].submit_lock);
    destroy_cs(&g_dev.fence_lock);
    destroy_cs(&g_dev.heap_lock);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    printf("PASS mt_B4_oom_cpu_advance m4=%ld m3=%ld released=%ld premature=0\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits, (long)g_sim.released);
}

/* ---- B6: Concurrent PEGA + Interleaved M4 + Abandon + Gate Retirement -- */
struct pega_arg {
    int idx;
    int iters;
    int role; /* 0 = M4 producer, 1 = gated M3 opener/flusher/abandoner + gate-event rotator */
};
static volatile LONG g_pega_m3_alive, g_pega_m4_alive;
static void mt_wait_gpu_serial(LONG64 target, DWORD max_ms) {
    DWORD tw0 = mt_tick_ms();
    unsigned spins = 0;
    while (__atomic_load_n(&g_sim.gpu_completed, __ATOMIC_ACQUIRE) < target &&
           (DWORD)(mt_tick_ms() - tw0) < max_ms && !mad_m4_stopped(&g_dev)) {
        if (spins++ < 32u) sched_yield();
        else usleep(200);
    }
}
static void *pega_worker_fn(void *p) {
    struct pega_arg *a = (struct pega_arg *)p;
    struct mad_queue *q = &g_qs[a->idx];
    tl_batch_nobjs = 0;
    memset(&tl_eb, 0, sizeof tl_eb);
    for (int i = 0; i < a->iters; i++) {
        if (mad_m4_stopped(&g_dev)) break;
        if (a->role == 0) {
            if (i >= 60 && __atomic_load_n(&g_sim.m4_commits, __ATOMIC_ACQUIRE) >= 60 &&
                __atomic_load_n(&g_dev.mtl4_pega_gpu_signals, __ATOMIC_ACQUIRE) >= 20 &&
                __atomic_load_n(&g_pega_m3_alive, __ATOMIC_ACQUIRE) == 0) break;
            /* M4 producer running concurrently with open gated M3 CBs on queues 2 & 3! */
            mt_wait_gpu_serial(__atomic_load_n(&g_dev.mtl3_last_serial, __ATOMIC_ACQUIRE), 2000u);
            struct mad_list l = { .closed = 1, .script = "RCB", .ncmds = 3, .refs = 2, .m4_work_score = 160 };
            struct mad_list *lp = &l;
            mad_ecl_run(q, 1, &lp);
            if (q->open_cb) {
                mad_queue_flush(q);
                mt_wait_gpu_serial(__atomic_load_n(&g_dev.mtl3_last_serial, __ATOMIC_ACQUIRE), 2000u);
            }
            if ((i % 24) == 23) mad_m4_collect(&g_dev, 0);
            struct mad_m4_life *ml = __atomic_load_n(&g_dev.m4life, __ATOMIC_ACQUIRE);
            if (ml && __atomic_load_n(&ml->receipts, __ATOMIC_ACQUIRE) >= 96) {
                mad_m4_collect(&g_dev, 0);
                sched_yield();
            }
        } else {
            LONG64 cur_m3 = __atomic_load_n(&g_dev.mtl3_last_serial, __ATOMIC_ACQUIRE);
            LONG64 cur_done = __atomic_load_n(&g_sim.gpu_completed, __ATOMIC_ACQUIRE);
            if (cur_m3 - cur_done > 8)
                mt_wait_gpu_serial(cur_m3 - 4, 500u);
            /* Gated M3 queue: hold open_cb across concurrent M4 commits, flush, occasionally
             * abandon a transient CB without CPU-signaling gv, and rotate/retire m4_gate_event! */
            if ((i % 13) == 12) {
                /* Simulate abandoned gated CB during replay retry discard (no commit, no CPU signal). */
                EnterCriticalSection(&q->submit_lock);
                if (!q->open_cb) {
                    obj_handle_t tmp = mad_batch_cb(g_dev.mtl_queue);
                    if (tmp) {
                        UINT64 gv = 0;
                        NSObject_retain(tmp);
                        (void)mad_mtl4_sync_open_mtl3_gated(q, tmp, &gv);
                        sched_yield();
                        NSObject_release(tmp);
                        mad_mtl4_sync_close_mtl3_q(q, &gv);
                    }
                }
                LeaveCriticalSection(&q->submit_lock);
            } else {
                LONG64 m4_before = __atomic_load_n(&g_dev.mtl4_last_serial, __ATOMIC_ACQUIRE);
                struct mad_list l = { .closed = 1, .script = "3", .ncmds = 1, .refs = 2 };
                struct mad_list *lp = &l;
                mad_ecl_run(q, 1, &lp);
                /* Deterministically hold open_cb on every 4th iter until a concurrent M4 batch
                 * commits under PEGA (guarantees op 62 SIGNAL_ONLY + overtake-guard contention). */
                if ((i % 4) == 0) {
                    DWORD tw0 = mt_tick_ms();
                    unsigned spins = 0;
                    while (__atomic_load_n(&g_dev.mtl4_last_serial, __ATOMIC_ACQUIRE) == m4_before &&
                           __atomic_load_n(&g_pega_m4_alive, __ATOMIC_ACQUIRE) > 0 &&
                           (DWORD)(mt_tick_ms() - tw0) < 200u && !mad_m4_stopped(&g_dev)) {
                        if (spins++ < 32u) sched_yield();
                        else usleep(200);
                    }
                } else {
                    sched_yield();
                }
                mad_queue_flush(q);
            }
            /* Periodically simulate queue_Release retirement of q->m4_gate_event via mad_m4_old! */
            if ((i % 30) == 29) {
                EnterCriticalSection(&q->submit_lock);
                if (!q->open_cb && q->m4_gate_event) {
                    obj_handle_t old_ev = q->m4_gate_event;
                    q->m4_gate_event = 0;
                    q->m4_gate_seq = 0;
                    q->m4_gate_gpu_pending = 0;
                    LeaveCriticalSection(&q->submit_lock);
                    InterlockedIncrement(&g_sim.gate_ev_retired_total);
                    mad_m4_old(&g_dev, old_ev, 0);
                } else {
                    LeaveCriticalSection(&q->submit_lock);
                }
            }
        }
    }
    if (a->role == 0) InterlockedDecrement(&g_pega_m4_alive);
    else InterlockedDecrement(&g_pega_m3_alive);
    mad_queue_flush(q);
    EnterCriticalSection(&q->submit_lock);
    if (q->m4_gate_event) {
        obj_handle_t old_ev = q->m4_gate_event;
        q->m4_gate_event = 0;
        q->m4_gate_seq = 0;
        q->m4_gate_gpu_pending = 0;
        LeaveCriticalSection(&q->submit_lock);
        InterlockedIncrement(&g_sim.gate_ev_retired_total);
        mad_m4_old(&g_dev, old_ev, 0);
    } else {
        LeaveCriticalSection(&q->submit_lock);
    }
    tl_batch_nobjs = 0;
    mad_mtl4_rec_free(&tl_eb.mtl4_rec);
    return NULL;
}

static void test_b6_pega_concurrent_race(void) {
    /* ready_only=1 + record_guard=1 + pega_on=1 + async GPU delay to stress CPU-overtake guard! */
    mt_setup(1, 1, 1, 15, 0);
    g_dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    g_dev.mtl4_pega_on = 1;
    g_dev.mtl4_pega_min_score = 128;
    pthread_t gpu_t, col_t, workers[NQUEUES];
    struct pega_arg args[NQUEUES];
    __atomic_store_n(&g_collector_stop, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&g_pega_m3_alive, 2, __ATOMIC_RELEASE);
    __atomic_store_n(&g_pega_m4_alive, 2, __ATOMIC_RELEASE);
    assert(pthread_create(&gpu_t, NULL, gpu_worker_fn, NULL) == 0);
    assert(pthread_create(&col_t, NULL, collector_fn, NULL) == 0);
    for (int i = 0; i < NQUEUES; i++) {
        args[i] = (struct pega_arg){ .idx = i, .iters = (i < 2) ? 2000 : 120, .role = (i < 2) ? 0 : 1 };
        assert(pthread_create(&workers[i], NULL, pega_worker_fn, &args[i]) == 0);
    }
    for (int i = 0; i < NQUEUES; i++) pthread_join(workers[i], NULL);
    __atomic_store_n(&g_collector_stop, 1, __ATOMIC_RELEASE);
    pthread_join(col_t, NULL);
    mt_teardown(1);
    __atomic_store_n(&g_sim.gpu_stop, 1, __ATOMIC_RELEASE);
    pthread_join(gpu_t, NULL);
    assert(__atomic_load_n(&g_dev.mtl4_m3_gated_open, __ATOMIC_ACQUIRE) == 0);
    assert(__atomic_load_n(&g_dev.mtl4_m3_open, __ATOMIC_ACQUIRE) == 0);
    assert(__atomic_load_n(&g_sim.gate_cpu_overtakes, __ATOMIC_ACQUIRE) == 0);
    assert(__atomic_load_n(&g_sim.gate_ev_released_total, __ATOMIC_ACQUIRE) ==
           __atomic_load_n(&g_sim.gate_ev_retired_total, __ATOMIC_ACQUIRE));
    assert(g_sim.m4_commits >= 40 && g_sim.m3_commits >= 40);
    assert(__atomic_load_n(&g_dev.mtl4_pega_gpu_signals, __ATOMIC_ACQUIRE) >= 10);
    printf("PASS mt_B6_pega_race m4=%ld m3=%ld gpu_sig=%ld cpu_sig=%ld gate_retired=%ld overtakes=0 premature=0\n",
           (long)g_sim.m4_commits, (long)g_sim.m3_commits,
           (long)g_dev.mtl4_pega_gpu_signals, (long)g_dev.mtl4_pega_cpu_signals,
           (long)g_sim.gate_ev_retired_total);
}

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "--neg-control") == 0) {
        test_b1_producers_collector(1);
        if (__atomic_load_n(&g_sim.premature_frees, __ATOMIC_ACQUIRE) > 0)
            return 42;
        fprintf(stderr, "ERROR: negative control failed to catch premature free!\n");
        return 1;
    }
    test_b1_producers_collector(0);
    test_b2_stop_storm();
    test_b3_teardown_and_late_callback();
    test_b4_oom_and_m3_error_cpu_advance();
    test_b6_pega_concurrent_race();
    puts("PASS mt_stress all=5");
    return 0;
}
