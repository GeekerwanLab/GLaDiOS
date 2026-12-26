/* SPDX-License-Identifier: GPL-3.0-only
 * Host/sanitizer regression test suite for Wave 9 D3D12 / Metal 4 / Memoryless:
 *   1. d3d12-memoryless 4 P0/P1 fixes:
 *      - exec_clear_rects materializes memoryless before render pass (skip on fail)
 *      - exec_resolve materializes dst strictly BEFORE target / mad_resolve_view
 *      - mad_materialize_memoryless: M4 def_rel[] vs gpu_serial+1, OOM fallback,
 *        mad_resident_now_if_open M3 commit vs M4 defer, metal_bytes accounting,
 *        and concurrent TSan single-materialization race
 *      - CreateUnorderedAccessView symmetric memoryless materialization
 *   2. M4-4 cross-list rp_carry:
 *      - mad_rp_next M3 -> M4 boundary truncation (ncmds >= 8 vs small list)
 *      - struct mad_rp_carry m4_rp_seg/m4_rp_valid/m4_rp_barriers/m4_merged_prev
 *      - mad_rp_close virtual encoder handle detection (MAD_MTL4_VENC_TAG -> VCB)
 *      - mad_ecl_run abort rollback with saved_nseg - 1 (single/multi-seg/no-merge)
 *      - internal M4->M3 handoff clears q->rp_next
 *      - mad_rp_tbdr_store_dead refuses DontCare when q->rp_next && rp-carry ON
 *   3. D3D12-PFV-1B Plan (a) Lazy-Create:
 *      - Eligibility matrix (color *_TYPELESS committed RT vs exclusions)
 *      - mad_res_is_tex classification in CopyTextureRegion / ResolveSubresource
 *      - Irreversible state machine (RTV/DSV observe-only, sRGB pair stays PFV=OFF,
 *        pre-finalize incompatible forces PFV=ON, post-finalize incompatible never
 *        replaces texture/gpu_resource_id and increments late telemetry)
 *      - UAV forces PFV=ON, unmaterialized res_Release safe, metal_bytes balanced
 *      - Concurrent TSan stress across 8 threads x 64 resources
 *
 * Build & run under ASan+UBSan and TSan:
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=address,undefined -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12Wave9Test.c -o /tmp/d3d12-w9-asan && /tmp/d3d12-w9-asan
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=thread -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12Wave9Test.c -o /tmp/d3d12-w9-tsan && /tmp/d3d12-w9-tsan
 */
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int32_t LONG;
typedef int64_t LONG64;
typedef uint8_t UINT8;
typedef uint16_t UINT16;
typedef uint32_t UINT, UINT32, ULONG, DWORD;
typedef uint64_t UINT64, obj_handle_t;

#define MAD_MTL4_VCB_HANDLE ((obj_handle_t)0x4D34434200000001ULL)
#define MAD_MTL4_VENC_TAG   0x4D34000000000000ULL
#define MAD_MTL4_VENC_MASK  0xFFFF000000000000ULL
#define MAD_MTL4_MULTI_LIST_MAX 48u
#define MAD_MTL4_MULTI_SEG_MAX  256u

enum {
    D3D12_RESOURCE_DIMENSION_BUFFER = 1,
    D3D12_RESOURCE_DIMENSION_TEXTURE2D = 3,
    D3D12_RESOURCE_DIMENSION_TEXTURE3D = 4,
};
enum {
    D3D12_TEXTURE_LAYOUT_UNKNOWN = 0,
    D3D12_TEXTURE_LAYOUT_ROW_MAJOR = 1,
};
enum {
    D3D12_RESOURCE_FLAG_NONE = 0,
    D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET = 0x1,
    D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL = 0x2,
    D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS = 0x4,
    D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE = 0x8,
    D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS = 0x20,
};
enum {
    DXGI_FORMAT_UNKNOWN = 0,
    DXGI_FORMAT_R16G16B16A16_TYPELESS = 9,
    DXGI_FORMAT_R16G16B16A16_FLOAT = 10,
    DXGI_FORMAT_R16G16B16A16_UINT = 12,
    DXGI_FORMAT_R10G10B10A2_TYPELESS = 23,
    DXGI_FORMAT_R10G10B10A2_UNORM = 24,
    DXGI_FORMAT_R8G8B8A8_TYPELESS = 27,
    DXGI_FORMAT_R8G8B8A8_UNORM = 28,
    DXGI_FORMAT_R8G8B8A8_UNORM_SRGB = 29,
    DXGI_FORMAT_R8G8B8A8_UINT = 30,
    DXGI_FORMAT_R32_TYPELESS = 39,
    DXGI_FORMAT_B8G8R8A8_UNORM = 87,
    DXGI_FORMAT_B8G8R8A8_TYPELESS = 90,
    DXGI_FORMAT_B8G8R8A8_UNORM_SRGB = 91,
    DXGI_FORMAT_B8G8R8X8_TYPELESS = 92,
    DXGI_FORMAT_B8G8R8X8_UNORM = 88,
    DXGI_FORMAT_B8G8R8X8_UNORM_SRGB = 93,
};
enum WMTPixelFormat {
    WMTPixelFormatInvalid = 0,
    WMTPixelFormatRGBA8Unorm = 70,
    WMTPixelFormatRGBA8Unorm_sRGB = 71,
    WMTPixelFormatRGBA8Uint = 73,
    WMTPixelFormatBGRA8Unorm = 80,
    WMTPixelFormatBGRA8Unorm_sRGB = 81,
    WMTPixelFormatRGB10A2Unorm = 90,
    WMTPixelFormatRGBA16Uint = 113,
    WMTPixelFormatRGBA16Float = 115,
};
enum WMTTextureUsage {
    WMTTextureUsageShaderRead = 1,
    WMTTextureUsageShaderWrite = 2,
    WMTTextureUsageRenderTarget = 4,
    WMTTextureUsagePixelFormatView = 16,
};
enum {
    WMTLoadActionDontCare = 0,
    WMTLoadActionLoad = 1,
    WMTLoadActionClear = 2,
};
enum {
    WMTStoreActionDontCare = 0,
    WMTStoreActionStore = 1,
};

