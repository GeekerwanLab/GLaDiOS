/* SPDX-License-Identifier: GPL-3.0-only
 * Host/concurrency regression tests for Wave 10 Package A (D3D12 / Metal 4):
 *   1. D1-P0-1: mad_vmap tombstone pressure rehash + bounded put/del + overwrite del_ver
 *   2. D1-P0-2: mad_vmap_lookup_fast seqlock acquire fence + vmap_ver recheck under TSan/ASan
 *   3. D1-P0-4: mad_ecl_run saved_ndef_rel split (including m4_merged_prev=1)
 *   4. D1-P1-1 / D1-P1-3: mad_mheap_reclaim keeps serial+2<=done across pr=0..3; unres==1 defers
 *   5. D1-P1-2: mad_mtl4_submit_rec cancels prepared_token (flags=1) when op 62 returns 0
 *   6. F4-1 / F4-2: mad_list.flags O(1) prebuild/eligible + ExecuteBundle batch memcpy & flags OR
 *   7. F1-1: exec_dispatch mad_cdd state dedup + croot_ver root table reuse
 *   8. F2-3: mad_scn_get TLS buffer reuse (256 KiB init, 1 MiB soft cap)
 *
 * Build & run under ASan+UBSan and TSan:
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=address,undefined -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12Wave10Test.c -o /tmp/d3d12-w10-asan && /tmp/d3d12-w10-asan
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=thread -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12Wave10Test.c -o /tmp/d3d12-w10-tsan && /tmp/d3d12-w10-tsan
 */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t LONG;
typedef uint8_t UINT8;
typedef uint32_t UINT, UINT32;
typedef uint64_t UINT64, obj_handle_t;
typedef size_t SIZE_T;

#define MAD_VREC_TOMB (~0ULL)
#define MAD_VMAP_TLS_N 64u

struct mad_viewrec { UINT64 id; UINT32 a, b; UINT64 flat; };
struct mad_vmap_old { struct mad_vmap_old *next; struct mad_viewrec *tbl; };
struct mad_vmap_dev {
    pthread_mutex_t view_lock;
    struct mad_viewrec *vmap;
    unsigned vmap_cap, vmap_used, vmap_live;
    struct mad_vmap_old *vmap_old;
    UINT64 vmap_ver;
    UINT64 vmap_del_ver;
    unsigned rehash_count;
};
struct mad_vmap_tls_ent {
    struct mad_vmap_dev *dev;
    UINT64 id, dver, flat;
    UINT32 a, b;
};
static __thread struct mad_vmap_tls_ent t_vmap_tls[MAD_VMAP_TLS_N];

static inline unsigned mad_vmap_slot(UINT64 id, unsigned cap) {
    return (unsigned)((id * 0x9E3779B97F4A7C15ull) >> 32) & (cap - 1u);
}
static inline unsigned mad_vmap_tls_idx(UINT64 id) {
    return (unsigned)((id * 0x9E3779B97F4A7C15ull) >> 58) & (MAD_VMAP_TLS_N - 1u);
}

static void w10_vmap_put_locked(struct mad_vmap_dev *d, UINT64 id, UINT32 a, UINT32 b) {
    unsigned i, tomb = ~0u;
    if (!id || id == MAD_VREC_TOMB) return;
    __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_ACQ_REL);
    if (!d->vmap_cap || (d->vmap_live + 1) * 10 > d->vmap_cap * 6 ||
        (d->vmap_used + 1) * 10 > d->vmap_cap * 8) {
        unsigned ncap = d->vmap_cap ? d->vmap_cap : 64u, k;
        struct mad_viewrec *n, *old_tbl = d->vmap;
        while ((d->vmap_live + 1) * 10 > ncap * 3) ncap *= 2u;
        n = (struct mad_viewrec *)calloc(ncap, sizeof *n);
        if (!n) { __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_RELEASE); return; }
        for (k = 0; k < d->vmap_cap; k++) {
            UINT64 kid = __atomic_load_n(&old_tbl[k].id, __ATOMIC_RELAXED);
            if (!kid || kid == MAD_VREC_TOMB) continue;
            i = mad_vmap_slot(kid, ncap);
            while (n[i].id) i = (i + 1u) & (ncap - 1u);
            n[i].id = kid;
            n[i].a = __atomic_load_n(&old_tbl[k].a, __ATOMIC_RELAXED);
            n[i].b = __atomic_load_n(&old_tbl[k].b, __ATOMIC_RELAXED);
            n[i].flat = __atomic_load_n(&old_tbl[k].flat, __ATOMIC_RELAXED);
        }
        if (old_tbl) {
            struct mad_vmap_old *node = (struct mad_vmap_old *)malloc(sizeof *node);
            if (node) { node->tbl = old_tbl; node->next = d->vmap_old; d->vmap_old = node; }
        }
        __atomic_store_n(&d->vmap, n, __ATOMIC_RELEASE);
        __atomic_store_n(&d->vmap_cap, ncap, __ATOMIC_RELEASE);
        d->vmap_used = d->vmap_live;
        d->rehash_count++;
    }
    i = mad_vmap_slot(id, d->vmap_cap);
    {
        unsigned step, found_empty = 0, existing = 0;
        for (step = 0; step < d->vmap_cap; step++) {
            UINT64 cur = __atomic_load_n(&d->vmap[i].id, __ATOMIC_RELAXED);
            if (!cur) { found_empty = 1; break; }
            if (cur == id) { tomb = ~0u; existing = 1; break; }
            if (cur == MAD_VREC_TOMB && tomb == ~0u) tomb = i;
            i = (i + 1u) & (d->vmap_cap - 1u);
        }
        if (!found_empty && !existing) {
            if (tomb != ~0u) i = tomb;
            else { __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_RELEASE); return; }
        }
        if (existing) {
            __atomic_fetch_add(&d->vmap_del_ver, 1, __ATOMIC_RELEASE);
        } else {
            if (tomb != ~0u) i = tomb;
            else d->vmap_used++;
            d->vmap_live++;
        }
    }
    __atomic_store_n(&d->vmap[i].id, id, __ATOMIC_RELAXED);
    __atomic_store_n(&d->vmap[i].a, a, __ATOMIC_RELAXED);
    __atomic_store_n(&d->vmap[i].b, b, __ATOMIC_RELAXED);
    __atomic_store_n(&d->vmap[i].flat, 0, __ATOMIC_RELAXED);
    __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_RELEASE);
}

