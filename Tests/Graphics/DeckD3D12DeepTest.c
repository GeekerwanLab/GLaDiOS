// SPDX-License-Identifier: GPL-3.0-only
// Unit & concurrency tests for OptD3D12Deep (Wave 6 Package A).
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t  UINT8;
typedef uint32_t UINT, UINT32, ULONG;
typedef uint64_t UINT64;
typedef int32_t  LONG;
typedef int64_t  LONG64;
typedef uintptr_t obj_handle_t;
typedef pthread_mutex_t SRWLOCK;
typedef pthread_mutex_t CRITICAL_SECTION;
#define SRWLOCK_INIT PTHREAD_MUTEX_INITIALIZER
#define AcquireSRWLockExclusive(p) pthread_mutex_lock(p)
#define ReleaseSRWLockExclusive(p) pthread_mutex_unlock(p)
#define EnterCriticalSection(p)    pthread_mutex_lock(p)
#define LeaveCriticalSection(p)    pthread_mutex_unlock(p)
#define InterlockedIncrement64(p)  __atomic_add_fetch((p), 1, __ATOMIC_SEQ_CST)
#define InterlockedExchange64(p,v) __atomic_exchange_n((p), (v), __ATOMIC_SEQ_CST)
#define InterlockedIncrement(p)    __atomic_add_fetch((p), 1, __ATOMIC_SEQ_CST)

/* ---------------- 1. ABI & Contract checks ---------------- */
enum {
    MAD_MTL4_CTL_ENCODE_WMT_BATCH  = 58,
    MAD_MTL4_CTL_PREPARE_WMT_BATCH = 61u,
    MAD_MTL4_CTL_COMMIT_PREPARED   = 62u,
};
struct mad_mtl4_wmt_batch {
    UINT64 queue_handle, segments_ptr;
    UINT32 segment_count, flags;
    UINT64 wait_event_handle, wait_value;
    UINT64 signal_event_handle, signal_value;
    UINT32 out_fallback_reason, out_unsupported_op;
    UINT64 out_completion_serial;
    double out_gpu_start_s, out_gpu_end_s;
};
struct mad_mtl4_commit_prepared_req {
    UINT64 queue_handle;
    UINT32 prepared_token;
    UINT32 flags;
    UINT64 wait_event_handle;
    UINT64 wait_value;
    UINT64 signal_event_handle;
    UINT64 signal_value;
};
_Static_assert(sizeof(struct mad_mtl4_wmt_batch) == 88, "mad_mtl4_wmt_batch ABI");
_Static_assert(sizeof(struct mad_mtl4_commit_prepared_req) == 48, "mad_mtl4_commit_prepared_req ABI");

/* ---------------- 2. pso-lazy-libs-auto & mad_lzh pressure ---------------- */
static int mad_lzlib_auto_should_drop(int sc_on, LONG live_psos, int pressure) {
    return sc_on && (live_psos >= 2000 || pressure >= 1);
}
static UINT64 mad_upload_swap_threshold(int pressure) {
    if (pressure >= 2) return 2ull << 20;
    if (pressure >= 1) return 4ull << 20;
    return 8ull << 20;
}
static void test_lzlib_auto_and_swap_threshold(void) {
    assert(mad_lzlib_auto_should_drop(0, 5000, 3) == 0);
    assert(mad_lzlib_auto_should_drop(1, 0, 0) == 0);
    assert(mad_lzlib_auto_should_drop(1, 1999, 0) == 0);
    assert(mad_lzlib_auto_should_drop(1, 2000, 0) == 1);
    assert(mad_lzlib_auto_should_drop(1, 1, 1) == 1);
    assert(mad_lzlib_auto_should_drop(1, 1, 2) == 1);

    assert(mad_upload_swap_threshold(0) == (8ull << 20));
    assert(mad_upload_swap_threshold(1) == (4ull << 20));
    assert(mad_upload_swap_threshold(2) == (2ull << 20));
    assert(mad_upload_swap_threshold(3) == (2ull << 20));
    printf("[pass] lzlib-auto & upload-swap thresholds\n");
}