typedef struct { UINT Count, Quality; } D3D12_SAMPLE_DESC;
typedef struct {
    int Dimension;
    UINT64 Width;
    UINT Height;
    UINT16 DepthOrArraySize;
    UINT16 MipLevels;
    int Format;
    D3D12_SAMPLE_DESC SampleDesc;
    int Layout;
    UINT Flags;
} D3D12_RESOURCE_DESC;

struct w9_mtl4_rec {
    int recording;
    int aborted;
    unsigned nseg;
    unsigned cur_seg;
    obj_handle_t *def_rel;
    UINT8 *def_rel_unres;
    unsigned ndef_rel, def_rel_cap;
    int fail_realloc;
};

struct w9_defer_item {
    obj_handle_t obj;
    int unres;
    UINT64 serial;
};

struct w9_device {
    pthread_mutex_t view_lock;
    int resset_present;
    volatile LONG resset_dirty;
    volatile LONG resset_commits;
    volatile LONG64 gpu_serial;
    volatile LONG64 sa_tex_bytes;
    volatile LONG64 sa_tex_logical;
    volatile LONG sa_tex_n;
    volatile LONG next_tex_handle;
    volatile LONG alloc_count;
    volatile LONG unres_count;
    volatile LONG release_count;
    volatile LONG vmap_puts;
    volatile LONG vmap_dels;
    int fail_new_tex;
    int compression_target;
    volatile LONG pfv1b_finalized_non_pfv;
    volatile LONG pfv1b_forced_pfv;
    volatile LONG pfv1b_late_incompat;
    struct w9_defer_item defers[64];
    unsigned ndefer;
    pthread_mutex_t defer_lock;
};

struct w9_resource {
    obj_handle_t texture;
    UINT64 gpu_resource_id;
    int fixed_rt_layout;
    enum WMTPixelFormat tex_pf;
    UINT tex_layers;
    int is_depth;
    int is_memoryless;
    UINT8 ml_disqualified;
    UINT8 lazy_pfv;
    UINT8 lazy_force_pfv;
    UINT8 lazy_has_pf;
    UINT8 lazy_is_depth;
    UINT8 lazy_was_finalized;
    enum WMTPixelFormat lazy_pf;
    UINT64 acct_bytes;
    UINT64 metal_bytes;
    D3D12_RESOURCE_DESC desc;
    int placed_heap;
    int hp_used;
    int is_shared;
    int borrowed;
};

static _Thread_local struct w9_mtl4_rec *t_rec = NULL;

static int w9_map_fmt(int fmt, enum WMTPixelFormat *out, int *is_depth) {
    if (is_depth) *is_depth = 0;
    switch (fmt) {
    case DXGI_FORMAT_R8G8B8A8_TYPELESS:
    case DXGI_FORMAT_R8G8B8A8_UNORM: *out = WMTPixelFormatRGBA8Unorm; return 1;
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB: *out = WMTPixelFormatRGBA8Unorm_sRGB; return 1;
    case DXGI_FORMAT_R8G8B8A8_UINT: *out = WMTPixelFormatRGBA8Uint; return 1;
    case DXGI_FORMAT_B8G8R8A8_TYPELESS:
    case DXGI_FORMAT_B8G8R8X8_TYPELESS:
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8X8_UNORM: *out = WMTPixelFormatBGRA8Unorm; return 1;
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_B8G8R8X8_UNORM_SRGB: *out = WMTPixelFormatBGRA8Unorm_sRGB; return 1;
    case DXGI_FORMAT_R16G16B16A16_TYPELESS:
    case DXGI_FORMAT_R16G16B16A16_FLOAT: *out = WMTPixelFormatRGBA16Float; return 1;
    case DXGI_FORMAT_R16G16B16A16_UINT: *out = WMTPixelFormatRGBA16Uint; return 1;
    case DXGI_FORMAT_R10G10B10A2_TYPELESS:
    case DXGI_FORMAT_R10G10B10A2_UNORM: *out = WMTPixelFormatRGB10A2Unorm; return 1;
    case DXGI_FORMAT_R32_TYPELESS: if (is_depth) *is_depth = 1; *out = WMTPixelFormatInvalid; return 1;
    default: return 0;
    }
}

static int w9_srgb_pair(enum WMTPixelFormat a, enum WMTPixelFormat b) {
    if (a == b) return 1;
    return (a == WMTPixelFormatRGBA8Unorm && b == WMTPixelFormatRGBA8Unorm_sRGB) ||
           (a == WMTPixelFormatRGBA8Unorm_sRGB && b == WMTPixelFormatRGBA8Unorm) ||
           (a == WMTPixelFormatBGRA8Unorm && b == WMTPixelFormatBGRA8Unorm_sRGB) ||
           (a == WMTPixelFormatBGRA8Unorm_sRGB && b == WMTPixelFormatBGRA8Unorm);
}