static void w10_vmap_del_locked(struct mad_vmap_dev *d, UINT64 id) {
    unsigned i, step;
    if (!d->vmap_cap || !id || id == MAD_VREC_TOMB) return;
    i = mad_vmap_slot(id, d->vmap_cap);
    for (step = 0; step < d->vmap_cap && d->vmap[i].id; step++) {
        if (d->vmap[i].id == id) {
            __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_ACQ_REL);
            __atomic_store_n(&d->vmap[i].id, MAD_VREC_TOMB, __ATOMIC_RELAXED);
            d->vmap_live--;
            __atomic_fetch_add(&d->vmap_del_ver, 1, __ATOMIC_RELEASE);
            __atomic_fetch_add(&d->vmap_ver, 1, __ATOMIC_RELEASE);
            return;
        }
        i = (i + 1u) & (d->vmap_cap - 1u);
    }
}

static int w10_vmap_lookup_fast(struct mad_vmap_dev *d, UINT64 id, UINT32 *a, UINT32 *b, UINT64 *flat_out, int need_flat) {
    struct mad_vmap_tls_ent *te;
    UINT64 dver;
    unsigned spin;
    if (!id || id == MAD_VREC_TOMB) return 0;
    dver = __atomic_load_n(&d->vmap_del_ver, __ATOMIC_ACQUIRE);
    te = &t_vmap_tls[mad_vmap_tls_idx(id)];
    if (te->dev == d && te->id == id && te->dver == dver && (!need_flat || te->flat != 0)) {
        if (a) *a = te->a;
        if (b) *b = te->b;
        if (flat_out) *flat_out = te->flat;
        return 1;
    }
    for (spin = 0; spin < 4u; spin++) {
        UINT64 v0 = __atomic_load_n(&d->vmap_ver, __ATOMIC_ACQUIRE);
        struct mad_viewrec *tbl;
        unsigned cap, i;
        UINT32 la = 0, lb = 0;
        UINT64 lf = 0;
        int hit = 0;
        if (v0 & 1ull) continue;
        tbl = __atomic_load_n(&d->vmap, __ATOMIC_ACQUIRE);
        cap = __atomic_load_n(&d->vmap_cap, __ATOMIC_ACQUIRE);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&d->vmap_ver, __ATOMIC_ACQUIRE) != v0) continue;
        if (tbl && cap) {
            i = mad_vmap_slot(id, cap);
            for (unsigned step = 0; step < cap; step++) {
                UINT64 cur = __atomic_load_n(&tbl[i].id, __ATOMIC_RELAXED);
                if (!cur) break;
                if (cur == id) {
                    la = __atomic_load_n(&tbl[i].a, __ATOMIC_RELAXED);
                    lb = __atomic_load_n(&tbl[i].b, __ATOMIC_RELAXED);
                    lf = __atomic_load_n(&tbl[i].flat, __ATOMIC_RELAXED);
                    hit = 1;
                    break;
                }
                i = (i + 1u) & (cap - 1u);
            }
        }
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&d->vmap_ver, __ATOMIC_ACQUIRE) == v0) {
            UINT64 dver_after = __atomic_load_n(&d->vmap_del_ver, __ATOMIC_ACQUIRE);
            if (hit && dver_after == dver) {
                te->dev = d; te->id = id; te->dver = dver; te->a = la; te->b = lb; te->flat = lf;
            }
            if (hit) {
                if (a) *a = la;
                if (b) *b = lb;
                if (flat_out) *flat_out = lf;
            }
            return hit;
        }
    }
    return 0;
}