/* ---------------- 3. mad_pso slimming & TSan-safe extra ---------------- */
struct fake_rp { UINT8 bytes[168]; };
struct fake_vd { UINT8 bytes[1000]; };
struct fake_pso_extra {
    struct fake_rp rp;
    struct fake_vd vd;
    struct { UINT strides[16]; obj_handle_t rps; } var[8];
    char gs_name[64];
    UINT root_off[64];
};
struct fake_pso {
    void *vtbl; LONG refs; const void *iid; const char *name;
    _Atomic obj_handle_t rps;
    obj_handle_t bcd_field, vs_lib, ps_lib, vs_fn, ps_fn;
    int uses_depth, uses_stencil;
    UINT8 dbg[15];
    obj_handle_t dsso;
    UINT8 raster[64];
    UINT vb_stride[16]; UINT vb_mask;
    struct fake_pso_extra *extra;
    int has_vd;
    unsigned nvar, bcd_stride_flags, bcd_anchor_ready;
    SRWLOCK rlock;
    char vs_name[64], ps_name[64];
    char *blend;
    int has_root_off;
};
static LONG g_extra_allocs;
static struct fake_pso_extra *fake_extra_ensure(struct fake_pso *p) {
    struct fake_pso_extra *ex = __atomic_load_n(&p->extra, __ATOMIC_ACQUIRE);
    if (ex) return ex;
    pthread_mutex_lock(&p->rlock);
    ex = __atomic_load_n(&p->extra, __ATOMIC_RELAXED);
    if (!ex) {
        ex = calloc(1, sizeof *ex);
        assert(ex);
        ex->root_off[0] = 0x1234u;
        __atomic_fetch_add(&g_extra_allocs, 1, __ATOMIC_RELAXED);
        __atomic_store_n(&p->extra, ex, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&p->rlock);
    return ex;
}
struct extra_thr_arg { struct fake_pso *p; int iters; };
static void *extra_worker(void *arg) {
    struct extra_thr_arg *a = (struct extra_thr_arg *)arg;
    for (int i = 0; i < a->iters; i++) {
        struct fake_pso_extra *ex = fake_extra_ensure(a->p);
        assert(ex->root_off[0] == 0x1234u);
    }
    return NULL;
}
static void test_pso_extra_concurrency(void) {
    struct fake_pso p;
    memset(&p, 0, sizeof p);
    pthread_mutex_init(&p.rlock, NULL);
    __atomic_store_n(&g_extra_allocs, 0, __ATOMIC_RELAXED);
    assert(sizeof(struct fake_pso) < 1000);
    assert(p.blend == NULL);
    pthread_t th[8];
    struct extra_thr_arg a = { &p, 2000 };
    for (int i = 0; i < 8; i++) assert(!pthread_create(&th[i], NULL, extra_worker, &a));
    for (int i = 0; i < 8; i++) assert(!pthread_join(th[i], NULL));
    assert(__atomic_load_n(&g_extra_allocs, __ATOMIC_RELAXED) == 1);
    free(__atomic_load_n(&p.extra, __ATOMIC_RELAXED));
    pthread_mutex_destroy(&p.rlock);
    printf("[pass] mad_pso slimming (%zu B < 1000 B) & concurrent extra (1 alloc)\n", sizeof(struct fake_pso));
}

/* ---------------- 4. ml1072 idle heap return & mhret drain ---------------- */
struct fake_hpfree { UINT64 off, size; };
struct fake_texheap { obj_handle_t heap; UINT64 size; struct fake_hpfree fl[4]; unsigned nfl; };
struct fake_mhret { obj_handle_t heap; UINT64 serial; };
static void fake_hp_reclaim(struct fake_texheap *theaps, unsigned ntheaps,
                            struct fake_mhret *mhret, unsigned *nmhret,
                            LONG64 *total_bytes, UINT64 gpu_serial, int pr) {
    unsigned keep_empty = (pr >= 2) ? 0u : 1u, empty_seen = 0;
    for (unsigned hi = 0; hi < ntheaps; hi++) {
        struct fake_texheap *h = &theaps[hi];
        if (!h->heap || !h->size) continue;
        if (h->nfl == 1 && h->fl[0].off == 0 && h->fl[0].size == h->size) {
            if (empty_seen < keep_empty) { empty_seen++; continue; }
            mhret[*nmhret].heap = h->heap;
            mhret[*nmhret].serial = gpu_serial;
            (*nmhret)++;
            *total_bytes -= (LONG64)h->size;
            h->heap = 0; h->size = 0; h->nfl = 0;
        }
    }
}
static int fake_mhret_ready(UINT64 serial, UINT64 done, int pr) {
    return pr >= 3 ? (serial <= done) : (pr >= 2 ? (serial + 1 <= done) : (serial + 2 <= done));
}
static void test_ml1072_and_mhret(void) {
    const UINT64 H = 64ull << 20;
    struct fake_texheap th[3] = {
        { 101, H, {{0, H}}, 1 },
        { 102, H, {{0, H}}, 1 },
        { 103, H, {{4096, H - 4096}}, 1 },
    };
    struct fake_mhret ret[4]; unsigned nret = 0; LONG64 total = (LONG64)(3 * H);
    fake_hp_reclaim(th, 3, ret, &nret, &total, 10, 0);
    assert(nret == 1 && ret[0].heap == 102 && th[0].heap == 101 && th[2].heap == 103);
    assert(total == (LONG64)(2 * H));
    fake_hp_reclaim(th, 3, ret, &nret, &total, 11, 2);
    assert(nret == 2 && ret[1].heap == 101 && th[2].heap == 103);
    assert(total == (LONG64)H);
    assert(!fake_mhret_ready(10, 11, 0) && fake_mhret_ready(10, 12, 0));
    assert(!fake_mhret_ready(10, 10, 2) && fake_mhret_ready(10, 11, 2));
    assert(fake_mhret_ready(10, 10, 3));
    printf("[pass] ml1072 idle 64MB heap return & pr>=2 mhret drain\n");
}

/* ---------------- 5. GPU/TBDR: barrier intersection & rt-compress-ext ---------------- */
enum { BC_NONE = 0, BC_UAV = 2 };
struct fake_res { int id; };
struct fake_barrier { struct fake_res *res[8]; UINT n, all; UINT8 cls_noref; };
struct fake_exec_rp { struct fake_res *enc_rt[8]; UINT enc_nrt; struct fake_res *enc_depth; };
static int fake_barrier_hits_rp(const struct fake_exec_rp *e, const struct fake_barrier *b) {
    if (!e->enc_nrt && !e->enc_depth) return 1;
    if (b->all || b->cls_noref != BC_NONE || !b->n || b->n > 8) return 1;
    for (UINT k = 0; k < b->n; k++) {
        if (!b->res[k]) return 1;
        if (b->res[k] == e->enc_depth) return 1;
        for (UINT i = 0; i < e->enc_nrt && i < 8; i++)
            if (b->res[k] == e->enc_rt[i]) return 1;
    }
    return 0;
}
enum {
    D3D12_FLAG_NONE = 0,
    D3D12_FLAG_ALLOW_RT = 1,
    D3D12_FLAG_ALLOW_DS = 2,
    D3D12_FLAG_DENY_SR  = 8,
    FMT_RGBA16F = 10,
    FMT_RGBA8 = 28,
    FMT_R32_TYPELESS = 39,
    FMT_RGBA8_TYPELESS = 27,
    FMT_D32F = 40,
};
static int fake_rt_single_layout(UINT flags, UINT fmt, int ext) {
    if (!ext) return flags == D3D12_FLAG_ALLOW_RT && fmt == FMT_RGBA16F;
    if (flags == D3D12_FLAG_ALLOW_RT ||
        flags == (D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR) ||
        flags == D3D12_FLAG_NONE) {
        return fmt == FMT_RGBA16F || fmt == FMT_RGBA8;
    }
    if (flags == D3D12_FLAG_ALLOW_DS || flags == (D3D12_FLAG_ALLOW_DS | D3D12_FLAG_DENY_SR))
        return fmt == FMT_D32F;
    return 0;
}
static void test_tbdr_barrier_and_compress(void) {
    struct fake_res rt0 = {1}, dsv = {2}, other = {3};
    struct fake_exec_rp e = { {&rt0}, 1, &dsv };
    struct fake_barrier b_other = { {&other}, 1, 0, BC_NONE };
    struct fake_barrier b_rt    = { {&rt0}, 1, 0, BC_NONE };
    struct fake_barrier b_dsv   = { {&dsv}, 1, 0, BC_NONE };
    struct fake_barrier b_all   = { {&other}, 1, 1, BC_NONE };
    struct fake_barrier b_noref = { {&other}, 1, 0, BC_UAV };
    struct fake_barrier b_empty = { {NULL}, 0, 0, BC_NONE };
    assert(fake_barrier_hits_rp(&e, &b_other) == 0);
    assert(fake_barrier_hits_rp(&e, &b_rt) == 1);
    assert(fake_barrier_hits_rp(&e, &b_dsv) == 1);
    assert(fake_barrier_hits_rp(&e, &b_all) == 1);
    assert(fake_barrier_hits_rp(&e, &b_noref) == 1);
    assert(fake_barrier_hits_rp(&e, &b_empty) == 1);
    struct fake_exec_rp e_empty = { {NULL}, 0, NULL };
    assert(fake_barrier_hits_rp(&e_empty, &b_other) == 1);

    assert(fake_rt_single_layout(D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR, FMT_RGBA16F, 1) == 1);
    assert(fake_rt_single_layout(D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR, FMT_RGBA8, 1) == 1);
    assert(fake_rt_single_layout(D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR, FMT_RGBA8_TYPELESS, 1) == 0);
    assert(fake_rt_single_layout(D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR, FMT_R32_TYPELESS, 1) == 0);
    assert(fake_rt_single_layout(D3D12_FLAG_ALLOW_RT | D3D12_FLAG_DENY_SR, FMT_RGBA16F, 0) == 0);
    printf("[pass] TBDR barrier intersection & rt-compress-ext\n");
}

/* ---------------- 6. M4 op 61/62 split fence_lock & multi-list ---------------- */
struct mock_ctl {
    int lock_held;
    int op61_ret;
    int saw_61, saw_62, saw_58;
    int op61_lock_held, op62_lock_held, op58_lock_held;
    UINT32 got_token;
    UINT64 got_sig;
};
static int mock_submit(struct mock_ctl *mc, int split_on, LONG64 *gpu_serial, UINT64 wait_s) {
    UINT64 sig_s = 0;
    if (split_on) {
        mc->saw_61++;
        mc->op61_lock_held = mc->lock_held;
        UINT32 token = (UINT32)mc->op61_ret;
        if (token) {
            mc->lock_held = 1;
            sig_s = (UINT64)InterlockedIncrement64(gpu_serial);
            struct mad_mtl4_commit_prepared_req creq = {
                .queue_handle = 0xCAFE, .prepared_token = token, .flags = 0,
                .wait_event_handle = wait_s ? 0xE1 : 0, .wait_value = wait_s,
                .signal_event_handle = 0xE1, .signal_value = sig_s,
            };
            mc->saw_62++;
            mc->op62_lock_held = mc->lock_held;
            mc->got_token = creq.prepared_token;
            mc->got_sig = creq.signal_value;
            mc->lock_held = 0;
            return 1;
        }
    }
    mc->lock_held = 1;
    sig_s = (UINT64)InterlockedIncrement64(gpu_serial);
    mc->saw_58++;
    mc->op58_lock_held = mc->lock_held;
    mc->got_sig = sig_s;
    mc->lock_held = 0;
    return 1;
}
static void test_m4_split_submit_and_coalesce(void) {
    LONG64 serial = 0;
    struct mock_ctl mc = { .op61_ret = 42 };
    assert(mock_submit(&mc, 1, &serial, 7) == 1);
    assert(mc.saw_61 == 1 && mc.saw_62 == 1 && mc.saw_58 == 0);
    assert(mc.op61_lock_held == 0 && mc.op62_lock_held == 1);
    assert(mc.got_token == 42 && mc.got_sig == 1);

    struct mock_ctl fb = { .op61_ret = 0 };
    assert(mock_submit(&fb, 1, &serial, 0) == 1);
    assert(fb.saw_61 == 1 && fb.saw_62 == 0 && fb.saw_58 == 1 && fb.op58_lock_held == 1);

    struct mock_ctl off = { .op61_ret = 99 };
    assert(mock_submit(&off, 0, &serial, 0) == 1);
    assert(off.saw_61 == 0 && off.saw_62 == 0 && off.saw_58 == 1);

    unsigned nseg = 0, lists = 0, submits = 0, m3_segs = 0;
    for (int i = 0; i < 60; i++) {
        unsigned saved = nseg;
        unsigned add = 2;
        if (i == 10) {
            if (saved > 0) submits++;
            m3_segs += add;
            nseg = 0; lists = 0;
            continue;
        }
        nseg += add; lists++;
        if (lists >= 48 || nseg >= 256) { submits++; nseg = 0; lists = 0; }
    }
    if (nseg > 0) submits++;
    assert(submits == 3 && m3_segs == 2);
    printf("[pass] M4 op 61/62 split fence_lock & multi-list coalescing\n");
}

/* ---------------- 7. Compact argument ring byte cursor ---------------- */
#define RING_BYTES 65536u
#define SLOT_BYTES 1088u
static int ring_alloc(unsigned *cursor, size_t bytes, unsigned align, unsigned *chunk_out, unsigned *off_out) {
    unsigned cur = *cursor % RING_BYTES;
    unsigned aligned = (cur + align - 1u) & ~(align - 1u);
    if ((size_t)aligned + bytes > RING_BYTES) {
        *cursor += RING_BYTES - cur;
        aligned = 0;
    }
    unsigned chunk = *cursor / RING_BYTES;
    *chunk_out = chunk; *off_out = aligned;
    *cursor = chunk * RING_BYTES + aligned + (unsigned)bytes;
    return 1;
}
static void test_compact_arg_ring(void) {
    unsigned cur = 0, ch, off;
    assert(ring_alloc(&cur, 576, 256, &ch, &off) && ch == 0 && (off & 255) == 0);
    assert(ring_alloc(&cur, 256, 256, &ch, &off) && ch == 0 && (off & 255) == 0);
    assert(ring_alloc(&cur, 192,  64, &ch, &off) && ch == 0 && (off &  63) == 0);
    assert(ring_alloc(&cur, 256, 256, &ch, &off) && ch == 0 && (off & 255) == 0);
    assert(ring_alloc(&cur, 192,  64, &ch, &off) && ch == 0 && (off &  63) == 0);
    assert(ring_alloc(&cur,  64,  64, &ch, &off) && ch == 0 && (off &  63) == 0);
    unsigned legacy = 6 * SLOT_BYTES;
    assert(cur <= 2048u);
    unsigned near_end = RING_BYTES - 128u;
    assert(ring_alloc(&near_end, 256, 256, &ch, &off) && ch == 1 && off == 0);
    printf("[pass] compact arg ring (%u B/draw vs %u B legacy, -%.1f%%)\n",
           cur, legacy, 100.0 * (double)(legacy - cur) / (double)legacy);
}

/* ---------------- 8. Lightweight mad_exec zeroing & MRU & view_info ---------------- */
struct fake_exec_layout {
    UINT64 head[32];
    UINT64 consts_mask;
    UINT32 consts[64][64];
    UINT32 cconsts[64][64];
};
struct fake_mru { void *d; LONG64 ver; UINT64 lo, hi; void *r; };
static int g_mru_slow;
static void *fake_resolve_mru(void *d, LONG64 *ver, int dirty, struct fake_mru *mru, unsigned *pos,
                              UINT64 addr, UINT64 *off, void *fallback_res, UINT64 fb_lo, UINT64 fb_sz) {
    LONG64 v1 = __atomic_load_n(ver, __ATOMIC_ACQUIRE);
    if (!(v1 & 1) && !dirty) {
        for (unsigned k = 0; k < 8; k++) {
            if (mru[k].d == d && mru[k].ver == v1 && mru[k].r && addr >= mru[k].lo && addr < mru[k].hi) {
                *off = addr - mru[k].lo;
                return mru[k].r;
            }
        }
    }
    g_mru_slow++;
    if (!fallback_res) return NULL;
    *off = addr - fb_lo;
    unsigned slot = (*pos)++ & 7u;
    mru[slot] = (struct fake_mru){ d, v1, fb_lo, fb_lo + fb_sz, fallback_res };
    return fallback_res;
}
struct fake_vmap_entry { UINT64 id, flat; UINT32 a, b; };
static UINT64 fake_view_info(struct fake_vmap_entry *tbl, unsigned cap, int *locks,
                             UINT64 id, int want_flat, UINT *arr_len) {
    UINT64 flat = 0; UINT32 a = 0; int hit = 0;
    (*locks)++;
    for (unsigned i = 0; i < cap; i++) {
        if (tbl[i].id == id) { flat = tbl[i].flat; a = tbl[i].a; hit = 1; break; }
    }
    if (!want_flat) { *arr_len = (hit && a) ? a : 1u; return id; }
    UINT64 out = (flat && flat != 1) ? flat : id;
    if (out == id && hit && a) { *arr_len = a; return id; }
    (*locks)++;
    for (unsigned i = 0; i < cap; i++) {
        if (tbl[i].id == out) { *arr_len = tbl[i].a ? tbl[i].a : 1u; return out; }
    }
    *arr_len = 1u;
    return out;
}
static void test_exec_zero_mru_view_info(void) {
    size_t saved = sizeof(struct fake_exec_layout) - offsetof(struct fake_exec_layout, consts);
    assert(saved == 32768u);

    LONG64 ver = 2; unsigned pos = 0; UINT64 off = 0;
    struct fake_mru mru[8] = {0};
    int r1 = 1, r2 = 2, dev = 9;
    g_mru_slow = 0;
    assert(fake_resolve_mru(&dev, &ver, 0, mru, &pos, 0x1040, &off, &r1, 0x1000, 0x100) == &r1 && off == 0x40);
    assert(g_mru_slow == 1);
    assert(fake_resolve_mru(&dev, &ver, 0, mru, &pos, 0x1080, &off, &r1, 0x1000, 0x100) == &r1 && off == 0x80);
    assert(g_mru_slow == 1);
    ver = 4;
    assert(fake_resolve_mru(&dev, &ver, 0, mru, &pos, 0x1080, &off, &r2, 0x1000, 0x100) == &r2);
    assert(g_mru_slow == 2);
    assert(fake_resolve_mru(&dev, &ver, 1, mru, &pos, 0x1080, &off, &r2, 0x1000, 0x100) == &r2);
    assert(g_mru_slow == 3);

    struct fake_vmap_entry tbl[4] = {
        { 0xAA, 1, 6, 0 },
        { 0xBB, 0xCC, 1, 0 },
        { 0xCC, 1, 1, 0 },
    };
    int locks = 0; UINT arr_len = 0;
    assert(fake_view_info(tbl, 4, &locks, 0xAA, 1, &arr_len) == 0xAA && arr_len == 6 && locks == 1);
    locks = 0;
    assert(fake_view_info(tbl, 4, &locks, 0xAA, 0, &arr_len) == 0xAA && arr_len == 6 && locks == 1);
    locks = 0;
    assert(fake_view_info(tbl, 4, &locks, 0xBB, 1, &arr_len) == 0xCC && arr_len == 1 && locks == 2);
    printf("[pass] mad_exec light zero (-%zu B/list), 8-entry MRU, merged view_info\n", saved);
}

/* ---------------- 9. Wave 7: MSAA resolve-discard & resolve-fuse ---------------- */
enum {
    WMT_SA_DONTCARE = 0,
    WMT_SA_STORE = 1,
    WMT_SA_MS_RESOLVE = 2,
    WMT_SA_STORE_AND_MS_RESOLVE = 3,
    CMD_BARRIER = 1,
    CMD_RTS,
    CMD_DRAW,
    CMD_DISPATCH,
    CMD_DISCARD_WHOLE,
    CMD_DISCARD_PART,
    CMD_CLEAR_FULL,
    CMD_CLEAR_RECT,
    CMD_COPY_SRC,
    CMD_RESOLVE_SRC,
};
struct w7_cmd { int kind; int res_id; UINT level, slice, layers; };
struct w7_src {
    int id, is_swapchain, borrowed, placed, uav, deny_srv, samples;
    UINT width, height;
};
static int w7_resolve_src_dead(const struct w7_src *s, int has_bundle, int has_query,
                               const struct w7_cmd *cmds, unsigned n, unsigned cur) {
    if (!s || has_bundle || has_query) return 0;
    if (s->is_swapchain || s->borrowed || s->placed || s->uav || s->samples <= 1) return 0;
    int rebound = 1, can_read = !s->deny_srv;
    for (unsigned j = cur + 1; j < n; j++) {
        const struct w7_cmd *c = &cmds[j];
        switch (c->kind) {
        case CMD_BARRIER: break; /* RT/RESOLVE_SRC transition alone does not read */
        case CMD_RTS: rebound = (c->res_id == s->id); break;
        case CMD_DRAW:
            if (rebound || can_read) return 0;
            break;
        case CMD_DISPATCH: return 0;
        case CMD_DISCARD_WHOLE:
            if (c->res_id == s->id) return 1;
            break;
        case CMD_DISCARD_PART:
            if (c->res_id == s->id) return 0;
            break;
        case CMD_CLEAR_FULL:
            if (c->res_id == s->id) {
                UINT ly = c->layers ? c->layers : 1u;
                if (c->level == 0 && c->slice == 0 && 0 < c->slice + ly) return 1;
                return 0;
            }
            break;
        case CMD_CLEAR_RECT:
            if (c->res_id == s->id) return 0;
            break;
        case CMD_COPY_SRC:
        case CMD_RESOLVE_SRC:
            if (c->res_id == s->id) return 0;
            break;
        default: return 0;
        }
    }
    return 0;
}
struct w7_rp_col { UINT64 tex, resolve_tex; uint16_t lvl, slice, rlvl, rslice; int store; };
struct w7_rp { UINT w, h, samples; UINT64 depth_tex; struct w7_rp_col col[8]; };
static int w7_try_fuse(int fuse_on, int direct, int src_dead, int m4_valid, int barriers,
                       int npend, const struct w7_src *src, UINT64 dst_tex,
                       UINT slevel, UINT sslice, UINT dlevel, UINT dslice,
                       struct w7_rp *rp) {
    if (!fuse_on || !direct || !src_dead || !m4_valid || barriers > 1 || npend) return 0;
    if (!src || src->samples <= 1 || (UINT64)src->id == dst_tex) return 0;
    if (rp->w != (src->width >> slevel) || rp->h != (src->height >> slevel)) return 0;
    if (rp->samples && rp->samples != (UINT)src->samples) return 0;
    if (rp->depth_tex == dst_tex) return 0;
    int slot = -1;
    for (int k = 0; k < 8; k++) {
        if (rp->col[k].tex == dst_tex || rp->col[k].resolve_tex == dst_tex) return 0;
        if (rp->col[k].tex == (UINT64)src->id && rp->col[k].lvl == slevel && rp->col[k].slice == sslice &&
            rp->col[k].resolve_tex == 0 && rp->col[k].store == WMT_SA_STORE) {
            if (slot >= 0) return 0;
            slot = k;
        }
    }
    if (slot < 0) return 0;
    rp->col[slot].resolve_tex = dst_tex;
    rp->col[slot].rlvl = (uint16_t)dlevel;
    rp->col[slot].rslice = (uint16_t)dslice;
    rp->col[slot].store = WMT_SA_MS_RESOLVE;
    return 1;
}
static void test_msaa_resolve_discard_and_fuse(void) {
    struct w7_src ms = { .id = 11, .deny_srv = 1, .samples = 4, .width = 1920, .height = 1080 };
    struct w7_cmd seq_bar_clear[] = {
        { CMD_RESOLVE_SRC, 11, 0, 0, 1 },
        { CMD_BARRIER, 11, 0, 0, 1 },
        { CMD_CLEAR_FULL, 11, 0, 0, 1 },
    };
    struct w7_cmd seq_discard[] = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_DISCARD_WHOLE, 11, 0, 0, 1 } };
    struct w7_cmd seq_part[]    = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_DISCARD_PART, 11, 0, 0, 1 } };
    struct w7_cmd seq_rect[]    = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_CLEAR_RECT, 11, 0, 0, 1 } };
    struct w7_cmd seq_draw[]    = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_DRAW, 11, 0, 0, 1 }, { CMD_CLEAR_FULL, 11, 0, 0, 1 } };
    struct w7_cmd seq_disp[]    = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_DISPATCH, 0, 0, 0, 1 }, { CMD_DISCARD_WHOLE, 11, 0, 0, 1 } };
    struct w7_cmd seq_copy[]    = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_COPY_SRC, 11, 0, 0, 1 }, { CMD_DISCARD_WHOLE, 11, 0, 0, 1 } };
    struct w7_cmd seq_end[]     = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 } };
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_bar_clear, 3, 0) == 1);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_discard, 2, 0) == 1);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_part, 2, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_rect, 2, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_draw, 3, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_disp, 3, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_copy, 3, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_end, 1, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 1, 0, seq_discard, 2, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 1, seq_discard, 2, 0) == 0);
    struct w7_src ms_uav = ms; ms_uav.uav = 1;
    assert(w7_resolve_src_dead(&ms_uav, 0, 0, seq_discard, 2, 0) == 0);
    struct w7_src ms_placed = ms; ms_placed.placed = 1;
    assert(w7_resolve_src_dead(&ms_placed, 0, 0, seq_discard, 2, 0) == 0);
    struct w7_src ms_srv = ms; ms_srv.deny_srv = 0;
    struct w7_cmd seq_other_draw[] = { { CMD_RESOLVE_SRC, 11, 0, 0, 1 }, { CMD_RTS, 99, 0, 0, 1 }, { CMD_DRAW, 99, 0, 0, 1 }, { CMD_DISCARD_WHOLE, 11, 0, 0, 1 } };
    assert(w7_resolve_src_dead(&ms_srv, 0, 0, seq_other_draw, 4, 0) == 0);
    assert(w7_resolve_src_dead(&ms, 0, 0, seq_other_draw, 4, 0) == 1);

    struct w7_rp rp = { 1920, 1080, 4, 55, { { 11, 0, 0, 0, 0, 0, WMT_SA_STORE } } };
    assert(w7_try_fuse(0, 1, 1, 1, 1, 0, &ms, 22, 0, 0, 0, 0, &rp) == 0);
    assert(w7_try_fuse(1, 0, 1, 1, 1, 0, &ms, 22, 0, 0, 0, 0, &rp) == 0);
    assert(w7_try_fuse(1, 1, 0, 1, 1, 0, &ms, 22, 0, 0, 0, 0, &rp) == 0);
    assert(w7_try_fuse(1, 1, 1, 1, 2, 0, &ms, 22, 0, 0, 0, 0, &rp) == 0);
    assert(w7_try_fuse(1, 1, 1, 1, 1, 1, &ms, 22, 0, 0, 0, 0, &rp) == 0);
    assert(w7_try_fuse(1, 1, 1, 1, 1, 0, &ms, 55, 0, 0, 0, 0, &rp) == 0); /* aliases depth */
    assert(w7_try_fuse(1, 1, 1, 1, 1, 0, &ms, 22, 0, 0, 1, 2, &rp) == 1);
    assert(rp.col[0].resolve_tex == 22 && rp.col[0].rlvl == 1 && rp.col[0].rslice == 2 && rp.col[0].store == WMT_SA_MS_RESOLVE);
    assert(w7_try_fuse(1, 1, 1, 1, 0, 0, &ms, 33, 0, 0, 0, 0, &rp) == 0); /* already fused */
    struct w7_rp rp_dup = { 1920, 1080, 4, 0, {
        { 11, 0, 0, 0, 0, 0, WMT_SA_STORE },
        { 11, 0, 0, 0, 0, 0, WMT_SA_STORE },
    } };
    assert(w7_try_fuse(1, 1, 1, 1, 0, 0, &ms, 22, 0, 0, 0, 0, &rp_dup) == 0); /* ambiguous */
    printf("[pass] MSAA 4x resolve-discard & resolve-fuse safety matrix\n");
}