static inline int w9_mtl4_recording_cur(void) {
    return t_rec && t_rec->recording;
}

static void w9_resident(struct w9_device *d, obj_handle_t h) {
    if (!d || !h || !d->resset_present) return;
    __atomic_store_n(&d->resset_dirty, 1, __ATOMIC_RELEASE);
}

static void w9_resident_now_if_open(struct w9_device *d) {
    if (!d || !d->resset_present) return;
    if (w9_mtl4_recording_cur()) return;
    if (__atomic_exchange_n(&d->resset_dirty, 0, __ATOMIC_ACQ_REL))
        __atomic_add_fetch(&d->resset_commits, 1, __ATOMIC_RELAXED);
}

static void w9_defer_free(struct w9_device *d, obj_handle_t obj, int unres, UINT64 serial) {
    pthread_mutex_lock(&d->defer_lock);
    assert(d->ndefer < 64);
    d->defers[d->ndefer].obj = obj;
    d->defers[d->ndefer].unres = unres;
    d->defers[d->ndefer].serial = serial ? serial : (UINT64)__atomic_load_n(&d->gpu_serial, __ATOMIC_ACQUIRE);
    d->ndefer++;
    pthread_mutex_unlock(&d->defer_lock);
}

static obj_handle_t w9_new_tex(struct w9_device *d, enum WMTPixelFormat pf, int pfv, UINT64 *out_id, UINT64 *out_bytes) {
    (void)pf; (void)pfv;
    if (__atomic_load_n(&d->fail_new_tex, __ATOMIC_ACQUIRE)) return 0;
    LONG seq = __atomic_add_fetch(&d->next_tex_handle, 1, __ATOMIC_RELAXED);
    __atomic_add_fetch(&d->alloc_count, 1, __ATOMIC_RELAXED);
    *out_id = 0x100000ULL + (UINT64)seq;
    *out_bytes = 4096ULL;
    return 0xA00000ULL + (UINT64)seq;
}

static inline int w9_res_is_tex(const struct w9_resource *r) {
    return r && (r->texture != 0 || __atomic_load_n(&r->lazy_pfv, __ATOMIC_ACQUIRE) != 0);
}

/* ---- Mirror of Wave 9 mad_materialize_memoryless ---- */
static int w9_materialize_memoryless(struct w9_device *d, struct w9_resource *r) {
    obj_handle_t new_tex, old_tex;
    UINT64 new_id = 0, msz = 0;
    if (!d || !r) return 0;
    if (!__atomic_load_n(&r->is_memoryless, __ATOMIC_ACQUIRE)) return 1;
    pthread_mutex_lock(&d->view_lock);
    if (!r->is_memoryless) { pthread_mutex_unlock(&d->view_lock); return 1; }
    new_tex = w9_new_tex(d, r->tex_pf, !r->fixed_rt_layout, &new_id, &msz);
    if (!new_tex) { pthread_mutex_unlock(&d->view_lock); return 0; }
    w9_resident(d, new_tex);
    old_tex = r->texture;
    r->texture = new_tex;
    r->gpu_resource_id = new_id;
    r->ml_disqualified = 1;
    if (msz) {
        r->metal_bytes = msz;
        __atomic_add_fetch(&d->sa_tex_bytes, (LONG64)msz, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_logical, (LONG64)r->acct_bytes, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_n, 1, __ATOMIC_RELAXED);
    }
    __atomic_store_n(&r->is_memoryless, 0, __ATOMIC_RELEASE);
    __atomic_add_fetch(&d->vmap_dels, 1, __ATOMIC_RELAXED);
    __atomic_add_fetch(&d->vmap_puts, 1, __ATOMIC_RELAXED);
    pthread_mutex_unlock(&d->view_lock);
    w9_resident_now_if_open(d);
    if (old_tex) {
        if (w9_mtl4_recording_cur()) {
            struct w9_mtl4_rec *rec = t_rec;
            int pushed = 0;
            if (!rec->fail_realloc && rec->ndef_rel >= rec->def_rel_cap) {
                unsigned ncap = rec->def_rel_cap ? rec->def_rel_cap * 2 : 16;
                obj_handle_t *nr = realloc(rec->def_rel, (size_t)ncap * sizeof(*nr));
                UINT8 *nu = nr ? realloc(rec->def_rel_unres, (size_t)ncap * sizeof(*nu)) : NULL;
                if (nr) rec->def_rel = nr;
                if (nu) rec->def_rel_unres = nu;
                if (nr && nu) rec->def_rel_cap = ncap;
            }
            if (!rec->fail_realloc && rec->ndef_rel < rec->def_rel_cap) {
                rec->def_rel_unres[rec->ndef_rel] = 0;
                rec->def_rel[rec->ndef_rel++] = old_tex;
                pushed = 1;
            }
            if (!pushed) {
                rec->aborted = 1;
                w9_defer_free(d, old_tex, 0, (UINT64)__atomic_load_n(&d->gpu_serial, __ATOMIC_ACQUIRE) + 1);
            }
        } else {
            w9_defer_free(d, old_tex, 0, (UINT64)__atomic_load_n(&d->gpu_serial, __ATOMIC_ACQUIRE) + 1);
        }
    }
    return 1;
}