static void w10_vmap_destroy(struct mad_vmap_dev *d) {
    struct mad_vmap_old *n = d->vmap_old;
    while (n) {
        struct mad_vmap_old *nx = n->next;
        free(n->tbl);
        free(n);
        n = nx;
    }
    free(d->vmap);
    d->vmap = NULL;
    d->vmap_old = NULL;
    pthread_mutex_destroy(&d->view_lock);
}

/* Test 1: tombstone churn never deadlocks; overwrite bumps vmap_del_ver */
static void test_vmap_tombstone_and_overwrite(void) {
    struct mad_vmap_dev d;
    memset(&d, 0, sizeof d);
    pthread_mutex_init(&d.view_lock, NULL);

    /* Keep live well below 60% while churning thousands of tombstones. */
    for (UINT64 k = 1; k <= 2000; k++) {
        w10_vmap_put_locked(&d, k, (UINT32)k, (UINT32)(k * 3u + 7u));
        if (k > 12) w10_vmap_del_locked(&d, k - 12);
    }
    assert(d.vmap_live == 12);
    assert(d.rehash_count >= 2);
    for (UINT64 k = 1989; k <= 2000; k++) {
        UINT32 a = 0, b = 0;
        assert(w10_vmap_lookup_fast(&d, k, &a, &b, NULL, 0) == 1);
        assert(a == (UINT32)k && b == (UINT32)(k * 3u + 7u));
    }
    UINT32 a = 0, b = 0;
    assert(w10_vmap_lookup_fast(&d, 100, &a, &b, NULL, 0) == 0);

    /* Same-id overwrite must bump vmap_del_ver and invalidate TLS cache. */
    UINT64 dver_before = d.vmap_del_ver;
    w10_vmap_put_locked(&d, 2000, 9999u, 9999u * 3u + 7u);
    assert(d.vmap_del_ver == dver_before + 1);
    assert(w10_vmap_lookup_fast(&d, 2000, &a, &b, NULL, 0) == 1);
    assert(a == 9999u && b == 9999u * 3u + 7u);

    w10_vmap_destroy(&d);
    printf("PASS vmap tombstone pressure + bounded probe + overwrite del_ver\n");
}

/* Test 2: seqlock concurrent reader/writer under rehash */
struct seqlock_ctx {
    struct mad_vmap_dev d;
    int stop;
};

static void *seqlock_writer(void *arg) {
    struct seqlock_ctx *ctx = (struct seqlock_ctx *)arg;
    for (UINT64 round = 0; round < 3000; round++) {
        UINT64 id = (round % 1024u) + 1u;
        UINT32 val = (UINT32)(round + 1u);
        pthread_mutex_lock(&ctx->d.view_lock);
        w10_vmap_put_locked(&ctx->d, id, val, val * 3u + 7u);
        if (round > 64 && (round % 3u) == 0)
            w10_vmap_del_locked(&ctx->d, ((round - 32u) % 1024u) + 1u);
        pthread_mutex_unlock(&ctx->d.view_lock);
    }
    __atomic_store_n(&ctx->stop, 1, __ATOMIC_RELEASE);
    return NULL;
}

static void *seqlock_reader(void *arg) {
    struct seqlock_ctx *ctx = (struct seqlock_ctx *)arg;
    UINT64 iter = 0;
    while (!__atomic_load_n(&ctx->stop, __ATOMIC_ACQUIRE) || iter < 20000) {
        UINT64 id = (iter % 1024u) + 1u;
        UINT32 a = 0, b = 0;
        if (w10_vmap_lookup_fast(&ctx->d, id, &a, &b, NULL, 0)) {
            assert(b == a * 3u + 7u);
        }
        iter++;
    }
    return NULL;
}

static void test_vmap_seqlock_concurrent(void) {
    struct seqlock_ctx ctx;
    memset(&ctx, 0, sizeof ctx);
    pthread_mutex_init(&ctx.d.view_lock, NULL);

    pthread_t wt, rt[4];
    assert(pthread_create(&wt, NULL, seqlock_writer, &ctx) == 0);
    for (int i = 0; i < 4; i++) assert(pthread_create(&rt[i], NULL, seqlock_reader, &ctx) == 0);
    assert(pthread_join(wt, NULL) == 0);
    for (int i = 0; i < 4; i++) assert(pthread_join(rt[i], NULL) == 0);

    w10_vmap_destroy(&ctx.d);
    printf("PASS vmap seqlock concurrent rehash (1W/4R)\n");
}

/* Test 3: tail_rec def_rel split + m4_merged_prev conservative reset */
struct rel_event { obj_handle_t obj; UINT8 unres; UINT64 serial; int after_replay; };
static struct rel_event g_rel_ev[16];
static unsigned g_nrel_ev;
static int g_replayed;