/* ---------------- 10. Wave 7: 120B FXTemporalSeg & op 60 ABI ---------------- */
#define MAD_MTL4_CTL_FX_TEMPORAL  60u
#define MAD_MTL4_SEG_FX_TEMPORAL   4u
#define BCD_FX_TAG                0xbc170000u
struct mad_mtl4_fx_query_req {
    UINT64 device_handle;
    UINT32 action, out_available, out_temporal, out_spatial, out_compiler, reserved;
};
struct mad_mtl4_fx_temporal_seg {
    UINT64 color_tex, depth_tex, motion_tex, output_tex, mask_tex, exposure_tex;
    UINT32 color_format, depth_format, motion_format, output_format, mask_format;
    UINT32 input_width, input_height, output_width, output_height;
    UINT32 input_content_width, input_content_height, flags;
    float jitter_x, jitter_y, motion_scale_x, motion_scale_y, pre_exposure, reserved_f;
};
_Static_assert(sizeof(struct mad_mtl4_fx_query_req) == 32, "mad_mtl4_fx_query_req ABI");
_Static_assert(sizeof(struct mad_mtl4_fx_temporal_seg) == 120, "mad_mtl4_fx_temporal_seg ABI");

static void test_fx_temporal_seg_abi(void) {
    assert(MAD_MTL4_CTL_FX_TEMPORAL == 60u && MAD_MTL4_SEG_FX_TEMPORAL == 4u);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, color_tex) == 0);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, depth_tex) == 8);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, motion_tex) == 16);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, output_tex) == 24);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, mask_tex) == 32);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, exposure_tex) == 40);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, color_format) == 48);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, depth_format) == 52);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, motion_format) == 56);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, output_format) == 60);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, mask_format) == 64);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, input_width) == 68);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, input_height) == 72);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, output_width) == 76);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, output_height) == 80);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, input_content_width) == 84);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, input_content_height) == 88);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, flags) == 92);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, jitter_x) == 96);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, jitter_y) == 100);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, motion_scale_x) == 104);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, motion_scale_y) == 108);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, pre_exposure) == 112);
    assert(offsetof(struct mad_mtl4_fx_temporal_seg, reserved_f) == 116);
    UINT32 tagged = BCD_FX_TAG | 1280u;
    UINT32 clean = ((tagged & 0xffff0000u) == BCD_FX_TAG) ? (tagged & 0xffffu) : tagged;
    assert(clean == 1280u);
    /* history change forces reset bit0 */
    int has_frame = 0; UINT32 hist = 0;
    int r1 = (!has_frame || hist != 7u); has_frame = 1; hist = 7u;
    int r2 = (!has_frame || hist != 7u);
    int r3 = (!has_frame || hist != 8u);
    assert(r1 == 1 && r2 == 0 && r3 == 1);
    printf("[pass] 120 B FXTemporalSeg & 32 B op 60 query ABI (all 24 offsets)\n");
}