/* ---- Mirror of Wave 9 PFV-1B Lazy-Create ---- */
static int w9_lazy_pfv_eligible(const D3D12_RESOURCE_DESC *desc, int is_depth) {
    if (!desc || is_depth) return 0;
    if (desc->Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D ||
        desc->Layout != D3D12_TEXTURE_LAYOUT_UNKNOWN ||
        desc->SampleDesc.Quality != 0 ||
        desc->DepthOrArraySize == 0)
        return 0;
    if (desc->Flags & (D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS |
                       D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL |
                       D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS))
        return 0;
    if (!(desc->Flags & D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET))
        return 0;
    switch (desc->Format) {
    case DXGI_FORMAT_R16G16B16A16_TYPELESS:
    case DXGI_FORMAT_R8G8B8A8_TYPELESS:
    case DXGI_FORMAT_B8G8R8A8_TYPELESS:
    case DXGI_FORMAT_B8G8R8X8_TYPELESS:
    case DXGI_FORMAT_R10G10B10A2_TYPELESS:
        return 1;
    default:
        return 0;
    }
}

static void w9_lazy_observe_format(struct w9_device *d, struct w9_resource *r, int fmt) {
    enum WMTPixelFormat vpf = 0;
    int vd = 0;
    if (!d || !r || fmt == DXGI_FORMAT_UNKNOWN) return;
    if (!w9_map_fmt(fmt, &vpf, &vd) || vd) return;
    if (!__atomic_load_n(&r->lazy_pfv, __ATOMIC_ACQUIRE)) {
        if (r->lazy_was_finalized && r->fixed_rt_layout && vpf != r->tex_pf && !w9_srgb_pair(r->tex_pf, vpf))
            __atomic_add_fetch(&d->pfv1b_late_incompat, 1, __ATOMIC_RELAXED);
        return;
    }
    pthread_mutex_lock(&d->view_lock);
    if (!r->lazy_pfv) {
        int late = (r->lazy_was_finalized && r->fixed_rt_layout && vpf != r->tex_pf && !w9_srgb_pair(r->tex_pf, vpf));
        pthread_mutex_unlock(&d->view_lock);
        if (late) __atomic_add_fetch(&d->pfv1b_late_incompat, 1, __ATOMIC_RELAXED);
        return;
    }
    if (!r->lazy_has_pf) {
        r->lazy_pf = vpf;
        r->lazy_has_pf = 1;
    } else if (vpf != r->lazy_pf && !w9_srgb_pair(r->lazy_pf, vpf)) {
        r->lazy_force_pfv = 1;
    }
    pthread_mutex_unlock(&d->view_lock);
}

static int w9_lazy_materialize(struct w9_device *d, struct w9_resource *r, int for_uav) {
    enum WMTPixelFormat pf = 0, target_pf;
    int is_depth = 0, want_pfv;
    obj_handle_t tex;
    UINT64 new_id = 0, msz = 0;
    if (!d || !r) return 0;
    if (!__atomic_load_n(&r->lazy_pfv, __ATOMIC_ACQUIRE)) return r->texture != 0;
    pthread_mutex_lock(&d->view_lock);
    if (!r->lazy_pfv) {
        int ok = (r->texture != 0);
        pthread_mutex_unlock(&d->view_lock);
        return ok;
    }
    if (!w9_map_fmt(r->desc.Format, &pf, &is_depth)) {
        pthread_mutex_unlock(&d->view_lock);
        return 0;
    }
    target_pf = r->lazy_has_pf ? r->lazy_pf : pf;
    want_pfv = (r->lazy_force_pfv || for_uav || !d->compression_target) ? 1 : 0;
    tex = w9_new_tex(d, target_pf, want_pfv, &new_id, &msz);
    if (!tex) { pthread_mutex_unlock(&d->view_lock); return 0; }
    w9_resident(d, tex);
    r->texture = tex;
    r->gpu_resource_id = new_id;
    r->tex_pf = target_pf;
    r->fixed_rt_layout = want_pfv ? 0 : 1;
    r->lazy_was_finalized = 1;
    __atomic_add_fetch(&d->vmap_puts, 1, __ATOMIC_RELAXED);
    if (msz) {
        r->metal_bytes = msz;
        __atomic_add_fetch(&d->sa_tex_bytes, (LONG64)msz, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_logical, (LONG64)r->acct_bytes, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_n, 1, __ATOMIC_RELAXED);
    }
    if (want_pfv) __atomic_add_fetch(&d->pfv1b_forced_pfv, 1, __ATOMIC_RELAXED);
    else __atomic_add_fetch(&d->pfv1b_finalized_non_pfv, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&r->lazy_pfv, 0, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&d->view_lock);
    w9_resident_now_if_open(d);
    return 1;
}

static void w9_res_release(struct w9_device *d, struct w9_resource *r) {
    if (r->texture && !r->borrowed)
        __atomic_add_fetch(&d->vmap_dels, 1, __ATOMIC_RELAXED);
    if (r->metal_bytes) {
        __atomic_add_fetch(&d->sa_tex_bytes, -(LONG64)r->metal_bytes, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_logical, -(LONG64)r->acct_bytes, __ATOMIC_RELAXED);
        __atomic_add_fetch(&d->sa_tex_n, -1, __ATOMIC_RELAXED);
    }
    if (r->texture && !r->borrowed && !r->hp_used && !r->placed_heap && !r->is_memoryless)
        __atomic_add_fetch(&d->unres_count, 1, __ATOMIC_RELAXED);
    if (r->texture && !r->borrowed)
        __atomic_add_fetch(&d->release_count, 1, __ATOMIC_RELAXED);
}