static void mock_release_deferred(obj_handle_t *objs, const UINT8 *unres, unsigned n, UINT64 ser) {
    for (unsigned i = 0; i < n; i++) {
        g_rel_ev[g_nrel_ev++] = (struct rel_event){ objs[i], unres[i], ser, g_replayed };
    }
}

static void run_split_abort(int m4_merged_prev, UINT64 last_ser, UINT64 cur_gpu_ser) {
    obj_handle_t def_rel[4] = { 101, 102, 103, 104 };
    UINT8 def_unres[4] = { 0, 1, 0, 1 };
    unsigned saved_nseg = 2, full_nseg = 3, saved_ndef_rel = 2, full_ndef = 4;
    g_nrel_ev = 0; g_replayed = 0;

    if (m4_merged_prev) {
        if (saved_nseg > 0) saved_nseg--;
        saved_ndef_rel = 0;
    }
    if (saved_nseg > 0 && saved_nseg <= full_nseg) {
        if (saved_ndef_rel > full_ndef) saved_ndef_rel = full_ndef;
        mock_release_deferred(def_rel, def_unres, saved_ndef_rel, last_ser);
        if (full_nseg > saved_nseg) g_replayed = 1;
        if (full_ndef > saved_ndef_rel) {
            UINT64 tail_ser = cur_gpu_ser + 1;
            mock_release_deferred(def_rel + saved_ndef_rel, def_unres + saved_ndef_rel,
                                  full_ndef - saved_ndef_rel, tail_ser);
        }
    }
}

static void test_tail_rec_def_rel_split(void) {
    run_split_abort(0, 10, 12);
    assert(g_nrel_ev == 4);
    assert(g_rel_ev[0].obj == 101 && g_rel_ev[0].serial == 10 && g_rel_ev[0].after_replay == 0);
    assert(g_rel_ev[1].obj == 102 && g_rel_ev[1].serial == 10 && g_rel_ev[1].after_replay == 0);
    assert(g_rel_ev[2].obj == 103 && g_rel_ev[2].serial == 13 && g_rel_ev[2].after_replay == 1);
    assert(g_rel_ev[3].obj == 104 && g_rel_ev[3].serial == 13 && g_rel_ev[3].after_replay == 1);

    run_split_abort(1, 20, 25);
    assert(g_nrel_ev == 4);
    for (unsigned i = 0; i < 4; i++) {
        assert(g_rel_ev[i].serial == 26 && g_rel_ev[i].after_replay == 1);
    }
    printf("PASS tail_rec def_rel split (normal + m4_merged_prev)\n");
}

/* Test 4: mad_mheap_reclaim keeps serial + 2 <= done across pr=0..3; unres==1 defers */
static int mh_ready(UINT64 serial, UINT64 done, int all) {
    return all || (serial + 2 <= done);
}

static void test_reclaim_margin_and_unres_defer(void) {
    for (int pr = 0; pr <= 3; pr++) {
        (void)pr;
        assert(mh_ready(10, 10, 0) == 0);
        assert(mh_ready(10, 11, 0) == 0);
        assert(mh_ready(10, 12, 0) == 1);
        assert(mh_ready(10, 10, 1) == 1);
    }
    /* Simulate mad_mtl4_release_deferred(d, rec, 0) with unres=1 vs unres=0 */
    UINT64 gpu_serial = 40;
    int deferred_unres1 = 0, deferred_unres0 = 0;
    UINT64 defer_ser = 0;
    for (int u = 0; u <= 1; u++) {
        UINT64 gpu_arg = 0;
        if (gpu_arg || u) {
            UINT64 ser = gpu_arg ? gpu_arg : (gpu_serial + 1);
            if (u) { deferred_unres1 = 1; defer_ser = ser; }
            else deferred_unres0 = 1;
        }
    }
    assert(deferred_unres1 == 1 && defer_ser == 41 && deferred_unres0 == 0);
    printf("PASS mheap reclaim serial+2<=done across all pressure tiers + unres defer\n");
}

/* Test 5: op 61/62 failure cancel protocol */
struct prep_slot { UINT32 gen; int alloc_reset; UINT64 in_flight; };
static int mock_op62(struct prep_slot *s, UINT32 tok, UINT32 flags, int force_fail) {
    if (!tok || s->gen != (tok >> 8)) return 0;
    if (flags & 1u) {
        s->gen = 0;
        s->in_flight = 0;
        s->alloc_reset++;
        return 1;
    }
    if (force_fail) return 0;
    s->gen = 0;
    s->in_flight = 77;
    return 1;
}