/* ---------------- 11. Wave 7: Small committed buffer suballocator ---------------- */
#define W7_SUB_MAX   4096ull
#define W7_SUB_ALIGN 256ull
#define W7_SLAB_SH   (256ull << 10)
struct w7_blk { UINT64 off, size; };
struct w7_slab { int pool; UINT64 size, gpu; unsigned char *cpu; struct w7_blk *fl; unsigned nfl, cap; };
struct w7_ret { struct w7_slab *s; UINT64 off, size, serial; };
struct w7_sub {
    pthread_mutex_t lk;
    struct w7_slab **slabs; unsigned nslabs, scap;
    struct w7_ret *ret; unsigned nret, rcap;
    UINT64 gpu_serial, gpu_done;
};
static void w7_fl_insert(struct w7_slab *s, UINT64 off, UINT64 sz) {
    unsigned i = 0;
    while (i < s->nfl && s->fl[i].off < off) i++;
    if (i > 0 && s->fl[i - 1].off + s->fl[i - 1].size == off) {
        s->fl[i - 1].size += sz;
        if (i < s->nfl && s->fl[i - 1].off + s->fl[i - 1].size == s->fl[i].off) {
            s->fl[i - 1].size += s->fl[i].size;
            memmove(&s->fl[i], &s->fl[i + 1], (s->nfl - i - 1) * sizeof *s->fl);
            s->nfl--;
        }
        return;
    }
    if (i < s->nfl && off + sz == s->fl[i].off) { s->fl[i].off = off; s->fl[i].size += sz; return; }
    if (s->nfl == s->cap) {
        unsigned nc = s->cap ? s->cap * 2 : 16;
        struct w7_blk *nf = realloc(s->fl, nc * sizeof *nf);
        assert(nf); s->fl = nf; s->cap = nc;
    }
    if (i < s->nfl) memmove(&s->fl[i + 1], &s->fl[i], (s->nfl - i) * sizeof *s->fl);
    s->fl[i] = (struct w7_blk){ off, sz };
    s->nfl++;
}
static int w7_fl_take(struct w7_slab *s, UINT64 need, UINT64 *off_out) {
    for (unsigned bi = 0; bi < s->nfl; bi++) {
        UINT64 a = (s->fl[bi].off + W7_SUB_ALIGN - 1ull) & ~(W7_SUB_ALIGN - 1ull);
        UINT64 end = s->fl[bi].off + s->fl[bi].size;
        if (a + need <= end) {
            UINT64 lo = s->fl[bi].off;
            *off_out = a;
            if (a == lo && a + need == end) {
                memmove(&s->fl[bi], &s->fl[bi + 1], (s->nfl - bi - 1) * sizeof *s->fl);
                s->nfl--;
            } else if (a == lo) { s->fl[bi].off += need; s->fl[bi].size -= need; }
            else if (a + need == end) { s->fl[bi].size = a - lo; }
            else { s->fl[bi].size = a - lo; w7_fl_insert(s, a + need, end - (a + need)); }
            return 1;
        }
    }
    return 0;
}
struct w7_alloc_out { struct w7_slab *s; UINT64 off, sz, gpu; unsigned char *cpu; };
static int w7_sub_alloc(struct w7_sub *a, int pool, UINT64 req, struct w7_alloc_out *o) {
    if (!req || req > W7_SUB_MAX) return 0;
    UINT64 sz = (req + W7_SUB_ALIGN - 1ull) & ~(W7_SUB_ALIGN - 1ull);
    UINT64 off = 0;
    struct w7_slab *hit = NULL;
    pthread_mutex_lock(&a->lk);
    for (unsigned i = 0; i < a->nslabs; i++)
        if (a->slabs[i]->pool == pool && w7_fl_take(a->slabs[i], sz, &off)) { hit = a->slabs[i]; break; }
    if (!hit) {
        hit = calloc(1, sizeof *hit); assert(hit);
        hit->pool = pool; hit->size = W7_SLAB_SH; hit->cpu = calloc(1, W7_SLAB_SH); assert(hit->cpu);
        hit->gpu = 0x100000000ull + (UINT64)a->nslabs * 0x1000000ull;
        if (a->nslabs == a->scap) {
            unsigned nc = a->scap ? a->scap * 2 : 8;
            struct w7_slab **ns = realloc(a->slabs, nc * sizeof *ns);
            assert(ns); a->slabs = ns; a->scap = nc;
        }
        a->slabs[a->nslabs++] = hit;
        off = 0;
        w7_fl_insert(hit, sz, W7_SLAB_SH - sz);
    }
    pthread_mutex_unlock(&a->lk);
    *o = (struct w7_alloc_out){ hit, off, sz, hit->gpu + off, hit->cpu + off };
    return 1;
}
static void w7_sub_free(struct w7_sub *a, const struct w7_alloc_out *o) {
    pthread_mutex_lock(&a->lk);
    if (a->nret == a->rcap) {
        unsigned nc = a->rcap ? a->rcap * 2 : 64;
        struct w7_ret *nr = realloc(a->ret, nc * sizeof *nr);
        assert(nr); a->ret = nr; a->rcap = nc;
    }
    a->ret[a->nret++] = (struct w7_ret){ o->s, o->off, o->sz, a->gpu_serial };
    pthread_mutex_unlock(&a->lk);
}
static void w7_sub_reclaim(struct w7_sub *a, int pr) {
    unsigned keep = (pr >= 2) ? 0u : 1u, seen = 0, i = 0;
    pthread_mutex_lock(&a->lk);
    while (i < a->nret) {
        if (a->ret[i].serial <= a->gpu_done) {
            struct w7_ret r = a->ret[i];
            a->ret[i] = a->ret[--a->nret];
            w7_fl_insert(r.s, r.off, r.size);
        } else i++;
    }
    i = 0;
    while (i < a->nslabs) {
        struct w7_slab *s = a->slabs[i];
        if (s->nfl == 1 && s->fl[0].off == 0 && s->fl[0].size == s->size) {
            if (seen < keep) { seen++; i++; continue; }
            a->slabs[i] = a->slabs[--a->nslabs];
            free(s->fl); free(s->cpu); free(s);
            continue;
        }
        i++;
    }
    pthread_mutex_unlock(&a->lk);
}
struct w7_thr { struct w7_sub *a; int tid; };
static void *w7_worker(void *arg) {
    struct w7_thr *t = (struct w7_thr *)arg;
    struct w7_alloc_out live[32];
    for (int round = 0; round < 64; round++) {
        for (int k = 0; k < 32; k++) {
            UINT64 req = (UINT64)(((t->tid * 37 + round * 13 + k * 7) % 4096) + 1);
            assert(w7_sub_alloc(t->a, 0, req, &live[k]));
            assert((live[k].off & 255ull) == 0 && (live[k].gpu & 255ull) == 0);
            assert(live[k].gpu == live[k].s->gpu + live[k].off);
            memset(live[k].cpu, (unsigned char)(t->tid + 1), (size_t)req);
        }
        for (int k = 0; k < 32; k++) {
            assert(live[k].cpu[0] == (unsigned char)(t->tid + 1));
            w7_sub_free(t->a, &live[k]);
        }
        if ((round & 7) == 7) {
            pthread_mutex_lock(&t->a->lk);
            t->a->gpu_done = t->a->gpu_serial;
            t->a->gpu_serial++;
            pthread_mutex_unlock(&t->a->lk);
            w7_sub_reclaim(t->a, 0);
        }
    }
    return NULL;
}
static void test_buf_suballocator(void) {
    struct w7_sub sub; memset(&sub, 0, sizeof sub); pthread_mutex_init(&sub.lk, NULL);
    sub.gpu_serial = 5; sub.gpu_done = 4;
    struct w7_alloc_out x0, x1, x2;
    assert(w7_sub_alloc(&sub, 0, 0, &x0) == 0);
    assert(w7_sub_alloc(&sub, 0, 4097, &x0) == 0);
    assert(w7_sub_alloc(&sub, 0, 1, &x0) && x0.off == 0 && x0.sz == 256);
    assert(w7_sub_alloc(&sub, 0, 300, &x1) && x1.off == 256 && x1.sz == 512);
    /* GPU-serial gating: freed at serial 5 while done==4 must NOT be reused! */
    w7_sub_free(&sub, &x0);
    w7_sub_reclaim(&sub, 0);
    assert(w7_sub_alloc(&sub, 0, 64, &x2) && x2.off == 768);
    /* Now advance GPU completion and reclaim */
    sub.gpu_done = 5;
    w7_sub_free(&sub, &x1);
    w7_sub_free(&sub, &x2);
    w7_sub_reclaim(&sub, 0);
    assert(sub.nslabs == 1 && sub.slabs[0]->nfl == 1 && sub.slabs[0]->fl[0].size == W7_SLAB_SH);
    w7_sub_reclaim(&sub, 2);
    assert(sub.nslabs == 0);

    /* 8-thread concurrent stress test */
    sub.gpu_serial = 1; sub.gpu_done = 0;
    pthread_t th[8]; struct w7_thr args[8];
    for (int i = 0; i < 8; i++) { args[i] = (struct w7_thr){ &sub, i }; assert(!pthread_create(&th[i], NULL, w7_worker, &args[i])); }
    for (int i = 0; i < 8; i++) assert(!pthread_join(th[i], NULL));
    sub.gpu_done = sub.gpu_serial;
    w7_sub_reclaim(&sub, 2);
    assert(sub.nslabs == 0 && sub.nret == 0);
    free(sub.slabs); free(sub.ret); pthread_mutex_destroy(&sub.lk);
    printf("[pass] small buffer slab suballocator (256 B align, serial gate, coalesce, 8-thread stress, pr>=2 reclaim)\n");
}