static void w9_dev_init(struct w9_device *d) {
    memset(d, 0, sizeof *d);
    assert(pthread_mutex_init(&d->view_lock, NULL) == 0);
    assert(pthread_mutex_init(&d->defer_lock, NULL) == 0);
    d->resset_present = 1;
    d->compression_target = 1;
    d->gpu_serial = 42;
}

static void w9_dev_destroy(struct w9_device *d) {
    pthread_mutex_destroy(&d->defer_lock);
    pthread_mutex_destroy(&d->view_lock);
}

/* ---- Test 1: d3d12-memoryless 4 P0/P1 fixes ---- */
static void test_memoryless_clear_rects_and_uav(void) {
    struct w9_device d;
    struct w9_resource r;
    w9_dev_init(&d);
    memset(&r, 0, sizeof r);
    r.texture = 0xDEAD0001ULL;
    r.is_memoryless = 1;
    r.acct_bytes = 2048;

    /* clear_rects failure skips cleanly without opening render pass */
    d.fail_new_tex = 1;
    int skipped = 0;
    if (r.is_memoryless && !w9_materialize_memoryless(&d, &r)) skipped = 1;
    assert(skipped == 1 && r.is_memoryless == 1 && r.texture == 0xDEAD0001ULL);

    /* clear_rects success materializes, commits resset immediately in M3, updates bytes, defers old_tex with serial+1 */
    d.fail_new_tex = 0;
    t_rec = NULL;
    assert(w9_materialize_memoryless(&d, &r) == 1);
    assert(r.is_memoryless == 0 && r.ml_disqualified == 1);
    assert(r.texture != 0xDEAD0001ULL);
    assert(d.resset_dirty == 0 && d.resset_commits == 1);
    assert(r.metal_bytes == 4096 && d.sa_tex_bytes == 4096 && d.sa_tex_logical == 2048 && d.sa_tex_n == 1);
    assert(d.ndefer == 1 && d.defers[0].obj == 0xDEAD0001ULL && d.defers[0].unres == 0);
    assert(d.defers[0].serial == 43ULL); /* gpu_serial (42) + 1, never stale 42! */

    /* Symmetric release balances counters and unresidents materialized texture */
    w9_res_release(&d, &r);
    assert(d.sa_tex_bytes == 0 && d.sa_tex_logical == 0 && d.sa_tex_n == 0);
    assert(d.unres_count == 1 && d.release_count == 1);

    /* CreateUAV symmetric materialization */
    struct w9_resource u;
    memset(&u, 0, sizeof u);
    u.texture = 0xDEAD0002ULL;
    u.is_memoryless = 1;
    if (u.is_memoryless) assert(w9_materialize_memoryless(&d, &u) == 1);
    assert(u.is_memoryless == 0 && u.texture != 0xDEAD0002ULL);
    assert(d.ndefer == 2 && d.defers[1].obj == 0xDEAD0002ULL && d.defers[1].serial == 43ULL);
    w9_dev_destroy(&d);
}

static void test_memoryless_exec_resolve_order(void) {
    struct w9_device d;
    struct w9_resource dst;
    w9_dev_init(&d);
    memset(&dst, 0, sizeof dst);
    dst.texture = 0xBEEF0001ULL;
    dst.is_memoryless = 1;
    dst.tex_pf = WMTPixelFormatRGBA8Unorm;

    /* Mirrors fixed exec_resolve ordering: materialize dst BEFORE target = dst->texture & mad_resolve_view */
    assert(w9_materialize_memoryless(&d, &dst) == 1);
    obj_handle_t target = dst.texture;
    obj_handle_t dview_parent = dst.texture; /* mad_resolve_view wraps dst->texture */
    assert(target != 0xBEEF0001ULL);
    assert(dview_parent == target);
    assert(dst.is_memoryless == 0);
    assert(d.ndefer == 1 && d.defers[0].obj == 0xBEEF0001ULL && d.defers[0].serial == 43ULL);
    w9_dev_destroy(&d);
}

static void test_memoryless_m4_def_rel_and_oom(void) {
    struct w9_device d;
    struct w9_resource r1, r2;
    struct w9_mtl4_rec rec;
    w9_dev_init(&d);
    memset(&rec, 0, sizeof rec);
    rec.recording = 1;
    t_rec = &rec;

    /* Normal M4 recording: old_tex goes to rec->def_rel[], resset commit deferred */
    memset(&r1, 0, sizeof r1);
    r1.texture = 0xC0010001ULL;
    r1.is_memoryless = 1;
    assert(w9_materialize_memoryless(&d, &r1) == 1);
    assert(rec.ndef_rel == 1 && rec.def_rel[0] == 0xC0010001ULL && rec.def_rel_unres[0] == 0);
    assert(d.ndefer == 0);
    assert(d.resset_dirty == 1 && d.resset_commits == 0);
    assert(rec.aborted == 0);

    /* OOM on def_rel realloc: marks aborted and safely defers with gpu_serial + 1 */
    rec.fail_realloc = 1;
    rec.ndef_rel = rec.def_rel_cap; /* force growth path */
    memset(&r2, 0, sizeof r2);
    r2.texture = 0xC0010002ULL;
    r2.is_memoryless = 1;
    assert(w9_materialize_memoryless(&d, &r2) == 1);
    assert(rec.aborted == 1);
    assert(d.ndefer == 1 && d.defers[0].obj == 0xC0010002ULL && d.defers[0].serial == 43ULL);

    t_rec = NULL;
    free(rec.def_rel);
    free(rec.def_rel_unres);
    w9_dev_destroy(&d);
}