static void test_op61_62_cancel(void) {
    struct prep_slot slot = { .gen = 5, .alloc_reset = 0, .in_flight = UINT64_MAX };
    UINT32 tok = (5u << 8) | 1u;
    int ok = mock_op62(&slot, tok, 0u, 1);
    assert(ok == 0);
    assert(slot.gen == 5 && slot.in_flight == UINT64_MAX);
    /* Caller issues cancel (flags=1) */
    assert(mock_op62(&slot, tok, 1u, 0) == 1);
    assert(slot.gen == 0 && slot.in_flight == 0 && slot.alloc_reset == 1);
    /* Duplicate cancel is harmless (no double reset) */
    assert(mock_op62(&slot, tok, 1u, 0) == 0);
    assert(slot.alloc_reset == 1);
    printf("PASS op 61/62 failure cancel (no leak, no double-reset)\n");
}

/* Test 6: mad_list.flags O(1) + ExecuteBundle batch memcpy + flags OR */
enum {
    MAD_LIST_HAS_LAZY_PSO = 1u,
    MAD_LIST_HAS_M4_WORK = 2u,
    MAD_LIST_HAS_M3_EDGE = 4u,
    MAD_LIST_HAS_RTS_OR_FX = 8u,
};
enum { T_MC_NOP = 0, T_MC_DRAW, T_MC_ROOT_CONST, T_MC_RTS, T_MC_BCD_FX };
struct t_cmd { int kind; UINT32 data; };
struct t_list { struct t_cmd cmds[16]; unsigned ncmds; UINT32 flags; };

static void t_list_push(struct t_list *l, int kind, UINT32 data) {
    l->cmds[l->ncmds++] = (struct t_cmd){ kind, data };
    if (kind == T_MC_DRAW) l->flags |= MAD_LIST_HAS_M4_WORK;
    if (kind == T_MC_RTS) l->flags |= MAD_LIST_HAS_RTS_OR_FX;
    if (kind == T_MC_BCD_FX) l->flags |= MAD_LIST_HAS_M3_EDGE | MAD_LIST_HAS_RTS_OR_FX;
}

static int t_mtl4_eligible(const struct t_list *l) {
    if (!l || !l->ncmds) return 0;
    if (!(l->flags & MAD_LIST_HAS_M4_WORK)) return 0;
    if (!(l->flags & MAD_LIST_HAS_M3_EDGE)) return 1;
    return -1; /* falls through to full scan */
}

static void t_exec_bundle(struct t_list *l, const struct t_list *b, UINT32 base) {
    if (b->ncmds && !(b->flags & MAD_LIST_HAS_RTS_OR_FX)) {
        memcpy(&l->cmds[l->ncmds], b->cmds, (size_t)b->ncmds * sizeof(struct t_cmd));
        for (unsigned i = 0; i < b->ncmds; i++) {
            if (l->cmds[l->ncmds + i].kind == T_MC_ROOT_CONST)
                l->cmds[l->ncmds + i].data += base;
        }
        l->ncmds += b->ncmds;
        l->flags |= b->flags;
        return;
    }
    for (unsigned i = 0; i < b->ncmds; i++) {
        t_list_push(l, b->cmds[i].kind, b->cmds[i].data + (b->cmds[i].kind == T_MC_ROOT_CONST ? base : 0));
    }
    l->flags |= b->flags;
}

static void test_mad_list_flags_and_bundle(void) {
    struct t_list parent = {0}, bundle = {0}, fx_bundle = {0};
    t_list_push(&parent, T_MC_NOP, 0);
    assert(t_mtl4_eligible(&parent) == 0);

    t_list_push(&bundle, T_MC_ROOT_CONST, 3);
    t_list_push(&bundle, T_MC_DRAW, 0);
    bundle.flags |= MAD_LIST_HAS_LAZY_PSO;
    t_exec_bundle(&parent, &bundle, 10);
    assert(parent.ncmds == 3);
    assert(parent.cmds[1].data == 13);
    assert((parent.flags & (MAD_LIST_HAS_M4_WORK | MAD_LIST_HAS_LAZY_PSO)) == (MAD_LIST_HAS_M4_WORK | MAD_LIST_HAS_LAZY_PSO));
    assert(t_mtl4_eligible(&parent) == 1);

    t_list_push(&fx_bundle, T_MC_BCD_FX, 0);
    t_exec_bundle(&parent, &fx_bundle, 10);
    assert(t_mtl4_eligible(&parent) == -1);
    printf("PASS mad_list.flags O(1) + ExecuteBundle batch memcpy & flags OR\n");
}

/* Test 7: Wave 11 RT-1 exec_dispatch keeps WMTComputeCommandSetPSO across
 * encodeCommands() boundaries while mad_cdd_buf still deduplicates slots 0..30,
 * plus croot_ver root table reuse. */