/* ---------------- Wave 8: PFV-1A, aidx binary+pmax, vmap seqlock+TLS, xview_last, memoryless ---------------- */
enum {
    W8_FLAG_NONE = 0,
    W8_FLAG_ALLOW_RT = 1,
    W8_FLAG_ALLOW_DS = 2,
    W8_FLAG_ALLOW_UAV = 4,
    W8_FLAG_DENY_SR = 8,
    W8_FLAG_SIMUL = 16,
    W8_FMT_R32_TYPELESS = 39,
    W8_FMT_R16_TYPELESS = 53,
    W8_FMT_D32F = 40,
    W8_FMT_D32FS8 = 20,
    W8_FMT_D24S8 = 45,
    W8_FMT_R32G8X24_TYPELESS = 19,
    W8_FMT_R24G8_TYPELESS = 44,
    W8_FMT_RGBA8_TYPELESS = 27,
    W8_FMT_R32_UINT = 42,
    W8_FMT_RG32_UINT = 17,
    W8_FMT_RG32_FLOAT = 16,
    W8_FMT_R32_FLOAT = 41,
    W8_FMT_RGBA8_UNORM = 28,
    W8_FMT_RGBA8_SRGB = 29,
    W8_FMT_BGRA8_UNORM = 87,
    W8_FMT_BGRA8_SRGB = 91,
    W8_PF_RGBA8 = 70,
    W8_PF_RGBA8_SRGB = 71,
    W8_PF_BGRA8 = 80,
    W8_PF_BGRA8_SRGB = 81,
    W8_PF_RGBA8_UINT = 73,
    W8_PF_BC7 = 152,
    W8_PF_BC7_SRGB = 153,
};
static int w8_srgb_pair(UINT a, UINT b) {
    if (a == b) return 1;
    return (a == W8_PF_RGBA8 && b == W8_PF_RGBA8_SRGB) || (a == W8_PF_RGBA8_SRGB && b == W8_PF_RGBA8) ||
           (a == W8_PF_BGRA8 && b == W8_PF_BGRA8_SRGB) || (a == W8_PF_BGRA8_SRGB && b == W8_PF_BGRA8) ||
           (a == W8_PF_BC7 && b == W8_PF_BC7_SRGB) || (a == W8_PF_BC7_SRGB && b == W8_PF_BC7);
}
static int w8_pfv1a_drop_pfv(UINT flags, UINT fmt, UINT sc, UINT mips, int pfv1a) {
    if (!pfv1a || (flags & W8_FLAG_SIMUL) || (sc > 1 && mips > 1)) return 0;
    if ((flags == W8_FLAG_ALLOW_DS || flags == (W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR)) &&
        (fmt == W8_FMT_R32_TYPELESS || fmt == W8_FMT_R16_TYPELESS || fmt == W8_FMT_D32F))
        return 1;
    if (flags & W8_FLAG_ALLOW_UAV) {
        if (flags & W8_FLAG_ALLOW_DS) return 0;
        return fmt == W8_FMT_R32_UINT || fmt == W8_FMT_RG32_UINT || fmt == W8_FMT_RGBA8_UNORM;
    }
    if (flags == W8_FLAG_ALLOW_RT || flags == (W8_FLAG_ALLOW_RT | W8_FLAG_DENY_SR) || (flags == W8_FLAG_NONE && sc == 1))
        return fmt == W8_FMT_RGBA8_UNORM || fmt == W8_FMT_RGBA8_SRGB || fmt == W8_FMT_R32_UINT || fmt == W8_FMT_RG32_UINT;
    return 0;
}
static int w8_memoryless_eligible(UINT flags, UINT sc, UINT mips, int is_depth) {
    if (mips != 1u) return 0;
    if (flags & (W8_FLAG_ALLOW_UAV | W8_FLAG_SIMUL)) return 0;
    if (!(flags & W8_FLAG_DENY_SR)) return 0;
    if (is_depth && (flags & W8_FLAG_ALLOW_DS)) return 1;
    if (sc > 1u && (flags & (W8_FLAG_ALLOW_RT | W8_FLAG_ALLOW_DS))) return 1;
    return 0;
}
static void test_w8_pfv1a_and_memoryless(void) {
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_R32_TYPELESS, 1, 1, 1) == 1);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR, W8_FMT_R16_TYPELESS, 1, 1, 1) == 1);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_R32_TYPELESS, 1, 1, 0) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_D32FS8, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_D24S8, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_R32G8X24_TYPELESS, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_DS, W8_FMT_R24G8_TYPELESS, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_RT, W8_FMT_RGBA8_TYPELESS, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_UAV, W8_FMT_R32_UINT, 1, 1, 1) == 1);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_UAV, W8_FMT_RG32_UINT, 1, 1, 1) == 1);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_UAV, W8_FMT_RG32_FLOAT, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_UAV, W8_FMT_R32_FLOAT, 1, 1, 1) == 0);
    assert(w8_pfv1a_drop_pfv(W8_FLAG_ALLOW_RT | W8_FLAG_SIMUL, W8_FMT_RGBA8_UNORM, 1, 1, 1) == 0);
    assert(w8_srgb_pair(W8_PF_RGBA8, W8_PF_RGBA8_SRGB) == 1);
    assert(w8_srgb_pair(W8_PF_BGRA8_SRGB, W8_PF_BGRA8) == 1);
    assert(w8_srgb_pair(W8_PF_BC7, W8_PF_BC7_SRGB) == 1);
    assert(w8_srgb_pair(W8_PF_RGBA8, W8_PF_RGBA8_UINT) == 0);
    assert(w8_srgb_pair(W8_PF_BGRA8, W8_PF_RGBA8) == 0);

    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR, 1, 1, 1) == 1);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_RT | W8_FLAG_DENY_SR, 4, 1, 0) == 1);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_RT | W8_FLAG_DENY_SR, 1, 1, 0) == 0);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_DS, 1, 1, 1) == 0);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR | W8_FLAG_ALLOW_UAV, 4, 1, 1) == 0);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR | W8_FLAG_SIMUL, 4, 1, 1) == 0);
    assert(w8_memoryless_eligible(W8_FLAG_ALLOW_DS | W8_FLAG_DENY_SR, 1, 2, 1) == 0);
    printf("[pass] wave8 PFV-1A policy, sRGB pairs, and memoryless eligibility\n");
}