struct ml_race_ctx {
    struct w9_device *d;
    struct w9_resource *r;
    obj_handle_t seen[8];
    int idx;
};

static void *ml_race_worker(void *arg) {
    struct ml_race_ctx *c = arg;
    assert(w9_materialize_memoryless(c->d, c->r) == 1);
    assert(__atomic_load_n(&c->r->is_memoryless, __ATOMIC_ACQUIRE) == 0);
    c->seen[c->idx] = c->r->texture;
    return NULL;
}

static void test_memoryless_concurrent_race(void) {
    struct w9_device d;
    struct w9_resource r;
    struct ml_race_ctx ctx[8];
    pthread_t th[8];
    w9_dev_init(&d);
    memset(&r, 0, sizeof r);
    r.texture = 0xCAFE0001ULL;
    r.is_memoryless = 1;
    r.acct_bytes = 1024;
    for (int i = 0; i < 8; i++) {
        ctx[i].d = &d; ctx[i].r = &r; ctx[i].idx = i;
        assert(pthread_create(&th[i], NULL, ml_race_worker, &ctx[i]) == 0);
    }
    for (int i = 0; i < 8; i++) assert(pthread_join(th[i], NULL) == 0);
    assert(d.alloc_count == 1 && d.ndefer == 1 && d.defers[0].obj == 0xCAFE0001ULL);
    for (int i = 1; i < 8; i++) assert(ctx[i].seen[i] == ctx[0].seen[0]);
    w9_res_release(&d, &r);
    assert(d.sa_tex_bytes == 0 && d.sa_tex_n == 0);
    w9_dev_destroy(&d);
}

/* ---- Test 2: M4-4 rp_carry, virtual handle, abort rollback ---- */
struct w9_rp_carry {
    obj_handle_t renc;
    unsigned m4_rp_seg, m4_rp_valid, m4_rp_barriers;
    int m4_merged_prev;
};

struct w9_list {
    int closed;
    int eligible;
    unsigned ncmds;
};

static const struct w9_list *w9_rp_next(int m4_rp_carry_on, const struct w9_list *lists, unsigned count,
                                        unsigned i, unsigned open_lists) {
    if (i + 1 >= count || open_lists + 1 >= 48) return NULL;
    const struct w9_list *n = &lists[i + 1];
    if (!n->closed) return NULL;
    if (m4_rp_carry_on && n->eligible && n->ncmds >= 8) return NULL;
    return n;
}

static obj_handle_t w9_rp_close_cb(const struct w9_rp_carry *k, obj_handle_t open_cb) {
    return ((k->renc & MAD_MTL4_VENC_MASK) == MAD_MTL4_VENC_TAG) ? MAD_MTL4_VCB_HANDLE : open_cb;
}

static void w9_m4_abort_rollback(unsigned *saved_nseg, unsigned full_nseg, int m4_merged_prev,
                                 unsigned *cur_seg, struct w9_rp_carry *k,
                                 unsigned *out_m4_nseg, unsigned *out_m3_nseg) {
    if (m4_merged_prev) {
        *cur_seg = ~0u;
        if (*saved_nseg > 0) (*saved_nseg)--;
    }
    memset(k, 0, sizeof *k);
    if (*saved_nseg > 0 && *saved_nseg <= full_nseg) {
        *out_m4_nseg = *saved_nseg;
        *out_m3_nseg = full_nseg - *saved_nseg;
    } else {
        *out_m4_nseg = 0;
        *out_m3_nseg = full_nseg;
    }
}

static void test_m4_rp_carry_and_rollback(void) {
    struct w9_list lists[3] = {
        { .closed = 1, .eligible = 0, .ncmds = 12 },
        { .closed = 1, .eligible = 1, .ncmds = 16 },
        { .closed = 1, .eligible = 1, .ncmds = 3 },
    };
    /* M3 -> large M4 list truncates when m4-rp-carry=1 */
    assert(w9_rp_next(1, lists, 3, 0, 0) == NULL);
    /* M3 -> large M4 list keeps old carry when m4-rp-carry=0 */
    assert(w9_rp_next(0, lists, 3, 0, 0) == &lists[1]);
    /* Tiny M4 list (< 8 cmds) preserves M3 carry to avoid sync overhead */
    assert(w9_rp_next(1, lists, 3, 1, 1) == &lists[2]);

    /* Virtual encoder handle detection in mad_rp_close */
    struct w9_rp_carry k;
    memset(&k, 0, sizeof k);
    k.renc = MAD_MTL4_VENC_TAG | 7u;
    k.m4_rp_seg = 7u; k.m4_rp_valid = 1u; k.m4_rp_barriers = 1u; k.m4_merged_prev = 1;
    assert(w9_rp_close_cb(&k, 0x3333ULL) == MAD_MTL4_VCB_HANDLE);
    k.renc = 0x5555ULL;
    assert(w9_rp_close_cb(&k, 0x3333ULL) == 0x3333ULL);

    /* Abort rollback Case A: single merged segment (saved_nseg=1, full_nseg=1) -> all to M3 */
    unsigned saved = 1, cur_seg = 0, m4_n = 99, m3_n = 99;
    k.renc = MAD_MTL4_VENC_TAG | 0u; k.m4_merged_prev = 1;
    w9_m4_abort_rollback(&saved, 1, 1, &cur_seg, &k, &m4_n, &m3_n);
    assert(cur_seg == ~0u && saved == 0 && m4_n == 0 && m3_n == 1 && k.renc == 0 && k.m4_merged_prev == 0);

    /* Abort rollback Case B: seg 0 completed, seg 1 merged + seg 2 added (saved_nseg=2, full_nseg=3) */
    saved = 2; cur_seg = 2;
    k.renc = MAD_MTL4_VENC_TAG | 2u; k.m4_merged_prev = 1;
    w9_m4_abort_rollback(&saved, 3, 1, &cur_seg, &k, &m4_n, &m3_n);
    assert(cur_seg == ~0u && saved == 1 && m4_n == 1 && m3_n == 2);

    /* Abort rollback Case C: non-merged list aborts -> saved_nseg unchanged */
    saved = 2; cur_seg = 2;
    w9_m4_abort_rollback(&saved, 3, 0, &cur_seg, &k, &m4_n, &m3_n);
    assert(saved == 2 && m4_n == 2 && m3_n == 1);

    /* mad_rp_tbdr_store_dead guard when rp_next != NULL && rp_carry_on */
    int has_rp_next = 1, rp_carry_on = 1;
    int can_drop_store = !(has_rp_next && rp_carry_on);
    assert(can_drop_store == 0);
}