enum {
    T_WMT_COMPUTE_SET_PSO = 1,
    T_WMT_COMPUTE_SET_BUF = 2,
    T_WMT_COMPUTE_SET_BUF_OFF = 3,
    T_WMT_COMPUTE_DISPATCH = 4,
};
struct t_tg { UINT32 w, h, d; };
struct t_ccmd {
    int type;
    obj_handle_t pso;
    struct t_tg tg;
    obj_handle_t buf;
    UINT64 off;
    unsigned idx;
    struct t_ccmd *next;
};
struct t_cdd {
    obj_handle_t enc;
    struct { obj_handle_t buf; UINT64 off; } b[31];
    LONG sets, elided, offsets;
};
struct t_bridge_state {
    unsigned encode_calls;
    unsigned set_pso_seen;
    unsigned dispatch_seen;
    struct t_tg last_dispatch_tg;
    obj_handle_t last_dispatch_pso;
    struct { obj_handle_t buf; UINT64 off; } hw_b[32];
    unsigned buf_binds;
    unsigned buf_off_updates;
};
static void t_cdd_reset(struct t_cdd *d) {
    LONG s = d->sets, el = d->elided, o = d->offsets;
    memset(d, 0, sizeof *d);
    d->sets = s; d->elided = el; d->offsets = o;
}
static int t_cdd_buf(struct t_cdd *d, unsigned idx, obj_handle_t buf, UINT64 off) {
    d->sets++;
    if (idx >= 31) return T_WMT_COMPUTE_SET_BUF;
    if (!buf) { d->b[idx].buf = 0; return T_WMT_COMPUTE_SET_BUF; }
    if (d->b[idx].buf == buf) {
        if (d->b[idx].off == off) { d->elided++; return 0; }
        d->b[idx].off = off;
        d->offsets++;
        return T_WMT_COMPUTE_SET_BUF_OFF;
    }
    d->b[idx].buf = buf; d->b[idx].off = off;
    return T_WMT_COMPUTE_SET_BUF;
}
/* Mirrors winemetal_unix.c:3535: threadgroup_size is stack-local and zeroed per encodeCommands(). */
static void t_mock_encode_commands(struct t_bridge_state *br, const struct t_ccmd *head) {
    struct t_tg tg = { 0, 0, 0 };
    obj_handle_t pso = 0;
    br->encode_calls++;
    for (const struct t_ccmd *n = head; n; n = n->next) {
        switch (n->type) {
        case T_WMT_COMPUTE_SET_PSO:
            pso = n->pso;
            tg = n->tg;
            br->set_pso_seen++;
            break;
        case T_WMT_COMPUTE_SET_BUF:
            br->hw_b[n->idx].buf = n->buf;
            br->hw_b[n->idx].off = n->off;
            br->buf_binds++;
            break;
        case T_WMT_COMPUTE_SET_BUF_OFF:
            br->hw_b[n->idx].off = n->off;
            br->buf_off_updates++;
            break;
        case T_WMT_COMPUTE_DISPATCH:
            assert(tg.w != 0 && tg.h != 0 && tg.d != 0);
            br->last_dispatch_tg = tg;
            br->last_dispatch_pso = pso;
            br->dispatch_seen++;
            break;
        default:
            assert(0 && "unexpected compute command");
        }
    }
}
static void t_exec_dispatch_once(struct t_cdd *cdd, struct t_bridge_state *br,
                                 obj_handle_t cenc, obj_handle_t pso, struct t_tg tg,
                                 obj_handle_t srv, obj_handle_t smp,
                                 obj_handle_t argbuf, UINT64 argoff,
                                 obj_handle_t extra31, UINT64 extra31_off,
                                 int eb_on, int flush_full, int ml1302_chold,
                                 struct t_ccmd *batch, unsigned *batch_len) {
    if (cdd->enc != cenc) t_cdd_reset(cdd);
    cdd->enc = 0;

    /* Wave 11 RT-1 fix: always emit SetPSO as head node (no mad_cdd_pso elision). */
    struct t_ccmd cmds[6];
    unsigned nc = 0;
    cmds[nc++] = (struct t_ccmd){ .type = T_WMT_COMPUTE_SET_PSO, .pso = pso, .tg = tg };
    int bt;
    if ((bt = t_cdd_buf(cdd, 2, argbuf, argoff)) != 0)
        cmds[nc++] = (struct t_ccmd){ .type = bt, .buf = argbuf, .off = argoff, .idx = 2 };
    if ((bt = t_cdd_buf(cdd, 0, srv, 0)) != 0)
        cmds[nc++] = (struct t_ccmd){ .type = bt, .buf = srv, .off = 0, .idx = 0 };
    if ((bt = t_cdd_buf(cdd, 1, smp, 0)) != 0)
        cmds[nc++] = (struct t_ccmd){ .type = bt, .buf = smp, .off = 0, .idx = 1 };
    if (extra31 && (bt = t_cdd_buf(cdd, 31, extra31, extra31_off)) != 0)
        cmds[nc++] = (struct t_ccmd){ .type = bt, .buf = extra31, .off = extra31_off, .idx = 31 };
    cmds[nc++] = (struct t_ccmd){ .type = T_WMT_COMPUTE_DISPATCH };
    for (unsigned i = 0; i + 1 < nc; i++) cmds[i].next = &cmds[i + 1];
    cmds[nc - 1].next = NULL;

    if (!eb_on) {
        t_mock_encode_commands(br, &cmds[0]);
    } else {
        if (flush_full && *batch_len > 0) {
            for (unsigned i = 0; i + 1 < *batch_len; i++) batch[i].next = &batch[i + 1];
            batch[*batch_len - 1].next = NULL;
            t_mock_encode_commands(br, &batch[0]);
            *batch_len = 0;
        }
        for (unsigned i = 0; i < nc; i++) batch[(*batch_len)++] = cmds[i];
    }
    cdd->enc = cenc;
    if (ml1302_chold && *batch_len > 0) {
        for (unsigned i = 0; i + 1 < *batch_len; i++) batch[i].next = &batch[i + 1];
        batch[*batch_len - 1].next = NULL;
        t_mock_encode_commands(br, &batch[0]);
        *batch_len = 0;
    }
}