struct w8_aent { UINT64 lo, hi, pmax; UINT id, seq; };
static void w8_pmax_early(struct w8_aent *a, unsigned n, unsigned from) {
    UINT64 m = from ? a[from - 1].pmax : 0;
    for (unsigned i = from; i < n; i++) {
        UINT64 old = a[i].pmax;
        if (a[i].hi > m) m = a[i].hi;
        a[i].pmax = m;
        if (m == old) break;
    }
}
static void w8_verify_pmax(const struct w8_aent *a, unsigned n) {
    UINT64 m = 0;
    for (unsigned i = 0; i < n; i++) {
        if (i > 0) assert(a[i - 1].lo <= a[i].lo);
        if (a[i].hi > m) m = a[i].hi;
        assert(a[i].pmax == m);
    }
}
static void test_w8_aidx_binary_and_pmax(void) {
    struct w8_aent a[256]; unsigned n = 0; UINT32 seed = 0x12345678u;
    for (UINT k = 1; k <= 200; k++) {
        seed = seed * 1664525u + 1013904223u;
        UINT64 lo = (UINT64)((seed >> 16) % 40u) * 256ull;
        UINT64 hi = lo + (UINT64)(((seed >> 8) % 80u) + 1u) * 256ull;
        unsigned l = 0, h = n;
        while (l < h) { unsigned m = (l + h) / 2; if (a[m].lo <= lo) l = m + 1; else h = m; }
        memmove(&a[l + 1], &a[l], (n - l) * sizeof *a);
        a[l] = (struct w8_aent){ lo, hi, ~(UINT64)0, k, k };
        n++;
        w8_pmax_early(a, n, l);
        w8_verify_pmax(a, n);
    }
    /* Remove in shuffled order including duplicates and max-hi entries */
    for (UINT rem = 0; rem < 200; rem++) {
        unsigned pick = (rem * 37u) % n;
        UINT64 addr = a[pick].lo; UINT id = a[pick].id;
        unsigned l = 0, h = n, i;
        while (l < h) { unsigned m = (l + h) / 2; if (a[m].lo < addr) l = m + 1; else h = m; }
        for (i = l; i < n && a[i].lo == addr; i++) if (a[i].id == id) break;
        assert(i < n && a[i].lo == addr && a[i].id == id);
        UINT64 rhi = a[i].hi, pp = i ? a[i - 1].pmax : 0;
        memmove(&a[i], &a[i + 1], (n - i - 1) * sizeof *a);
        n--;
        if (rhi > pp) w8_pmax_early(a, n, i);
        w8_verify_pmax(a, n);
    }
    assert(n == 0);
    printf("[pass] wave8 aidx binary remove & pmax early-stop (200 insert/remove + aliases)\n");
}