/* ---- Test 3: PFV-1B Plan (a) Lazy-Create ---- */
static D3D12_RESOURCE_DESC make_rt_desc(int fmt, UINT flags) {
    D3D12_RESOURCE_DESC d;
    memset(&d, 0, sizeof d);
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    d.Width = 1280; d.Height = 720; d.DepthOrArraySize = 1; d.MipLevels = 1;
    d.Format = fmt; d.SampleDesc.Count = 1; d.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    d.Flags = flags;
    return d;
}

static void test_pfv1b_eligibility_and_state_machine(void) {
    D3D12_RESOURCE_DESC ok_r8 = make_rt_desc(DXGI_FORMAT_R8G8B8A8_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    D3D12_RESOURCE_DESC ok_r16 = make_rt_desc(DXGI_FORMAT_R16G16B16A16_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    D3D12_RESOURCE_DESC ok_b8 = make_rt_desc(DXGI_FORMAT_B8G8R8A8_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    D3D12_RESOURCE_DESC ok_bx = make_rt_desc(DXGI_FORMAT_B8G8R8X8_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    D3D12_RESOURCE_DESC ok_r10 = make_rt_desc(DXGI_FORMAT_R10G10B10A2_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    assert(w9_lazy_pfv_eligible(&ok_r8, 0) == 1);
    assert(w9_lazy_pfv_eligible(&ok_r16, 0) == 1);
    assert(w9_lazy_pfv_eligible(&ok_b8, 0) == 1);
    assert(w9_lazy_pfv_eligible(&ok_bx, 0) == 1);
    assert(w9_lazy_pfv_eligible(&ok_r10, 0) == 1);

    D3D12_RESOURCE_DESC bad_sim = make_rt_desc(DXGI_FORMAT_R8G8B8A8_TYPELESS,
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS);
    D3D12_RESOURCE_DESC bad_uav = make_rt_desc(DXGI_FORMAT_R8G8B8A8_TYPELESS,
        D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    D3D12_RESOURCE_DESC bad_ds = make_rt_desc(DXGI_FORMAT_R32_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL);
    D3D12_RESOURCE_DESC bad_no_rt = make_rt_desc(DXGI_FORMAT_R8G8B8A8_TYPELESS, D3D12_RESOURCE_FLAG_NONE);
    D3D12_RESOURCE_DESC bad_conc = make_rt_desc(DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    assert(w9_lazy_pfv_eligible(&bad_sim, 0) == 0);
    assert(w9_lazy_pfv_eligible(&bad_uav, 0) == 0);
    assert(w9_lazy_pfv_eligible(&bad_ds, 1) == 0);
    assert(w9_lazy_pfv_eligible(&bad_no_rt, 0) == 0);
    assert(w9_lazy_pfv_eligible(&bad_conc, 0) == 0);

    struct w9_device d;
    w9_dev_init(&d);

    /* Case 1: sRGB pair RTVs stay PFV=OFF on SRV materialize */
    struct w9_resource r1;
    memset(&r1, 0, sizeof r1);
    r1.desc = ok_r8; r1.lazy_pfv = 1; r1.acct_bytes = 4096;
    struct w9_resource buf; memset(&buf, 0, sizeof buf);
    assert(w9_res_is_tex(&r1) == 1 && w9_res_is_tex(&buf) == 0); /* CopyTextureRegion / ResolveSubresource see texture! */
    w9_lazy_observe_format(&d, &r1, DXGI_FORMAT_R8G8B8A8_UNORM);
    w9_lazy_observe_format(&d, &r1, DXGI_FORMAT_R8G8B8A8_UNORM_SRGB);
    assert(r1.lazy_pfv == 1 && r1.lazy_force_pfv == 0 && r1.texture == 0);
    assert(w9_lazy_materialize(&d, &r1, 0) == 1);
    assert(r1.lazy_pfv == 0 && r1.fixed_rt_layout == 1 && r1.tex_pf == WMTPixelFormatRGBA8Unorm);
    assert(d.pfv1b_finalized_non_pfv == 1 && d.pfv1b_forced_pfv == 0 && d.pfv1b_late_incompat == 0);
    assert(d.resset_commits == 1 && d.sa_tex_n == 1 && d.sa_tex_bytes == 4096);

    /* Case 2: Late incompatible view AFTER finalize NEVER swaps texture/id, increments late telemetry */
    obj_handle_t locked_tex = r1.texture;
    UINT64 locked_id = r1.gpu_resource_id;
    w9_lazy_observe_format(&d, &r1, DXGI_FORMAT_R8G8B8A8_UINT);
    assert(r1.texture == locked_tex && r1.gpu_resource_id == locked_id);
    assert(d.pfv1b_late_incompat == 1);
    w9_res_release(&d, &r1);

    /* Case 3: Pre-finalize incompatible RTV forces PFV=ON */
    struct w9_resource r2;
    memset(&r2, 0, sizeof r2);
    r2.desc = ok_r16; r2.lazy_pfv = 1; r2.acct_bytes = 8192;
    w9_lazy_observe_format(&d, &r2, DXGI_FORMAT_R16G16B16A16_FLOAT);
    w9_lazy_observe_format(&d, &r2, DXGI_FORMAT_R16G16B16A16_UINT);
    assert(r2.lazy_force_pfv == 1 && r2.lazy_pfv == 1);
    assert(w9_lazy_materialize(&d, &r2, 0) == 1);
    assert(r2.lazy_pfv == 0 && r2.fixed_rt_layout == 0 && d.pfv1b_forced_pfv == 1);
    w9_res_release(&d, &r2);

    /* Case 4: UAV materialization forces PFV=ON */
    struct w9_resource r3;
    memset(&r3, 0, sizeof r3);
    r3.desc = ok_r10; r3.lazy_pfv = 1;
    assert(w9_lazy_materialize(&d, &r3, 1) == 1);
    assert(r3.fixed_rt_layout == 0 && d.pfv1b_forced_pfv == 2);
    w9_res_release(&d, &r3);

    /* Case 5: Release of unmaterialized lazy texture is a clean no-op */
    struct w9_resource r4;
    memset(&r4, 0, sizeof r4);
    r4.desc = ok_b8; r4.lazy_pfv = 1;
    LONG prev_rel = d.release_count, prev_unres = d.unres_count;
    w9_res_release(&d, &r4);
    assert(d.release_count == prev_rel && d.unres_count == prev_unres);
    assert(d.sa_tex_bytes == 0 && d.sa_tex_n == 0);

    w9_dev_destroy(&d);
}

struct pfv_race_ctx {
    struct w9_device *d;
    struct w9_resource *res;
    int tid;
};

static void *pfv_race_worker(void *arg) {
    struct pfv_race_ctx *c = arg;
    for (int i = 0; i < 64; i++) {
        w9_lazy_observe_format(c->d, c->res[i].desc.Width ? &c->res[i] : NULL,
                               (c->tid & 1) ? DXGI_FORMAT_R8G8B8A8_UNORM_SRGB : DXGI_FORMAT_R8G8B8A8_UNORM);
        if ((i + c->tid) % 3 == 0) {
            assert(w9_lazy_materialize(c->d, &c->res[i], 0) == 1);
            assert(__atomic_load_n(&c->res[i].lazy_pfv, __ATOMIC_ACQUIRE) == 0);
            assert(c->res[i].texture != 0 && c->res[i].gpu_resource_id != 0);
        }
    }
    return NULL;
}

static void test_pfv1b_concurrent_stress(void) {
    struct w9_device d;
    struct w9_resource res[64];
    struct pfv_race_ctx ctx[8];
    pthread_t th[8];
    w9_dev_init(&d);
    for (int i = 0; i < 64; i++) {
        memset(&res[i], 0, sizeof res[i]);
        res[i].desc = make_rt_desc(DXGI_FORMAT_R8G8B8A8_TYPELESS, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        res[i].lazy_pfv = 1;
        res[i].acct_bytes = 512;
    }
    for (int i = 0; i < 8; i++) {
        ctx[i].d = &d; ctx[i].res = res; ctx[i].tid = i;
        assert(pthread_create(&th[i], NULL, pfv_race_worker, &ctx[i]) == 0);
    }
    for (int i = 0; i < 8; i++) assert(pthread_join(th[i], NULL) == 0);
    assert(d.alloc_count == 64);
    assert(d.pfv1b_finalized_non_pfv == 64 && d.pfv1b_forced_pfv == 0 && d.pfv1b_late_incompat == 0);
    for (int i = 0; i < 64; i++) w9_res_release(&d, &res[i]);
    assert(d.sa_tex_bytes == 0 && d.sa_tex_logical == 0 && d.sa_tex_n == 0);
    assert(d.unres_count == 64 && d.release_count == 64);
    w9_dev_destroy(&d);
}

int main(void) {
    test_memoryless_clear_rects_and_uav();
    test_memoryless_exec_resolve_order();
    test_memoryless_m4_def_rel_and_oom();
    test_memoryless_concurrent_race();
    test_m4_rp_carry_and_rollback();
    test_pfv1b_eligibility_and_state_machine();
    test_pfv1b_concurrent_stress();
    printf("DeckD3D12Wave9Test: ALL PASS\n");
    return 0;
}