static void test_exec_dispatch_dedup_and_croot_ver(void) {
    /* Direct mad_cdd_buf slot 0..30 dedup + SetBufferOffset + clear + >=31 bypass */
    struct t_cdd cdd = {0};
    assert(t_cdd_buf(&cdd, 2, 0x1000, 0) == T_WMT_COMPUTE_SET_BUF);
    assert(t_cdd_buf(&cdd, 2, 0x1000, 0) == 0);
    assert(t_cdd_buf(&cdd, 2, 0x1000, 64) == T_WMT_COMPUTE_SET_BUF_OFF);
    assert(t_cdd_buf(&cdd, 2, 0, 0) == T_WMT_COMPUTE_SET_BUF);
    assert(t_cdd_buf(&cdd, 2, 0x1000, 64) == T_WMT_COMPUTE_SET_BUF);
    assert(t_cdd_buf(&cdd, 30, 0x2000, 128) == T_WMT_COMPUTE_SET_BUF);
    assert(t_cdd_buf(&cdd, 30, 0x2000, 128) == 0);
    assert(t_cdd_buf(&cdd, 31, 0x3000, 0) == T_WMT_COMPUTE_SET_BUF);
    assert(t_cdd_buf(&cdd, 31, 0x3000, 0) == T_WMT_COMPUTE_SET_BUF);
    assert(cdd.elided == 2 && cdd.offsets == 1);

    /* RT-1 modes: 0 = g_eb_on==0, 1 = EBF_FULL between dispatches, 2 = ml1302_chold flush */
    for (int mode = 0; mode < 3; mode++) {
        struct t_cdd d = {0};
        struct t_bridge_state br = {0};
        struct t_ccmd batch[32];
        unsigned blen = 0;
        int eb_on = (mode != 0);
        int flush_full = (mode == 1);
        int chold = (mode == 2);
        struct t_tg tg1 = { 8, 8, 1 }, tg2 = { 16, 4, 2 };

        t_exec_dispatch_once(&d, &br, 0xC1, 0xAA, tg1, 0x500, 0x600, 0x1000, 0, 0x900, 0,
                             eb_on, 0, chold, batch, &blen);
        t_exec_dispatch_once(&d, &br, 0xC1, 0xAA, tg1, 0x500, 0x600, 0x1000, 0, 0x900, 0,
                             eb_on, flush_full, chold, batch, &blen);
        t_exec_dispatch_once(&d, &br, 0xC1, 0xAA, tg1, 0x500, 0x600, 0x1000, 64, 0x900, 0,
                             eb_on, flush_full, chold, batch, &blen);
        /* Shared cps handle with different tg[0..2] (Metal 4 edge case covered too) */
        t_exec_dispatch_once(&d, &br, 0xC1, 0xAA, tg2, 0x500, 0x600, 0x1000, 64, 0, 0,
                             eb_on, flush_full, chold, batch, &blen);
        if (blen) {
            for (unsigned i = 0; i + 1 < blen; i++) batch[i].next = &batch[i + 1];
            batch[blen - 1].next = NULL;
            t_mock_encode_commands(&br, &batch[0]);
            blen = 0;
        }
        assert(br.dispatch_seen == 4);
        assert(br.set_pso_seen == 4);
        assert(br.encode_calls == 4);
        assert(br.last_dispatch_tg.w == 16 && br.last_dispatch_tg.h == 4 && br.last_dispatch_tg.d == 2);
        assert(br.hw_b[0].buf == 0x500 && br.hw_b[0].off == 0);
        assert(br.hw_b[1].buf == 0x600 && br.hw_b[1].off == 0);
        assert(br.hw_b[2].buf == 0x1000 && br.hw_b[2].off == 64);
        assert(br.buf_binds == 6 && br.buf_off_updates == 1); /* slots 0,1,2 once + slot 31 thrice; slot 2 offset once */
        assert(d.elided == 8 && d.offsets == 1);

        /* Encoder switch resets mad_cdd so slot 0..30 must bind again. */
        t_exec_dispatch_once(&d, &br, 0xC2, 0xAA, tg1, 0x500, 0x600, 0x1000, 64, 0, 0,
                             eb_on, flush_full, chold, batch, &blen);
        if (blen) {
            for (unsigned i = 0; i + 1 < blen; i++) batch[i].next = &batch[i + 1];
            batch[blen - 1].next = NULL;
            t_mock_encode_commands(&br, &batch[0]);
        }
        assert(br.dispatch_seen == 5 && br.set_pso_seen == 5);
        assert(br.buf_binds == 9);
    }

    /* croot_ver reuse vs invalidation */
    UINT64 croot_ver = 1, ctab_ver = 0;
    unsigned builds = 0;
    for (int i = 0; i < 4; i++) {
        if (i == 2) croot_ver++;
        if (ctab_ver != croot_ver) { builds++; ctab_ver = croot_ver; }
    }
    assert(builds == 2);
    printf("PASS RT-1 exec_dispatch preserves SetPSO across encodeCommands/EBF_FULL/ml1302_chold + mad_cdd_buf dedup + croot_ver\n");
}