struct w8_vrec { UINT64 id; UINT32 a, b; UINT64 flat; };
struct w8_vold { struct w8_vold *next; struct w8_vrec *tbl; };
struct w8_vmap {
    pthread_mutex_t lk;
    struct w8_vrec *tbl; unsigned cap, used, live;
    struct w8_vold *old;
    UINT64 ver, del_ver;
    _Atomic int stop;
};
struct w8_vtls { const struct w8_vmap *d; UINT64 id, dver; UINT32 a, b; UINT64 flat; };
static __thread struct w8_vtls t_w8_tls[64];
static unsigned w8_vslot(UINT64 id, unsigned cap) { return (unsigned)((id * 0x9E3779B97F4A7C15ull) >> 40) & (cap - 1); }
static void w8_vput(struct w8_vmap *d, UINT64 id, UINT32 a, UINT32 b) {
    unsigned i, tomb = ~0u;
    pthread_mutex_lock(&d->lk);
    __atomic_fetch_add(&d->ver, 1, __ATOMIC_ACQ_REL);
    if (!d->cap || (d->live + 1) * 10 > d->cap * 6) {
        unsigned ncap = d->cap ? d->cap : 64;
        struct w8_vrec *n = calloc(ncap * 2, sizeof *n), *old = d->tbl;
        ncap = d->cap ? d->cap * 2 : 64;
        for (unsigned k = 0; k < d->cap; k++) {
            UINT64 kid = __atomic_load_n(&old[k].id, __ATOMIC_RELAXED);
            if (!kid || kid == ~(UINT64)0) continue;
            i = w8_vslot(kid, ncap);
            while (n[i].id) i = (i + 1) & (ncap - 1);
            n[i] = old[k];
        }
        if (old) { struct w8_vold *nd = malloc(sizeof *nd); nd->tbl = old; nd->next = d->old; d->old = nd; }
        __atomic_store_n(&d->tbl, n, __ATOMIC_RELEASE);
        __atomic_store_n(&d->cap, ncap, __ATOMIC_RELEASE);
        d->used = d->live;
    }
    i = w8_vslot(id, d->cap);
    for (;;) {
        UINT64 cur = __atomic_load_n(&d->tbl[i].id, __ATOMIC_RELAXED);
        if (!cur) break;
        if (cur == id) { tomb = ~0u; break; }
        if (cur == ~(UINT64)0 && tomb == ~0u) tomb = i;
        i = (i + 1) & (d->cap - 1);
    }
    if (!__atomic_load_n(&d->tbl[i].id, __ATOMIC_RELAXED)) {
        if (tomb != ~0u) i = tomb; else d->used++;
        d->live++;
    }
    __atomic_store_n(&d->tbl[i].id, id, __ATOMIC_RELAXED);
    __atomic_store_n(&d->tbl[i].a, a, __ATOMIC_RELAXED);
    __atomic_store_n(&d->tbl[i].b, b, __ATOMIC_RELAXED);
    __atomic_store_n(&d->tbl[i].flat, 0, __ATOMIC_RELAXED);
    __atomic_fetch_add(&d->ver, 1, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&d->lk);
}
static void w8_vdel(struct w8_vmap *d, UINT64 id) {
    pthread_mutex_lock(&d->lk);
    if (d->cap) {
        unsigned i = w8_vslot(id, d->cap);
        while (__atomic_load_n(&d->tbl[i].id, __ATOMIC_RELAXED)) {
            if (__atomic_load_n(&d->tbl[i].id, __ATOMIC_RELAXED) == id) {
                __atomic_fetch_add(&d->ver, 1, __ATOMIC_ACQ_REL);
                __atomic_store_n(&d->tbl[i].id, ~(UINT64)0, __ATOMIC_RELAXED);
                d->live--;
                __atomic_fetch_add(&d->del_ver, 1, __ATOMIC_RELEASE);
                __atomic_fetch_add(&d->ver, 1, __ATOMIC_RELEASE);
                break;
            }
            i = (i + 1) & (d->cap - 1);
        }
    }
    pthread_mutex_unlock(&d->lk);
}
static int w8_vget(struct w8_vmap *d, UINT64 id, UINT32 *a, UINT32 *b) {
    UINT64 dver = __atomic_load_n(&d->del_ver, __ATOMIC_ACQUIRE);
    struct w8_vtls *te = &t_w8_tls[(id * 0x9E3779B97F4A7C15ull) >> 58];
    if (te->d == d && te->id == id && te->dver == dver) { *a = te->a; *b = te->b; return 1; }
    for (unsigned s = 0; s < 4; s++) {
        UINT64 v0 = __atomic_load_n(&d->ver, __ATOMIC_ACQUIRE);
        if (v0 & 1ull) continue;
        // Growth publishes tbl before cap. Acquire cap first so it never exceeds
        // the table we index, even if the version check later forces a retry.
        unsigned cap = __atomic_load_n(&d->cap, __ATOMIC_ACQUIRE);
        struct w8_vrec *tbl = __atomic_load_n(&d->tbl, __ATOMIC_ACQUIRE);
        UINT32 la = 0, lb = 0; int hit = 0;
        if (tbl && cap) {
            unsigned i = w8_vslot(id, cap);
            for (unsigned st = 0; st < cap; st++) {
                UINT64 cur = __atomic_load_n(&tbl[i].id, __ATOMIC_RELAXED);
                if (!cur) break;
                if (cur == id) { la = __atomic_load_n(&tbl[i].a, __ATOMIC_RELAXED); lb = __atomic_load_n(&tbl[i].b, __ATOMIC_RELAXED); hit = 1; break; }
                i = (i + 1) & (cap - 1);
            }
        }
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&d->ver, __ATOMIC_ACQUIRE) == v0) {
            if (hit && __atomic_load_n(&d->del_ver, __ATOMIC_ACQUIRE) == dver) {
                te->d = d; te->id = id; te->dver = dver; te->a = la; te->b = lb;
            }
            if (hit) { *a = la; *b = lb; }
            return hit;
        }
    }
    pthread_mutex_lock(&d->lk);
    int hit = 0;
    if (d->cap) {
        unsigned i = w8_vslot(id, d->cap);
        while (d->tbl[i].id) { if (d->tbl[i].id == id) { *a = d->tbl[i].a; *b = d->tbl[i].b; hit = 1; break; } i = (i + 1) & (d->cap - 1); }
    }
    pthread_mutex_unlock(&d->lk);
    return hit;
}
static void *w8_vreader(void *arg) {
    struct w8_vmap *d = (struct w8_vmap *)arg;
    while (!atomic_load_explicit(&d->stop, memory_order_acquire)) {
        for (UINT64 k = 1; k <= 128; k++) {
            UINT32 a = 0, b = 0;
            if (w8_vget(d, k, &a, &b)) assert(a == (UINT32)(k * 3) && b == (UINT32)k);
        }
    }
    return NULL;
}
static void test_w8_vmap_seqlock_tls(void) {
    struct w8_vmap d; memset(&d, 0, sizeof d); pthread_mutex_init(&d.lk, NULL);
    pthread_t th[4];
    for (int i = 0; i < 4; i++) assert(!pthread_create(&th[i], NULL, w8_vreader, &d));
    for (UINT64 round = 0; round < 8; round++) {
        for (UINT64 k = 1; k <= 256; k++) {
            struct w8_vrec *old = d.tbl;
            w8_vput(&d, k, (UINT32)(k * 3), (UINT32)k);
            if (old && old != d.tbl) {
                UINT32 a, b;
                assert(d.old && d.old->tbl == old);
                assert(w8_vget(&d, k - 1, &a, &b));
                assert(a == (k - 1) * 3 && b == k - 1);
            }
        }
        for (UINT64 k = 1; k <= 128; k += 2) w8_vdel(&d, k);
        for (UINT64 k = 1; k <= 128; k += 2) w8_vput(&d, k, (UINT32)(k * 3), (UINT32)k);
    }
    atomic_store_explicit(&d.stop, 1, memory_order_release);
    for (int i = 0; i < 4; i++) pthread_join(th[i], NULL);
    while (d.old) { struct w8_vold *nx = d.old->next; free(d.old->tbl); free(d.old); d.old = nx; }
    free(d.tbl); pthread_mutex_destroy(&d.lk);
    printf("[pass] wave8 vmap seqlock + 64-entry TLS cache (4 readers + rehash/delete/tombstone-reuse)\n");
}

int main(void) {
    test_lzlib_auto_and_swap_threshold();
    test_pso_extra_concurrency();
    test_ml1072_and_mhret();
    test_tbdr_barrier_and_compress();
    test_m4_split_submit_and_coalesce();
    test_compact_arg_ring();
    test_exec_zero_mru_view_info();
    test_msaa_resolve_discard_and_fuse();
    test_fx_temporal_seg_abi();
    test_buf_suballocator();
    test_w8_pfv1a_and_memoryless();
    test_w8_aidx_binary_and_pmax();
    test_w8_vmap_seqlock_tls();
    printf("ALL DeckD3D12DeepTest checks PASSED!\n");
    return 0;
}