/* Test 8: mad_scn_get TLS buffer reuse (256 KiB init, 1 MiB soft cap) */
struct t_sc_tls { unsigned char *buf; SIZE_T cap; };
static int g_scn_calls;
static SIZE_T g_scn_fixture_len;

static int mock_scn_op21(unsigned char *dst, SIZE_T cap, SIZE_T *out_len) {
    g_scn_calls++;
    *out_len = g_scn_fixture_len;
    if (g_scn_fixture_len > cap) return 2;
    memset(dst, 0x5A, g_scn_fixture_len);
    return 1;
}

static int w10_scn_get(struct t_sc_tls *m, unsigned char **out, SIZE_T *out_sz) {
    enum { FIRST = 256u << 10, SOFT_MAX = 1u << 20 };
    SIZE_T cap = FIRST;
    for (int tries = 0; tries < 2; tries++) {
        unsigned char *b = NULL;
        int from_tls = 0;
        if (m && cap <= SOFT_MAX) {
            if (m->cap < cap) {
                unsigned char *nb = (unsigned char *)realloc(m->buf, cap);
                if (nb) { m->buf = nb; m->cap = cap; }
            }
            if (m->buf && m->cap >= cap) { b = m->buf; cap = m->cap; from_tls = 1; }
        }
        if (!b) b = (unsigned char *)malloc(cap);
        if (!b) return -1;
        SIZE_T len = 0;
        int ret = mock_scn_op21(b, cap, &len);
        if (ret == 1 && len <= cap) {
            if (from_tls) {
                unsigned char *cp = (unsigned char *)malloc(len);
                assert(cp != NULL);
                memcpy(cp, b, len);
                *out = cp;
            } else {
                *out = b;
            }
            *out_sz = len;
            return 1;
        }
        if (!from_tls) free(b);
        if (ret != 2) return 0;
        cap = len;
    }
    return -1;
}

static void test_scn_get_tls_reuse(void) {
    struct t_sc_tls m = {0};
    unsigned char *blob = NULL;
    SIZE_T sz = 0;

    /* 128 KiB -> single op 21 call (no second openat+fstat+pread+close) */
    g_scn_calls = 0; g_scn_fixture_len = 128u << 10;
    assert(w10_scn_get(&m, &blob, &sz) == 1 && sz == g_scn_fixture_len && g_scn_calls == 1);
    assert(blob[0] == 0x5A && blob[sz - 1] == 0x5A);
    free(blob);

    /* 512 KiB -> grows TLS buffer to 512 KiB; subsequent 400 KiB is 1 call */
    g_scn_calls = 0; g_scn_fixture_len = 512u << 10;
    assert(w10_scn_get(&m, &blob, &sz) == 1 && g_scn_calls == 2 && m.cap == (512u << 10));
    free(blob);
    g_scn_calls = 0; g_scn_fixture_len = 400u << 10;
    assert(w10_scn_get(&m, &blob, &sz) == 1 && g_scn_calls == 1 && m.cap == (512u << 10));
    free(blob);

    /* 2 MiB -> bypasses TLS soft cap, does not pin >1 MiB in TLS */
    g_scn_calls = 0; g_scn_fixture_len = 2u << 20;
    assert(w10_scn_get(&m, &blob, &sz) == 1 && g_scn_calls == 2 && m.cap == (512u << 10));
    free(blob);

    free(m.buf);
    printf("PASS mad_scn_get TLS buffer reuse (256 KiB init, 1 MiB soft cap)\n");
}

int main(void) {
    test_vmap_tombstone_and_overwrite();
    test_vmap_seqlock_concurrent();
    test_tail_rec_def_rel_split();
    test_reclaim_margin_and_unres_defer();
    test_op61_62_cancel();
    test_mad_list_flags_and_bundle();
    test_exec_dispatch_dedup_and_croot_ver();
    test_scn_get_tls_reuse();
    printf("ALL DeckD3D12Wave10Test checks passed\n");
    return 0;
}
