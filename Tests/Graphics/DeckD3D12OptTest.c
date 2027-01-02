/* SPDX-License-Identifier: GPL-3.0-only
 * Comprehensive host/sanitizer test suite for OptD3D12CPU (Wave 2 + Wave 3B):
 *   1. Hardened barrier-driven fence-chain state machine (RT->SRV, UAV->Compute,
 *      Blit<->Render, overflow fallback, chunked f6_encode, MetalFX/XeSS pre/post).
 *   2. Residency always-on skip condition (nsrv <= 256, fallback, borrowed views).
 *   3. Extended Apple GPU lossless compression (PixelFormatView exemption) matrix
 *      (including concrete multi-mip, array/cube, 2x/4x/8x MSAA, concrete sRGB,
 *      pure SRV, and single-plane depth per A20 Pro hardware benchmark).
 *   4. Daily ResetWait (WaitOnAddress / WakeByAddressAll) concurrent wake & fallback.
 *   5. 96-byte compact command recorder + Snapshot exchange + concurrent stress.
 *   6. Rolling retirement of pending[16] command buffers (non-blocking head reclaim
 *      at >=8, bounded 1..4 oldest wait at 16, strict FIFO & deferred reclaim).
 *   7. Hardened indirect-fast CommandSignature & runtime replay admission matrix.
 *   8. Hardened ring-share multi-threaded TSan/ASan stress + pressure trimming
 *      with lock-outside MTLBuffer release invariant.
 *   9. Safe Apple TBDR Render-Pass Load/Store optimization (rp-tbdr-opt) positive
 *      and negative guard matrix (swapchain, rect clear, partial depth/stencil,
 *      SRV/UAV/Copy/Resolve/Barrier/ExecuteBundle/ListEnd).
 *
 * Build & run under ASan+UBSan and TSan:
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=address,undefined -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12OptTest.c -o /tmp/d3d12-opt-asan && /tmp/d3d12-opt-asan
 *   xcrun clang -std=gnu11 -Wall -Wextra -Werror -pthread -O1 -g \
 *     -fsanitize=thread -fno-sanitize-recover=all \
 *     Tests/Graphics/DeckD3D12OptTest.c -o /tmp/d3d12-opt-tsan && /tmp/d3d12-opt-tsan
 *
 * Modes:
 *   - Standalone: exercises exact mirrors of the PE functions.
 *   - -DDECK_OPT_EXTRACTED -I <dir>: exercises functions extracted directly from
 *     the restored madeira_d3d12.c (opt_extracted.h, and opt_extracted_wave3.h
 *     when present in <dir>).
 */
#include <assert.h>
#include <pthread.h>
#include <sched.h>
#include <stdbool.h>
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
typedef size_t SIZE_T;

/* ---- 1. Real ResetWait header (Runtime/Graphics/DeckResetWait.h) ---------- */
#define RW_LOAD(p) __atomic_load_n((p), __ATOMIC_SEQ_CST)
#define RW_STORE(p, v) __atomic_store_n((p), (v), __ATOMIC_SEQ_CST)
static pthread_mutex_t g_rw_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_rw_cv = PTHREAD_COND_INITIALIZER;
static volatile LONG g_rw_jobs, g_rw_waiters, g_rw_calls, g_rw_wakes, g_rw_parked;
static int g_rw_script, g_rw_hold;

static int deck_wait_addr(volatile LONG *addr, LONG seen) {
    LONG c = __atomic_add_fetch(&g_rw_calls, 1, __ATOMIC_SEQ_CST);
    assert(addr == &g_rw_jobs && seen > 0);
    if (g_rw_script) {
        if (c == 1) return 0;   /* spurious early wake */
        if (c == 2) return 1;   /* timeout */
        return -1;              /* API failure -> fallback to legacy loop */
    }
    assert(!pthread_mutex_lock(&g_rw_lock));
    if (RW_LOAD(addr) == seen) {
        if (g_rw_hold) __atomic_add_fetch(&g_rw_parked, 1, __ATOMIC_SEQ_CST);
        do {
            assert(!pthread_cond_wait(&g_rw_cv, &g_rw_lock));
        } while (g_rw_hold && !RW_LOAD(&g_rw_wakes));
    }
    assert(!pthread_mutex_unlock(&g_rw_lock));
    return 0;
}
static void deck_wake_all(volatile LONG *addr) {
    assert(addr == &g_rw_jobs);
    __atomic_add_fetch(&g_rw_wakes, 1, __ATOMIC_SEQ_CST);
    assert(!pthread_mutex_lock(&g_rw_lock));
    assert(!pthread_cond_broadcast(&g_rw_cv));
    assert(!pthread_mutex_unlock(&g_rw_lock));
}
#include "../../Runtime/Graphics/DeckResetWait.h"

/* ---- 2. Minimal D3D12 / WMT types for all 9 test suites ------------------- */
enum {
    D3D12_RESOURCE_DIMENSION_UNKNOWN = 0,
    D3D12_RESOURCE_DIMENSION_BUFFER = 1,
    D3D12_RESOURCE_DIMENSION_TEXTURE1D = 2,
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
    D3D12_CLEAR_FLAG_DEPTH = 0x1,
    D3D12_CLEAR_FLAG_STENCIL = 0x2,
};
enum {
    D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST = 4,
    D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST = 33,
};
typedef enum {
    D3D12_INDIRECT_ARGUMENT_TYPE_DRAW = 0,
    D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED = 1,
    D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH = 2,
    D3D12_INDIRECT_ARGUMENT_TYPE_VERTEX_BUFFER_VIEW = 3,
    D3D12_INDIRECT_ARGUMENT_TYPE_INDEX_BUFFER_VIEW = 4,
    D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT = 5,
    D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT_BUFFER_VIEW = 6,
    D3D12_INDIRECT_ARGUMENT_TYPE_SHADER_RESOURCE_VIEW = 7,
    D3D12_INDIRECT_ARGUMENT_TYPE_UNORDERED_ACCESS_VIEW = 8,
    D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_RAYS = 9,
    D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_MESH = 10,
} D3D12_INDIRECT_ARGUMENT_TYPE;

typedef struct {
    D3D12_INDIRECT_ARGUMENT_TYPE Type;
    union {
        struct { UINT Slot; } VertexBuffer;
        struct { UINT RootParameterIndex, DestOffsetIn32BitValues, Num32BitValuesToSet; } Constant;
        struct { UINT RootParameterIndex; } ConstantBufferView;
        struct { UINT RootParameterIndex; } ShaderResourceView;
        struct { UINT RootParameterIndex; } UnorderedAccessView;
    };
} D3D12_INDIRECT_ARGUMENT_DESC;

typedef struct {
    UINT ByteStride;
    UINT NumArgumentDescs;
    const D3D12_INDIRECT_ARGUMENT_DESC *pArgumentDescs;
    UINT NodeMask;
} D3D12_COMMAND_SIGNATURE_DESC;

typedef struct {
    UINT NumRects;
    const void *pRects;
    UINT FirstSubresource;
    UINT NumSubresources;
} D3D12_DISCARD_REGION;

typedef enum {
    DXGI_FORMAT_UNKNOWN = 0,
    DXGI_FORMAT_R32G32B32A32_TYPELESS = 1,
    DXGI_FORMAT_R32G32B32A32_FLOAT = 2,
    DXGI_FORMAT_R16G16B16A16_TYPELESS = 9,
    DXGI_FORMAT_R16G16B16A16_FLOAT = 10,
    DXGI_FORMAT_R16G16B16A16_UNORM = 11,
    DXGI_FORMAT_R16G16B16A16_SNORM = 13,
    DXGI_FORMAT_R32G32_FLOAT = 16,
    DXGI_FORMAT_R32G32_UINT = 17,
    DXGI_FORMAT_R32G8X24_TYPELESS = 19,
    DXGI_FORMAT_D32_FLOAT_S8X24_UINT = 20,
    DXGI_FORMAT_R10G10B10A2_TYPELESS = 23,
    DXGI_FORMAT_R10G10B10A2_UNORM = 24,
    DXGI_FORMAT_R11G11B10_FLOAT = 26,
    DXGI_FORMAT_R8G8B8A8_TYPELESS = 27,
    DXGI_FORMAT_R8G8B8A8_UNORM = 28,
    DXGI_FORMAT_R8G8B8A8_UNORM_SRGB = 29,
    DXGI_FORMAT_R8G8B8A8_UINT = 30,
    DXGI_FORMAT_R16G16_FLOAT = 34,
    DXGI_FORMAT_R16G16_UNORM = 35,
    DXGI_FORMAT_R32_TYPELESS = 39,
    DXGI_FORMAT_D32_FLOAT = 40,
    DXGI_FORMAT_R32_FLOAT = 41,
    DXGI_FORMAT_R32_UINT = 42,
    DXGI_FORMAT_R24G8_TYPELESS = 44,
    DXGI_FORMAT_D24_UNORM_S8_UINT = 45,
    DXGI_FORMAT_R8G8_UNORM = 49,
    DXGI_FORMAT_R16_TYPELESS = 53,
    DXGI_FORMAT_R16_FLOAT = 54,
    DXGI_FORMAT_D16_UNORM = 55,
    DXGI_FORMAT_R8_UNORM = 61,
    DXGI_FORMAT_B8G8R8A8_UNORM = 87,
    DXGI_FORMAT_B8G8R8A8_TYPELESS = 90,
    DXGI_FORMAT_B8G8R8A8_UNORM_SRGB = 91,
} DXGI_FORMAT;

typedef struct {
    UINT Dimension;
    UINT64 Alignment;
    UINT64 Width;
    UINT Height;
    UINT16 DepthOrArraySize;
    UINT16 MipLevels;
    DXGI_FORMAT Format;
    struct { UINT Count, Quality; } SampleDesc;
    UINT Layout;
    UINT Flags;
} D3D12_RESOURCE_DESC;

enum WMTRenderStages {
    WMTRenderStageVertex = 1,
    WMTRenderStageFragment = 2,
    WMTRenderStageObject = 8,
};
enum {
    WMTRenderCommandWaitForFence = 10,
    WMTRenderCommandUpdateFence = 11,
    WMTBlitCommandWaitForFence = 20,
    WMTBlitCommandUpdateFence = 21,
    WMTComputeCommandWaitForFence = 30,
    WMTComputeCommandUpdateFence = 31,
};
enum WMTCommandBufferStatus {
    WMTCommandBufferStatusNotEnqueued = 0,
    WMTCommandBufferStatusEnqueued = 1,
    WMTCommandBufferStatusCommitted = 2,
    WMTCommandBufferStatusScheduled = 3,
    WMTCommandBufferStatusCompleted = 4,
    WMTCommandBufferStatusError = 5,
};
enum WMTStoreAction {
    WMTStoreActionDontCare = 0,
    WMTStoreActionStore = 1,
    WMTStoreActionUnknown = 4,
};
enum {
    WMTResourceStorageModeShared = 0,
};
enum {
    MADEIRA_IR_BACKEND_MSC = 1,
    MADEIRA_IR_BACKEND_AIRCONV = 2,
};
#define MAD_ARG_RING_BYTES (64u * 1024u)

struct WMTBufferInfo {
    UINT64 length;
    UINT options;
    struct { void *ptr; } memory;
    UINT64 gpu_address;
};
struct WMTColorAttachmentInfo {
    obj_handle_t texture;
    enum WMTStoreAction store_action;
};
struct WMTDepthAttachmentInfo {
    obj_handle_t texture;
    enum WMTStoreAction store_action;
};
struct WMTRenderPassInfo {
    struct WMTColorAttachmentInfo colors[8];
    struct WMTDepthAttachmentInfo depth;
    struct WMTDepthAttachmentInfo stencil;
};

struct wmtcmd_base {
    UINT16 type;
    union { const void *ptr; UINT64 pad; } next;
};
struct wmtcmd_render_fence_op {
    UINT16 type;
    union { const void *ptr; UINT64 pad; } next;
    obj_handle_t fence;
    enum WMTRenderStages stages;
};
struct wmtcmd_blit_fence_op {
    UINT16 type;
    union { const void *ptr; UINT64 pad; } next;
    obj_handle_t fence;
};
struct wmtcmd_compute_fence_op {
    UINT16 type;
    union { const void *ptr; UINT64 pad; } next;
    obj_handle_t fence;
};

struct mad_memheap { UINT id; };
struct mad_resource {
    UINT id;
    obj_handle_t buffer;
    obj_handle_t texture;
    UINT64 size;
    int is_depth;
    int has_stencil;
    int borrowed;
    int is_swapchain;
    struct mad_memheap *placed_heap;
    D3D12_RESOURCE_DESC desc;
    UINT tex_mips;
    unsigned srv_slot, uav_slot;
};
struct mad_rtvp {
    UINT16 level, slice, layers, plane;
};
static int mad_rtvp_eq(const struct mad_rtvp *a, const struct mad_rtvp *b) {
    return a->level == b->level && a->slice == b->slice && a->layers == b->layers && a->plane == b->plane;
}
struct bcd_fx_frame {
    union {
        UINT64 payload[18];
        struct {
            struct mad_resource *color, *depth, *motion, *exposure, *mask, *output;
        };
    };
};
_Static_assert(sizeof(struct bcd_fx_frame) == 144, "bcd_fx_frame ABI");

/* Include real 96-byte compact recorder header! */
#include "../../Runtime/Graphics/DeckCommands.h"

enum mad_ck {
    MC_PSO = 0, MC_ROOT, MC_HEAPS, MC_VP, MC_SCISSOR, MC_TOPO, MC_IB, MC_VB, MC_RTS,
    MC_CLEAR_RT, MC_CLEAR_DS, MC_DRAW, MC_DRAW_INDEXED,
    MC_DRAW_INDIRECT, MC_DRAW_INDEXED_INDIRECT, MC_DISPATCH_INDIRECT,
    MC_FILL_BB, MC_BLEND_FACTOR, MC_FILL_TEX,
    MC_COPY_BB, MC_COPY_B2T, MC_COPY_T2B, MC_COPY_T2T, MC_DISPATCH,
    MC_RESOLVE,
    MC_ROOTSIG, MC_ROOT_CONST, MC_STENCIL_REF,
    MC_CROOTSIG, MC_CROOT, MC_CROOT_CONST,
    MC_QUERY_BEGIN, MC_QUERY_END, MC_QUERY_RESOLVE,
    MC_BARRIER,
    MC_CBV_LATCH,
    MC_DISCARD,
    MC_WBI,
    MC_BCD_FX, MC_DEPTH_BOUNDS,
};

struct opt_compact_cmd {
    enum mad_ck kind;
    UINT nrt;
    union {
        struct ideck_targets rts;
        struct bcd_fx_frame *fx;
        UINT64 data[11];
    } u;
};
_Static_assert(sizeof(struct opt_compact_cmd) == 96, "compact hot command ABI");

struct mad_cmd {
    enum mad_ck kind;
    UINT nrt;
    union {
        struct ideck_targets rts;
        struct bcd_fx_frame *fx;
        struct {
            struct mad_resource *res[8];
            UINT n;
            UINT all;
            UINT8 cls[8];
            UINT8 cls_noref;
        } barrier;
        struct {
            struct mad_resource *res;
            float rgba[4];
            float depth;
            UINT8 stencil;
            UINT8 flags;
            struct mad_rtvp v;
            UINT nrect, rect_at;
        } clear;
        struct { UINT vcount, icount, vstart, istart; } draw;
        struct { UINT icount, inst, start; int base; UINT istart; } drawi;
        struct { struct mad_resource *dst, *src; UINT64 doff, soff, len; } bb;
        struct { struct mad_resource *tex, *buf; } bt;
        struct { struct mad_resource *dst, *src; } tt;
        struct { struct mad_resource *args; UINT64 off; UINT count; UINT stride; struct mad_resource *cnt; UINT64 cnt_off; UINT8 sig_ok; } ind;
        struct { struct mad_resource *res; } fill;
        struct { struct mad_resource *res; } filltex;
        struct { struct mad_resource *res; UINT whole; } discard;
        struct { struct mad_resource *res; } wbi;
    } u;
};

struct mad_pso {
    obj_handle_t rps, cps;
    UINT backend;
    int gs_emu;
    void *tess, *tess_strip;
    int has_tess;
};

/* ---- 3. Mock Metal / Win32 runtime primitives ----------------------------- */
enum { BC_RAR = 0, BC_RAW_ATT = 1, BC_RAW_COPY = 2, BC_RAW_UAV = 3, BC_ALL = 4, BC_NONE = 255 };
#ifndef MAD_F6_POOL
#define MAD_F6_POOL 128u
#define MAD_F6_PEND_MAX 64u
#define MAD_WR_MAX 256u
#endif

typedef struct {
    pthread_mutex_t m;
    int is_ring_lock;
} CRITICAL_SECTION;

static __thread int tls_ring_lock_held;
static void EnterCriticalSection(CRITICAL_SECTION *cs) {
    assert(!pthread_mutex_lock(&cs->m));
    if (cs->is_ring_lock) tls_ring_lock_held++;
}
static void LeaveCriticalSection(CRITICAL_SECTION *cs) {
    if (cs->is_ring_lock) {
        assert(tls_ring_lock_held > 0);
        tls_ring_lock_held--;
    }
    assert(!pthread_mutex_unlock(&cs->m));
}

static int mad_grow(void **arr, unsigned *cap, unsigned need, size_t elem) {
    if (need <= *cap) return 1;
    unsigned nc = *cap ? *cap * 2 : 16;
    while (nc < need) nc *= 2;
    void *p = realloc(*arr, (size_t)nc * elem);
    if (!p) return 0;
    *arr = p;
    *cap = nc;
    return 1;
}

struct mad_ringchunk {
    obj_handle_t buf;
    void *cpu;
    UINT64 gpu;
    UINT64 serial;
};

struct mad_list {
    struct mad_cmd *cmds;
    unsigned ncmds;
    int has_bundle;
    obj_handle_t *rings;
    void **ring_cpu;
    UINT64 *ring_gpu;
    unsigned nrings;
    unsigned ring_used;
    struct mad_queue *ring_q;
};

struct mad_device {
    obj_handle_t mtl_device;
    obj_handle_t resset;
    LONG resset_dirty;
    volatile LONG borrowed_views;
    unsigned nsrv;
    obj_handle_t enc_fence;
    LONG f5_nonrender;
    obj_handle_t gpu_event;
    LONG has_query_heaps;
    CRITICAL_SECTION ring_lock;
    struct mad_ringchunk *ring_pool, *ring_retired;
    unsigned nring_pool, ring_pool_cap, nring_retired, ring_retired_cap;
    volatile LONG ring_pressure;
    volatile LONG64 ring_pressure_tick;
};
struct mad_f6_pend {
    unsigned char idx, kind, natt;
    struct mad_resource *att[9];
};
struct mad_queue {
    struct mad_device *device;
    obj_handle_t open_cb;
    obj_handle_t pending[16];
    UINT64 pending_serial[16];
    unsigned npending;
    UINT64 last_serial;
    struct mad_ringchunk *ring_parked;
    unsigned nring_parked, ring_parked_cap;
    obj_handle_t f6_pool[MAD_F6_POOL];
    unsigned f6_next;
    struct mad_f6_pend f6_pend[MAD_F6_PEND_MAX];
    unsigned f6_npend;
    const struct mad_list *rp_next;
};
struct mad_exec {
    int fence_needed;
    struct mad_resource *wr[MAD_WR_MAX];
    unsigned nwr;
    int wr_all;
    struct mad_queue *q;
    struct mad_list *l;
    obj_handle_t cb, renc, benc, cenc;
    struct mad_resource *rt[8];
    UINT nrt;
    struct mad_resource *depth;
    struct mad_rtvp rtp[8], dp;
    unsigned npend;
    struct mad_pso *pso, *cpso;
    unsigned cap_after;
    struct mad_resource *cap_after_cs;
    unsigned ncap_after_buf, ncap_after_tex;
    UINT topo;
    struct mad_resource *ib;
    int mode;
    unsigned cur;
    int f6_sync_needed;
    int f6_list_start;
    int f6_enc_synced;
    unsigned f6_cur;
    struct mad_resource *f6_att[9];
    unsigned f6_natt;
    int f6_overflow_sync;
    UINT64 f7_mask;
    int f7_all, f7_open, f7_reason;
    unsigned enc_nrt;
    struct mad_resource *enc_rt[8];
    struct mad_resource *enc_depth;
    void *sk;
    unsigned skipped;
};

#define InterlockedIncrement(p) __atomic_add_fetch((p), 1, __ATOMIC_SEQ_CST)
#define InterlockedDecrement(p) __atomic_sub_fetch((p), 1, __ATOMIC_SEQ_CST)
#define InterlockedExchange(p, v) __atomic_exchange_n((p), (v), __ATOMIC_SEQ_CST)
#define InterlockedExchangeAdd(p, n) __atomic_fetch_add((p), (n), __ATOMIC_SEQ_CST)
#define InterlockedExchangeAdd64(p, n) __atomic_fetch_add((p), (n), __ATOMIC_SEQ_CST)
#define MAD_SKIP(e) ((e)->skipped++)
#define d3d12_log(...) ((void)0)

/* Shared runtime globals mirrored for extracted & standalone paths */
static LONG g_fence_waits, g_fence_updates;
static LONG g_f6_begins, g_f6_synced, g_f6_att_sync, g_f6_joins, g_f6_used;
static LONG g_f7_bsync, g_f7_none, g_f7_subset, g_f7_all;
static LONG64 g_f7_fw6, g_f7_fwr;
static int g_f6_rar = -1;
static int g_cfg_f6_rar = 1;
static int g_cfg_residency_always = 1;
static int g_cfg_rt_compress_ext = 1;
static int g_cfg_rp_carry = 0;
static int g_cfg_clear_defer = 1;

static int g_census_on, g_capture_on, g_sd_state, g_skin_check, g_skip_ps_state;
static int g_mad_auto_dump, g_attachless_split;
static volatile LONG g_fault_diag;
static unsigned g_list_seq = 100;
static LONG g_dump_draws;
static volatile LONG g_tbdr_nostore_att;
static volatile LONG g_ring_chunks;
static volatile LONG g_rr_nonblock, g_rr_blocking, g_rr_retired;

static int mad_rp_carry_on(void) { return g_cfg_rp_carry; }
static int mad_clear_defer_on(void) { return g_cfg_clear_defer; }

static long long mad_cfg_int_pe(const char *key, long long dflt) {
    if (!strcmp(key, "f6-rar")) return g_cfg_f6_rar;
    if (!strcmp(key, "residency-always")) return g_cfg_residency_always;
    if (!strcmp(key, "rt-compress-ext")) return g_cfg_rt_compress_ext;
    return dflt;
}

/* Mock GPU timeline, pressure, CB retirement, and ring buffer allocator */
static volatile UINT64 g_mock_gpu_done;
static volatile int g_mock_pressure;
static volatile LONG g_mock_mheap_reclaims;

static UINT64 mad_gpu_completed(struct mad_device *d) {
    if (!d || !d->gpu_event) return ~(UINT64)0;
    return __atomic_load_n(&g_mock_gpu_done, __ATOMIC_SEQ_CST);
}
static int mad_ring_pressure_now(struct mad_device *d) {
    (void)d;
    return __atomic_load_n(&g_mock_pressure, __ATOMIC_SEQ_CST);
}
static void mad_mheap_reclaim(struct mad_device *d, int all) {
    (void)d; (void)all;
    InterlockedIncrement(&g_mock_mheap_reclaims);
}

/* Mock ring-buffer allocator with strict leak / double-free / residency / lock-outside checks */
enum { MOCK_BUF_CAP = 8192 };
struct mock_ring_buf {
    int state; /* 0=unused, 1=live, 2=freed */
    int resident;
    unsigned char mem[64];
};
static pthread_mutex_t g_mock_buf_lock = PTHREAD_MUTEX_INITIALIZER;
static struct mock_ring_buf g_mock_bufs[MOCK_BUF_CAP];
static unsigned g_mock_buf_next;
static volatile LONG g_mock_buf_live, g_mock_buf_freed, g_mock_buf_lock_violations;
static volatile LONG g_mock_res_live, g_mock_res_lock_violations;
static int g_mock_buf_fail_alloc;

static void mock_buf_reset(void) {
    assert(!pthread_mutex_lock(&g_mock_buf_lock));
    memset(g_mock_bufs, 0, sizeof g_mock_bufs);
    g_mock_buf_next = 0;
    assert(!pthread_mutex_unlock(&g_mock_buf_lock));
    __atomic_store_n(&g_mock_buf_live, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_mock_buf_freed, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_mock_buf_lock_violations, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_mock_res_live, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_mock_res_lock_violations, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_ring_chunks, 0, __ATOMIC_SEQ_CST);
    g_mock_buf_fail_alloc = 0;
}
static void mad_resident(struct mad_device *d, obj_handle_t obj) {
    (void)d;
    if ((obj & 0xF0000000ull) == 0xA0000000ull) {
        if (tls_ring_lock_held != 0) InterlockedIncrement(&g_mock_res_lock_violations);
        assert(tls_ring_lock_held == 0);
        unsigned idx = (unsigned)((obj & 0x0FFFFFFFull) - 1u);
        assert(idx < MOCK_BUF_CAP);
        assert(!pthread_mutex_lock(&g_mock_buf_lock));
        assert(g_mock_bufs[idx].state == 1 && g_mock_bufs[idx].resident == 0);
        g_mock_bufs[idx].resident = 1;
        assert(!pthread_mutex_unlock(&g_mock_buf_lock));
        InterlockedIncrement(&g_mock_res_live);
    }
}
static void mad_unresident(struct mad_device *d, obj_handle_t obj) {
    (void)d;
    if ((obj & 0xF0000000ull) == 0xA0000000ull) {
        if (tls_ring_lock_held != 0) InterlockedIncrement(&g_mock_res_lock_violations);
        assert(tls_ring_lock_held == 0);
        unsigned idx = (unsigned)((obj & 0x0FFFFFFFull) - 1u);
        assert(idx < MOCK_BUF_CAP);
        assert(!pthread_mutex_lock(&g_mock_buf_lock));
        assert(g_mock_bufs[idx].state == 1 && g_mock_bufs[idx].resident == 1);
        g_mock_bufs[idx].resident = 0;
        assert(!pthread_mutex_unlock(&g_mock_buf_lock));
        InterlockedDecrement(&g_mock_res_live);
    }
}
static obj_handle_t MTLDevice_newBuffer(obj_handle_t dev, struct WMTBufferInfo *bi) {
    (void)dev;
    assert(tls_ring_lock_held == 0); /* never allocate Metal buffer under ring_lock */
    if (g_mock_buf_fail_alloc) return 0;
    assert(!pthread_mutex_lock(&g_mock_buf_lock));
    assert(g_mock_buf_next < MOCK_BUF_CAP);
    unsigned idx = g_mock_buf_next++;
    g_mock_bufs[idx].state = 1;
    g_mock_bufs[idx].resident = 0;
    assert(!pthread_mutex_unlock(&g_mock_buf_lock));
    InterlockedIncrement(&g_mock_buf_live);
    bi->memory.ptr = g_mock_bufs[idx].mem;
    bi->gpu_address = 0x10000000ull + (UINT64)idx * MAD_ARG_RING_BYTES;
    return 0xA0000000ull | (obj_handle_t)(idx + 1u);
}
static void NSObject_release(obj_handle_t obj) {
    if ((obj & 0xF0000000ull) == 0xA0000000ull) {
        if (tls_ring_lock_held != 0) InterlockedIncrement(&g_mock_buf_lock_violations);
        assert(tls_ring_lock_held == 0); /* MUST release MTLBuffer strictly outside ring_lock! */
        unsigned idx = (unsigned)((obj & 0x0FFFFFFFull) - 1u);
        assert(idx < MOCK_BUF_CAP);
        assert(!pthread_mutex_lock(&g_mock_buf_lock));
        assert(g_mock_bufs[idx].state == 1); /* zero double-free / UAF */
        assert(g_mock_bufs[idx].resident == 0); /* MUST be unresidented before release */
        g_mock_bufs[idx].state = 2;
        assert(!pthread_mutex_unlock(&g_mock_buf_lock));
        InterlockedDecrement(&g_mock_buf_live);
        InterlockedIncrement(&g_mock_buf_freed);
    }
}

/* Mock CB retirement recorder for Test 6 */
enum { MOCK_CB_LOG_CAP = 512 };
static obj_handle_t g_cb_retired_log[MOCK_CB_LOG_CAP];
static unsigned g_cb_retired_n;
static enum WMTCommandBufferStatus g_cb_status_map[MOCK_CB_LOG_CAP];
static UINT64 g_cb_block_advance_step; /* how much gpu_done jumps when blocking wait runs */

static void mock_cb_reset(void) {
    g_cb_retired_n = 0;
    memset(g_cb_retired_log, 0, sizeof g_cb_retired_log);
    for (unsigned i = 0; i < MOCK_CB_LOG_CAP; i++) g_cb_status_map[i] = WMTCommandBufferStatusScheduled;
    g_cb_block_advance_step = 1;
    __atomic_store_n(&g_rr_nonblock, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_rr_blocking, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_rr_retired, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&g_mock_mheap_reclaims, 0, __ATOMIC_SEQ_CST);
}
static enum WMTCommandBufferStatus MTLCommandBuffer_status(obj_handle_t cb) {
    unsigned idx = (unsigned)(cb & 0x1FFu);
    return g_cb_status_map[idx];
}
static void mad_cb_retire(struct mad_device *d, obj_handle_t cb) {
    assert(d != NULL && cb != 0);
    assert(g_cb_retired_n < MOCK_CB_LOG_CAP);
    g_cb_retired_log[g_cb_retired_n++] = cb;
    /* Simulate GPU completion progress on blocking wait */
    if (d->gpu_event) {
        UINT64 s = cb; /* test encodes serial == cb handle */
        UINT64 cur = __atomic_load_n(&g_mock_gpu_done, __ATOMIC_SEQ_CST);
        if (cur < s)
            __atomic_store_n(&g_mock_gpu_done, s + g_cb_block_advance_step - 1u, __ATOMIC_SEQ_CST);
    }
}

/* Mock fence trace recorder for Test 1 */
enum { TRACE_CAP = 1024 };
struct fence_trace_ev {
    int enc_kind;   /* 0=render, 1=blit, 2=compute, 3=fx_encode, 4=end_enc */
    int is_update;
    obj_handle_t enc;
    obj_handle_t fence;
    UINT stages;
};
static struct fence_trace_ev g_trace[TRACE_CAP];
static unsigned g_ntrace;
static unsigned g_encode_calls;
static obj_handle_t g_next_fence = 0x1000;
static obj_handle_t g_next_benc = 0x5000;
static unsigned g_fx_calls, g_fx_seen_npend, g_end_calls, g_clear_flushes;

static void trace_reset(void) {
    g_ntrace = 0;
    g_encode_calls = 0;
    g_fx_calls = 0;
    g_fx_seen_npend = 0;
    g_end_calls = 0;
    g_clear_flushes = 0;
    g_fence_waits = 0;
    g_fence_updates = 0;
    g_f6_begins = 0;
    g_f6_synced = 0;
    g_f6_att_sync = 0;
    g_f6_joins = 0;
    g_f6_used = 0;
}
static void trace_push(int kind, int is_upd, obj_handle_t enc, obj_handle_t fence, UINT stages) {
    assert(g_ntrace < TRACE_CAP);
    g_trace[g_ntrace++] = (struct fence_trace_ev){ kind, is_upd, enc, fence, stages };
}
static obj_handle_t MTLDevice_newFence(obj_handle_t dev) {
    (void)dev;
    return g_next_fence++;
}
static obj_handle_t mad_enc_fence_obj(struct mad_device *d) {
    if (!d->enc_fence) d->enc_fence = MTLDevice_newFence(d->mtl_device);
    return d->enc_fence;
}
static obj_handle_t MTLCommandBuffer_blitCommandEncoder(obj_handle_t cb) {
    assert(cb != 0);
    return g_next_benc++;
}
static void MTLCommandEncoder_endEncoding(obj_handle_t enc) {
    trace_push(4, 0, enc, 0, 0);
}
static void MTLRenderCommandEncoder_encodeCommands(obj_handle_t enc, const struct wmtcmd_base *head) {
    g_encode_calls++;
    for (const struct wmtcmd_base *cur = head; cur; cur = cur->next.ptr) {
        const struct wmtcmd_render_fence_op *op = (const struct wmtcmd_render_fence_op *)cur;
        assert(op->type == WMTRenderCommandWaitForFence || op->type == WMTRenderCommandUpdateFence);
        trace_push(0, op->type == WMTRenderCommandUpdateFence, enc, op->fence, (UINT)op->stages);
    }
}
static void MTLBlitCommandEncoder_encodeCommands(obj_handle_t enc, const struct wmtcmd_base *head) {
    g_encode_calls++;
    for (const struct wmtcmd_base *cur = head; cur; cur = cur->next.ptr) {
        const struct wmtcmd_blit_fence_op *op = (const struct wmtcmd_blit_fence_op *)cur;
        assert(op->type == WMTBlitCommandWaitForFence || op->type == WMTBlitCommandUpdateFence);
        trace_push(1, op->type == WMTBlitCommandUpdateFence, enc, op->fence, 0);
    }
}
static void MTLComputeCommandEncoder_encodeCommands(obj_handle_t enc, const struct wmtcmd_base *head) {
    g_encode_calls++;
    for (const struct wmtcmd_base *cur = head; cur; cur = cur->next.ptr) {
        const struct wmtcmd_compute_fence_op *op = (const struct wmtcmd_compute_fence_op *)cur;
        assert(op->type == WMTComputeCommandWaitForFence || op->type == WMTComputeCommandUpdateFence);
        trace_push(2, op->type == WMTComputeCommandUpdateFence, enc, op->fence, 0);
    }
}

static void exec_flush_clear(struct mad_exec *e, int idx) {
    (void)idx;
    assert(e->npend > 0);
    e->npend--;
    g_clear_flushes++;
}
static void exec_end(struct mad_exec *e);
static void bcd_fx_encode(struct mad_exec *e, const struct mad_cmd *packet) {
    (void)packet;
    g_fx_calls++;
    g_fx_seen_npend = e->q->f6_npend;
    trace_push(3, 0, e->cb, e->q->device->enc_fence, 0);
}

/* ---- 4. Core Wave 2 functions (extracted or standalone) ------------------- */
#ifdef DECK_OPT_EXTRACTED
#include "opt_extracted.h"
#else
static int mad_should_skip_view_lists(const struct mad_device *dev, int residency_always) {
    if (!dev || !dev->resset) return 0;
    if (__atomic_load_n(&dev->borrowed_views, __ATOMIC_ACQUIRE) > 0) return 0;
    return residency_always ? 1 : (dev->nsrv > 256);
}
static void exec_note_write(struct mad_exec *e, struct mad_resource *r) {
    unsigned i;
    if (!r || e->wr_all) return;
    for (i = 0; i < e->nwr; i++) if (e->wr[i] == r) return;
    if (e->nwr < MAD_WR_MAX) e->wr[e->nwr++] = r; else e->wr_all = 1;
}
enum { F6_RENDER, F6_BLIT, F6_COMPUTE };
union f6_op { struct wmtcmd_render_fence_op r; struct wmtcmd_blit_fence_op b; struct wmtcmd_compute_fence_op c; };
static obj_handle_t f6_fence(struct mad_queue *q, unsigned idx) {
    if (!q->f6_pool[idx]) q->f6_pool[idx] = MTLDevice_newFence(q->device->mtl_device);
    return q->f6_pool[idx];
}
static void f6_encode(obj_handle_t enc, int kind, const obj_handle_t *f, unsigned nwait, obj_handle_t update) {
    union f6_op ops[48];
    unsigned pos = 0;
    while (pos < nwait || update) {
        unsigned i, n = 0;
        unsigned cap = update ? 47u : 48u;
        memset(ops, 0, sizeof ops);
        while (pos < nwait && n < cap) {
            if (kind == F6_RENDER) { ops[n].r.type = WMTRenderCommandWaitForFence; ops[n].r.fence = f[pos]; ops[n].r.stages = (enum WMTRenderStages)(WMTRenderStageVertex | WMTRenderStageObject); }
            else if (kind == F6_BLIT) { ops[n].b.type = WMTBlitCommandWaitForFence; ops[n].b.fence = f[pos]; }
            else { ops[n].c.type = WMTComputeCommandWaitForFence; ops[n].c.fence = f[pos]; }
            pos++; n++;
        }
        if (pos == nwait && update) {
            if (kind == F6_RENDER) { ops[n].r.type = WMTRenderCommandUpdateFence; ops[n].r.fence = update; ops[n].r.stages = WMTRenderStageFragment; }
            else if (kind == F6_BLIT) { ops[n].b.type = WMTBlitCommandUpdateFence; ops[n].b.fence = update; }
            else { ops[n].c.type = WMTComputeCommandUpdateFence; ops[n].c.fence = update; }
            update = 0; n++;
        }
        if (!n) break;
        for (i = 0; i + 1 < n; i++) ops[i].r.next.ptr = &ops[i + 1];
        if (kind == F6_RENDER) MTLRenderCommandEncoder_encodeCommands(enc, (const struct wmtcmd_base *)&ops[0]);
        else if (kind == F6_BLIT) MTLBlitCommandEncoder_encodeCommands(enc, (const struct wmtcmd_base *)&ops[0]);
        else MTLComputeCommandEncoder_encodeCommands(enc, (const struct wmtcmd_base *)&ops[0]);
    }
}
static void f6_begin(struct mad_exec *e, int kind, obj_handle_t enc) {
    struct mad_queue *q = e->q;
    obj_handle_t waits[MAD_F6_PEND_MAX + 2];
    unsigned nw = 0, i, j, k;
    int other = q->f6_npend >= MAD_F6_PEND_MAX || e->f6_overflow_sync, need;
    for (i = 0; i < q->f6_npend && !other; i++) {
        if (kind == F6_BLIT && q->f6_pend[i].kind == F6_BLIT) other = 1;
        for (j = 0; j < q->f6_pend[i].natt && !other; j++)
            for (k = 0; k < e->f6_natt; k++)
                if (e->f6_att[k] && e->f6_att[k] == q->f6_pend[i].att[j]) { other = 1; if (!e->f6_sync_needed) InterlockedIncrement(&g_f6_att_sync); break; }
    }
    need = e->f6_sync_needed || other;
    InterlockedIncrement(&g_f6_begins);
    g_f6_used = 1;
    if (need && e->f6_sync_needed && !other && (e->f7_reason & 1) && !(e->f7_reason & 2)) {
        unsigned np = q->f6_npend, rw;
        UINT64 m = e->f7_mask & (np >= 64 ? ~0ull : ((1ull << np) - 1));
        rw = e->f7_all ? np : (unsigned)__builtin_popcountll(m);
        InterlockedIncrement(&g_f7_bsync);
        InterlockedIncrement(e->f7_all ? &g_f7_all : rw ? &g_f7_subset : &g_f7_none);
        InterlockedExchangeAdd64(&g_f7_fw6, np); InterlockedExchangeAdd64(&g_f7_fwr, rw);
    }
    if (need) { e->f7_mask = 0; e->f7_all = 0; e->f7_open = 0; e->f7_reason = 0; }
    if (need) {
        if ((e->f6_list_start || e->f6_overflow_sync) && q->device->enc_fence) waits[nw++] = q->device->enc_fence;
        for (i = 0; i < q->f6_npend && i < MAD_F6_PEND_MAX; i++) waits[nw++] = f6_fence(q, q->f6_pend[i].idx);
        f6_encode(enc, kind, waits, nw, 0);
        InterlockedExchangeAdd(&g_fence_waits, (LONG)nw);
        q->f6_npend = 0; e->f6_sync_needed = 0; e->f6_list_start = 0; e->f6_overflow_sync = 0; e->f6_enc_synced = 1;
        InterlockedIncrement(&g_f6_synced);
    } else e->f6_enc_synced = 0;
    e->f6_cur = q->f6_next++ & (MAD_F6_POOL - 1);
}
static void f6_end(struct mad_exec *e, int kind, obj_handle_t enc) {
    struct mad_queue *q = e->q;
    struct mad_f6_pend *p;
    if (q->f6_npend >= MAD_F6_PEND_MAX) {
        obj_handle_t dfence = mad_enc_fence_obj(q->device);
        f6_encode(enc, kind, NULL, 0, dfence ? dfence : f6_fence(q, e->f6_cur));
        InterlockedIncrement(&g_fence_updates);
        e->f6_sync_needed = 1; e->f6_list_start = 1; e->f6_overflow_sync = 1;
        e->f7_all = 1; e->f7_open = 0;
        e->f6_natt = 0;
        return;
    }
    f6_encode(enc, kind, NULL, 0, f6_fence(q, e->f6_cur));
    InterlockedIncrement(&g_fence_updates);
    if (e->f7_open) { e->f7_mask |= 1ull << q->f6_npend; e->f7_open = 0; }
    p = &q->f6_pend[q->f6_npend++];
    p->idx = (unsigned char)e->f6_cur; p->kind = (unsigned char)kind; p->natt = (unsigned char)e->f6_natt;
    memcpy(p->att, e->f6_att, sizeof p->att);
    e->f6_natt = 0;
}
static void f6_join(struct mad_queue *q) {
    obj_handle_t waits[MAD_F6_PEND_MAX + 2], benc, dfence;
    unsigned i, nw = 0;
    if (!q->f6_npend || !q->open_cb) return;
    dfence = mad_enc_fence_obj(q->device);
    benc = MTLCommandBuffer_blitCommandEncoder(q->open_cb);
    if (!benc) return;
    for (i = 0; i < q->f6_npend && i < MAD_F6_PEND_MAX; i++) waits[nw++] = f6_fence(q, q->f6_pend[i].idx);
    f6_encode(benc, F6_BLIT, waits, nw, dfence);
    MTLCommandEncoder_endEncoding(benc);
    q->f6_npend = 0;
    InterlockedIncrement(&g_f6_joins);
}
static void f6_drain(struct mad_exec *e, int kind, obj_handle_t enc) {
    struct mad_queue *q = e->q;
    obj_handle_t waits[MAD_F6_PEND_MAX + 2];
    unsigned i, n = 0;
    if (!q->f6_npend) return;
    for (i = 0; i < q->f6_npend && i < MAD_F6_PEND_MAX; i++) waits[n++] = f6_fence(q, q->f6_pend[i].idx);
    f6_encode(enc, kind, waits, n, 0);
    q->f6_npend = 0;
}
static int f6_rar_only(const struct mad_cmd *c) {
    unsigned k;
    if (g_f6_rar < 0) g_f6_rar = mad_cfg_int_pe("f6-rar", 1) ? 1 : 0;
    if (!g_f6_rar || c->u.barrier.all || !c->u.barrier.n) return 0;
    for (k = 0; k < c->u.barrier.n && k < 8; k++) if (c->u.barrier.cls[k] != BC_RAR) return 0;
    return 1;
}
static void exec_copy_f6_touch(struct mad_exec *e, struct mad_resource *a, struct mad_resource *b) {
    struct mad_resource *res[2] = { a, b };
    unsigned k, i, j;
    if (e->mode != 6) return;
    if (e->benc && !e->f6_enc_synced) {
        int conflict = 0;
        for (k = 0; k < 2 && !conflict; k++) {
            if (!res[k]) continue;
            for (i = 0; i < e->q->f6_npend && !conflict; i++)
                for (j = 0; j < e->q->f6_pend[i].natt; j++)
                    if (e->q->f6_pend[i].att[j] == res[k]) { conflict = 1; break; }
        }
        if (conflict) { e->f6_sync_needed = 1; exec_end(e); }
    }
    if (!e->benc) {
        e->f6_natt = 0;
        for (k = 0; k < 2; k++) if (res[k] && e->f6_natt < 9) e->f6_att[e->f6_natt++] = res[k];
    } else {
        for (k = 0; k < 2; k++) {
            if (!res[k]) continue;
            for (j = 0; j < e->f6_natt && e->f6_att[j] != res[k]; j++) ;
            if (j == e->f6_natt) {
                if (e->f6_natt < 9) e->f6_att[e->f6_natt++] = res[k];
                else e->f6_sync_needed = 1;
            }
        }
    }
}
static void deck_exec_bcd_fx(struct mad_exec *e, const struct mad_cmd *c) {
    struct mad_device *d = e->q->device;
    while (e->npend) exec_flush_clear(e, 0);
    exec_end(e);
    if (e->mode == 6 && e->q->f6_npend) {
        obj_handle_t fence = mad_enc_fence_obj(d);
        if (fence) {
            obj_handle_t sync = MTLCommandBuffer_blitCommandEncoder(e->cb);
            if (!sync) { MAD_SKIP(e); return; }
            obj_handle_t waits[MAD_F6_PEND_MAX + 2];
            unsigned nw = 0, i;
            if ((e->f6_list_start || e->f6_overflow_sync) && d->enc_fence) waits[nw++] = d->enc_fence;
            for (i = 0; i < e->q->f6_npend && i < MAD_F6_PEND_MAX; i++) waits[nw++] = f6_fence(e->q, e->q->f6_pend[i].idx);
            f6_encode(sync, F6_BLIT, waits, nw, fence);
            MTLCommandEncoder_endEncoding(sync);
            InterlockedExchangeAdd(&g_fence_waits, (LONG)nw);
            InterlockedIncrement(&g_fence_updates);
            e->q->f6_npend = 0;
            e->f6_list_start = 0;
            e->f6_sync_needed = 0;
            e->f6_overflow_sync = 0;
            InterlockedIncrement(&g_f6_joins);
        }
    }
    bcd_fx_encode(e, c);
    e->wr_all = 1;
    e->fence_needed = 1;
    if (e->mode == 5) InterlockedExchange(&d->f5_nonrender, 1);
    if (e->mode == 6) {
        e->f6_sync_needed = 1;
        e->f6_list_start = 1;
        e->f6_enc_synced = 0;
        e->f6_natt = 0;
        e->f7_all = 1; e->f7_reason = 2; e->f7_open = 0; e->f7_mask = 0;
    }
}
static int mad_rt_single_layout_policy(const D3D12_RESOURCE_DESC *desc, int ext) {
    UINT sc;
    if (!desc ||
        desc->Dimension != D3D12_RESOURCE_DIMENSION_TEXTURE2D ||
        desc->Layout != D3D12_TEXTURE_LAYOUT_UNKNOWN ||
        desc->SampleDesc.Quality != 0 ||
        desc->DepthOrArraySize == 0) return 0;
    sc = desc->SampleDesc.Count ? desc->SampleDesc.Count : 1u;
    if (!ext) {
        if (desc->SampleDesc.Count != 1 || desc->DepthOrArraySize != 1 || desc->MipLevels != 1) return 0;
        if (desc->Flags != D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET) return 0;
        switch (desc->Format) {
        case DXGI_FORMAT_R16G16B16A16_FLOAT:
        case DXGI_FORMAT_R11G11B10_FLOAT:
        case DXGI_FORMAT_R10G10B10A2_UNORM:
            return 1;
        default:
            return 0;
        }
    }
    if (sc != 1u && sc != 2u && sc != 4u && sc != 8u) return 0;
    if (sc > 1u && desc->MipLevels > 1u) return 0;
    if (desc->Flags == D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET ||
        (desc->Flags == D3D12_RESOURCE_FLAG_NONE && sc == 1u)) {
        switch (desc->Format) {
        case DXGI_FORMAT_R16G16B16A16_FLOAT:
        case DXGI_FORMAT_R11G11B10_FLOAT:
        case DXGI_FORMAT_R10G10B10A2_UNORM:
        case DXGI_FORMAT_R8G8B8A8_UNORM:
        case DXGI_FORMAT_B8G8R8A8_UNORM:
        case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
        case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
        case DXGI_FORMAT_R16G16_FLOAT:
        case DXGI_FORMAT_R32_FLOAT:
        case DXGI_FORMAT_R16_FLOAT:
        case DXGI_FORMAT_R8_UNORM:
        case DXGI_FORMAT_R8G8_UNORM:
        case DXGI_FORMAT_R16G16_UNORM:
        case DXGI_FORMAT_R16G16B16A16_UNORM:
        case DXGI_FORMAT_R16G16B16A16_SNORM:
        case DXGI_FORMAT_R32G32_FLOAT:
        case DXGI_FORMAT_R32G32B32A32_FLOAT:
            return 1;
        default:
            return 0;
        }
    }
    if (desc->Flags == D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL ||
        desc->Flags == (D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL | D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE)) {
        switch (desc->Format) {
        case DXGI_FORMAT_D32_FLOAT:
        case DXGI_FORMAT_D16_UNORM:
            return 1;
        default:
            return 0;
        }
    }
    return 0;
}
#endif

/* ---- 5. Wave 3B functions (extracted verbatim when opt_extracted_wave3.h exists) ---- */
#if defined(DECK_OPT_EXTRACTED) && defined(__has_include) && __has_include("opt_extracted_wave3.h")
#define DECK_OPT_HAVE_WAVE3_EXTRACTED 1
#define MAD_RING_POOL_CAP_NORMAL   64u
#define MAD_RING_POOL_CAP_PRESSURE 16u
#define MAD_RING_POOL_CAP_HIGH      4u
#define MAD_PENDING_CAP            16u
#define MAD_PENDING_HIGH_WATER      8u
#define MAD_ROLLING_RETIRE_MAX      4u
static volatile LONG g_ring_trimmed;
enum { IFR_USED, IFR_TESS_IND, IFR_NOT_DRAWN, IFR_ONE_RECORD, IFR_DIAG, IFR_DUMP, IFR_CAPTURE, IFR_COMPUTE,
       IFR_NO_ENCODER, IFR_GS_EMU, IFR_DXBC_TESS, IFR_BACKEND, IFR_NO_IB,
       IFR_CMDSIG, IFR_COUNT_BUF, IFR_BOUNDS, IFR_N };
#include "opt_extracted_wave3.h"
#else
#define MAD_RING_POOL_CAP_NORMAL   64u
#define MAD_RING_POOL_CAP_PRESSURE 16u
#define MAD_RING_POOL_CAP_HIGH      4u
#define MAD_PENDING_CAP            16u
#define MAD_PENDING_HIGH_WATER      8u
#define MAD_ROLLING_RETIRE_MAX      4u
static volatile LONG g_ring_trimmed;
enum { IFR_USED, IFR_TESS_IND, IFR_NOT_DRAWN, IFR_ONE_RECORD, IFR_DIAG, IFR_DUMP, IFR_CAPTURE, IFR_COMPUTE,
       IFR_NO_ENCODER, IFR_GS_EMU, IFR_DXBC_TESS, IFR_BACKEND, IFR_NO_IB,
       IFR_CMDSIG, IFR_COUNT_BUF, IFR_BOUNDS, IFR_N };

static unsigned mad_ring_pool_limit_for_pressure(int pressure) {
    if (pressure >= 3) return 0u;
    if (pressure == 2) return MAD_RING_POOL_CAP_HIGH;
    if (pressure >= 1) return MAD_RING_POOL_CAP_PRESSURE;
    return MAD_RING_POOL_CAP_NORMAL;
}
static void mad_ring_release_victims(struct mad_device *d, const obj_handle_t *victims, unsigned nv, int counted_trim) {
    unsigned i;
    if (!nv) return;
    for (i = 0; i < nv; i++) if (victims[i]) {
        mad_unresident(d, victims[i]);
        NSObject_release(victims[i]);
    }
    InterlockedExchangeAdd(&g_ring_chunks, -(LONG)nv);
    if (counted_trim) InterlockedExchangeAdd(&g_ring_trimmed, (LONG)nv);
}
static int mad_ring_reclaim_retired(struct mad_device *d, unsigned limit, struct mad_ringchunk *take_one) {
    UINT64 done;
    int got = 0;
    if (!d) return 0;
    done = mad_gpu_completed(d);
    for (;;) {
        obj_handle_t victims[64];
        unsigned nv = 0, i = 0;
        EnterCriticalSection(&d->ring_lock);
        while (i < d->nring_retired && nv < 64) {
            if (d->ring_retired[i].serial <= done) {
                struct mad_ringchunk c = d->ring_retired[i];
                d->ring_retired[i] = d->ring_retired[--d->nring_retired];
                c.serial = 0;
                if (take_one && !got) {
                    *take_one = c;
                    got = 1;
                } else if (d->nring_pool < limit &&
                           mad_grow((void **)&d->ring_pool, &d->ring_pool_cap, d->nring_pool + 1, sizeof *d->ring_pool)) {
                    d->ring_pool[d->nring_pool++] = c;
                } else {
                    victims[nv++] = c.buf;
                }
            } else {
                i++;
            }
        }
        while (d->nring_pool > limit && nv < 64)
            victims[nv++] = d->ring_pool[--d->nring_pool].buf;
        if (take_one && !got && d->nring_pool) {
            *take_one = d->ring_pool[--d->nring_pool];
            got = 1;
        }
        LeaveCriticalSection(&d->ring_lock);
        mad_ring_release_victims(d, victims, nv, 1);
        if (nv < 64) break;
    }
    return got;
}
static unsigned mad_ring_pool_trim(struct mad_device *d, int pressure) {
    unsigned limit = mad_ring_pool_limit_for_pressure(pressure);
    unsigned freed = 0;
    if (!d) return 0;
    for (;;) {
        obj_handle_t victims[64];
        unsigned nv = 0;
        EnterCriticalSection(&d->ring_lock);
        while (d->nring_pool > limit && nv < 64)
            victims[nv++] = d->ring_pool[--d->nring_pool].buf;
        LeaveCriticalSection(&d->ring_lock);
        if (!nv) break;
        mad_ring_release_victims(d, victims, nv, 1);
        freed += nv;
    }
    return freed;
}
static void mad_ring_pool_put_chunks(struct mad_device *d, const struct mad_ringchunk *chunks, unsigned nchunks) {
    unsigned limit, pos = 0;
    int need_reclaim = 0;
    if (!d) return;
    limit = mad_ring_pool_limit_for_pressure(mad_ring_pressure_now(d));
    while (pos < nchunks) {
        obj_handle_t victims[64];
        unsigned nv = 0;
        EnterCriticalSection(&d->ring_lock);
        while (pos < nchunks && nv < 64) {
            struct mad_ringchunk c = chunks[pos++];
            c.serial = 0;
            if (d->nring_pool < limit &&
                mad_grow((void **)&d->ring_pool, &d->ring_pool_cap, d->nring_pool + 1, sizeof *d->ring_pool)) {
                d->ring_pool[d->nring_pool++] = c;
            } else {
                victims[nv++] = c.buf;
            }
        }
        while (d->nring_pool > limit && nv < 64)
            victims[nv++] = d->ring_pool[--d->nring_pool].buf;
        if (d->nring_retired >= 32 || d->nring_pool > limit) need_reclaim = 1;
        LeaveCriticalSection(&d->ring_lock);
        mad_ring_release_victims(d, victims, nv, 1);
    }
    if (need_reclaim) mad_ring_reclaim_retired(d, limit, NULL);
}
static void mad_ring_release_all(struct mad_device *d) {
    if (!d) return;
    for (;;) {
        obj_handle_t victims[64];
        unsigned nv = 0;
        EnterCriticalSection(&d->ring_lock);
        while (d->nring_pool && nv < 64) victims[nv++] = d->ring_pool[--d->nring_pool].buf;
        while (d->nring_retired && nv < 64) victims[nv++] = d->ring_retired[--d->nring_retired].buf;
        LeaveCriticalSection(&d->ring_lock);
        if (!nv) break;
        mad_ring_release_victims(d, victims, nv, 0);
    }
}
static int mad_ring_chunk_get(struct mad_device *d, struct mad_ringchunk *out) {
    struct WMTBufferInfo bi;
    int got = 0, has_retired = 0;
    EnterCriticalSection(&d->ring_lock);
    if (d->nring_pool) { *out = d->ring_pool[--d->nring_pool]; got = 1; }
    else has_retired = d->nring_retired > 0;
    LeaveCriticalSection(&d->ring_lock);
    if (got) return 1;
    if (has_retired) {
        unsigned limit = mad_ring_pool_limit_for_pressure(mad_ring_pressure_now(d));
        if (mad_ring_reclaim_retired(d, limit, out)) return 1;
    }
    memset(&bi, 0, sizeof bi);
    bi.length = MAD_ARG_RING_BYTES;
    bi.options = WMTResourceStorageModeShared;
    out->buf = MTLDevice_newBuffer(d->mtl_device, &bi);
    if (!out->buf || !bi.memory.ptr) {
        if (out->buf) { NSObject_release(out->buf); out->buf = 0; }
        return 0;
    }
    mad_resident(d, out->buf);
    InterlockedIncrement(&g_ring_chunks);
    out->cpu = bi.memory.ptr; out->gpu = bi.gpu_address; out->serial = 0;
    return 1;
}
static void mad_ring_retire(struct mad_device *d, struct mad_list *l, UINT64 serial) {
    unsigned pos = 0, n = l->nrings;
    while (pos < n) {
        obj_handle_t victims[64];
        unsigned nv = 0;
        EnterCriticalSection(&d->ring_lock);
        while (pos < n && nv < 64) {
            if (mad_grow((void **)&d->ring_retired, &d->ring_retired_cap, d->nring_retired + 1, sizeof *d->ring_retired)) {
                struct mad_ringchunk *c = &d->ring_retired[d->nring_retired++];
                c->buf = l->rings[pos]; c->cpu = l->ring_cpu[pos]; c->gpu = l->ring_gpu[pos]; c->serial = serial;
            } else {
                victims[nv++] = l->rings[pos];
            }
            pos++;
        }
        LeaveCriticalSection(&d->ring_lock);
        mad_ring_release_victims(d, victims, nv, 0);
    }
    l->nrings = 0; l->ring_used = 0; l->ring_q = NULL;
}
static void mad_ring_park(struct mad_queue *q, struct mad_list *l) {
    unsigned k;
    if (!mad_grow((void **)&q->ring_parked, &q->ring_parked_cap, q->nring_parked + l->nrings, sizeof *q->ring_parked))
        return;
    for (k = 0; k < l->nrings; k++) {
        struct mad_ringchunk *c = &q->ring_parked[q->nring_parked++];
        c->buf = l->rings[k]; c->cpu = l->ring_cpu[k]; c->gpu = l->ring_gpu[k]; c->serial = 0;
    }
    l->nrings = 0; l->ring_used = 0; l->ring_q = NULL;
}
static void mad_ring_unpark(struct mad_queue *q, UINT64 serial) {
    struct mad_device *d = q->device;
    unsigned pos = 0, n = q->nring_parked;
    int need_reclaim = 0;
    if (!serial) serial = q->last_serial;
    while (pos < n) {
        obj_handle_t victims[64];
        unsigned nv = 0;
        EnterCriticalSection(&d->ring_lock);
        while (pos < n && nv < 64) {
            if (mad_grow((void **)&d->ring_retired, &d->ring_retired_cap, d->nring_retired + 1, sizeof *d->ring_retired)) {
                struct mad_ringchunk *c = &d->ring_retired[d->nring_retired++];
                *c = q->ring_parked[pos]; c->serial = serial;
            } else {
                victims[nv++] = q->ring_parked[pos].buf;
            }
            pos++;
        }
        if (d->nring_retired >= 32 || d->nring_pool > MAD_RING_POOL_CAP_PRESSURE) need_reclaim = 1;
        LeaveCriticalSection(&d->ring_lock);
        mad_ring_release_victims(d, victims, nv, 0);
    }
    q->nring_parked = 0;
    if (need_reclaim) {
        unsigned limit = mad_ring_pool_limit_for_pressure(mad_ring_pressure_now(d));
        mad_ring_reclaim_retired(d, limit, NULL);
    }
}
static void mad_ring_pool_put(struct mad_device *d, struct mad_list *l) {
    unsigned pos = 0, n = l->nrings;
    while (pos < n) {
        struct mad_ringchunk batch[64];
        unsigned nb = 0;
        while (pos < n && nb < 64) {
            batch[nb].buf = l->rings[pos];
            batch[nb].cpu = l->ring_cpu[pos];
            batch[nb].gpu = l->ring_gpu[pos];
            batch[nb].serial = 0;
            nb++; pos++;
        }
        mad_ring_pool_put_chunks(d, batch, nb);
    }
    l->nrings = 0; l->ring_used = 0; l->ring_q = NULL;
}

static int mad_pending_cb_ready(struct mad_device *d, obj_handle_t cb, UINT64 serial, UINT64 done) {
    if (serial != 0 && d->gpu_event) return done >= serial;
    {
        enum WMTCommandBufferStatus st = MTLCommandBuffer_status(cb);
        return st == WMTCommandBufferStatusCompleted || st == WMTCommandBufferStatusError;
    }
}
static unsigned mad_queue_retire_pending(struct mad_queue *q, int rolling) {
    struct mad_device *d;
    unsigned reclaimed = 0;
    if (!q || !q->npending || !q->device) return 0;
    d = q->device;
    if (!rolling) {
        if (q->npending < MAD_PENDING_CAP) return 0;
        for (unsigned k = 0; k < q->npending; k++) mad_cb_retire(d, q->pending[k]);
        reclaimed = q->npending;
        q->npending = 0;
        mad_mheap_reclaim(d, 0);
        return reclaimed;
    }
    if (q->npending >= MAD_PENDING_HIGH_WATER) {
        UINT64 done = d->gpu_event ? mad_gpu_completed(d) : 0;
        unsigned ready = 0;
        while (ready < q->npending && mad_pending_cb_ready(d, q->pending[ready], q->pending_serial[ready], done))
            ready++;
        if (ready) {
            for (unsigned k = 0; k < ready; k++) mad_cb_retire(d, q->pending[k]);
            {
                unsigned rem = q->npending - ready;
                if (rem) {
                    memmove(&q->pending[0], &q->pending[ready], rem * sizeof q->pending[0]);
                    memmove(&q->pending_serial[0], &q->pending_serial[ready], rem * sizeof q->pending_serial[0]);
                }
                q->npending = rem;
            }
            InterlockedExchangeAdd(&g_rr_nonblock, (LONG)ready);
            reclaimed += ready;
        }
    }
    if (q->npending >= MAD_PENDING_CAP) {
        unsigned blocked = 1;
        mad_cb_retire(d, q->pending[0]);
        {
            UINT64 done = d->gpu_event ? mad_gpu_completed(d) : 0;
            while (blocked < MAD_ROLLING_RETIRE_MAX && blocked < q->npending &&
                   mad_pending_cb_ready(d, q->pending[blocked], q->pending_serial[blocked], done)) {
                mad_cb_retire(d, q->pending[blocked]);
                blocked++;
            }
        }
        {
            unsigned rem = q->npending - blocked;
            if (rem) {
                memmove(&q->pending[0], &q->pending[blocked], rem * sizeof q->pending[0]);
                memmove(&q->pending_serial[0], &q->pending_serial[blocked], rem * sizeof q->pending_serial[0]);
            }
            q->npending = rem;
        }
        InterlockedExchangeAdd(&g_rr_blocking, (LONG)blocked);
        reclaimed += blocked;
    }
    if (reclaimed) {
        InterlockedExchangeAdd(&g_rr_retired, (LONG)reclaimed);
        mad_mheap_reclaim(d, 0);
        mad_ring_pool_trim(d, mad_ring_pressure_now(d));
    }
    return reclaimed;
}

static int mad_cmdsig_indirect_fast_ok(const D3D12_COMMAND_SIGNATURE_DESC *desc,
                                       const D3D12_INDIRECT_ARGUMENT_DESC *args) {
    UINT min_bytes;
    if (!desc || !args || desc->NumArgumentDescs != 1) return 0;
    switch (args[0].Type) {
    case D3D12_INDIRECT_ARGUMENT_TYPE_DRAW:         min_bytes = 16u; break;
    case D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED: min_bytes = 20u; break;
    case D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH:     min_bytes = 12u; break;
    default: return 0;
    }
    if (desc->ByteStride != 0 && (desc->ByteStride < min_bytes || (desc->ByteStride & 3u) != 0))
        return 0;
    return 1;
}
static int mad_indirect_args_bounds_ok(const struct mad_cmd *c) {
    UINT64 rec_bytes, span;
    if (!c || c->u.ind.count < 2 || !c->u.ind.args || !c->u.ind.args->buffer) return 0;
    rec_bytes = c->kind == MC_DISPATCH_INDIRECT ? 12ull
              : c->kind == MC_DRAW_INDEXED_INDIRECT ? 20ull : 16ull;
    if (c->u.ind.stride < rec_bytes || (c->u.ind.stride & 3u) || (c->u.ind.off & 3u)) return 0;
    if (c->u.ind.args->size < rec_bytes || c->u.ind.off > c->u.ind.args->size - rec_bytes) return 0;
    span = (UINT64)(c->u.ind.count - 1u) * (UINT64)c->u.ind.stride;
    return span <= (c->u.ind.args->size - rec_bytes) - c->u.ind.off;
}
static int exec_indirect_fast_why(struct mad_exec *e, const struct mad_cmd *c) {
    if (c->u.ind.count < 2) return IFR_ONE_RECORD;
    if (!c->u.ind.sig_ok) return IFR_CMDSIG;
    if (c->u.ind.cnt) return IFR_COUNT_BUF;
    if (!mad_indirect_args_bounds_ok(c)) return IFR_BOUNDS;
    if (g_census_on || g_fault_diag || g_skip_ps_state > 0 || g_sd_state > 0 || g_skin_check > 0 || e->sk) return IFR_DIAG;
    if (g_capture_on) return IFR_CAPTURE;
    if ((g_list_seq <= 3 || (g_mad_auto_dump && g_list_seq >= 12000 && g_list_seq < 12400)) && g_dump_draws < 40000) return IFR_DUMP;
    if (e->cap_after || e->cap_after_cs || e->ncap_after_buf || e->ncap_after_tex) return IFR_CAPTURE;
    if (c->kind == MC_DISPATCH_INDIRECT)
        return e->cenc && e->cpso && e->cpso->cps &&
               (e->cpso->backend == MADEIRA_IR_BACKEND_MSC || e->cpso->backend == MADEIRA_IR_BACKEND_AIRCONV)
               ? IFR_USED : IFR_COMPUTE;
    if (!e->renc || !e->pso || !e->pso->rps) return IFR_NO_ENCODER;
    if (g_attachless_split > 0 && !e->enc_nrt && !e->enc_depth) return IFR_DIAG;
    if (e->pso->gs_emu) return IFR_GS_EMU;
    if (e->pso->tess || e->pso->tess_strip || e->pso->has_tess ||
        e->topo >= D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST) return IFR_DXBC_TESS;
    if (e->pso->backend != MADEIRA_IR_BACKEND_AIRCONV && e->pso->backend != MADEIRA_IR_BACKEND_MSC) return IFR_BACKEND;
    return c->kind == MC_DRAW_INDIRECT || (c->kind == MC_DRAW_INDEXED_INDIRECT && e->ib && e->ib->buffer) ? IFR_USED : IFR_NO_IB;
}

static int mad_cmd_names(const struct mad_cmd *c, const struct mad_resource *r) {
    unsigned k;
    switch (c->kind) {
    case MC_BARRIER:
        if (c->u.barrier.all && c->u.barrier.cls_noref != BC_RAW_UAV) return 1;
        for (k = 0; k < c->u.barrier.n && k < 8; k++) if (c->u.barrier.res[k] == r) return 1;
        return 0;
    case MC_BCD_FX: return c->u.fx->color==r || c->u.fx->depth==r || c->u.fx->motion==r ||
                           c->u.fx->exposure==r || c->u.fx->mask==r || c->u.fx->output==r;
    case MC_COPY_T2T: case MC_RESOLVE: return c->u.tt.src == r || c->u.tt.dst == r;
    case MC_COPY_B2T: case MC_COPY_T2B: return c->u.bt.tex == r || c->u.bt.buf == r;
    case MC_COPY_BB: return c->u.bb.src == r || c->u.bb.dst == r;
    case MC_FILL_BB: return c->u.fill.res == r;
    case MC_FILL_TEX: return c->u.filltex.res == r;
    case MC_CLEAR_RT: case MC_CLEAR_DS: return c->u.clear.res == r;
    case MC_DISCARD: return c->u.discard.res == r;
    case MC_WBI: return c->u.wbi.res == r;
    default: return 0;
    }
}
static UINT mad_discard_whole(const struct mad_resource *r, const D3D12_DISCARD_REGION *region) {
    UINT mips, layers, planes;
    UINT64 total;
    if (!region) return 1;
    if (region->NumRects) return 0;
    mips = r->desc.MipLevels > r->tex_mips ? r->desc.MipLevels : r->tex_mips;
    if (!mips) mips = 1;
    layers = r->desc.Dimension == D3D12_RESOURCE_DIMENSION_TEXTURE3D ? 1 : (r->desc.DepthOrArraySize ? r->desc.DepthOrArraySize : 1);
    planes = r->is_depth && r->has_stencil ? 2 : 1;
    total = (UINT64)mips * (UINT64)layers * (UINT64)planes;
    return region->FirstSubresource == 0 && (UINT64)region->NumSubresources >= total;
}
static int mad_rts_has_res(const struct mad_cmd *c, const struct mad_resource *r) {
    unsigned k;
    if (c->u.rts.depth == r) return 1;
    for (k = 0; k < c->nrt && k < 8; k++) if (IDECK_RT_SLOT(c->u.rts, k) == r) return 1;
    return 0;
}
static int mad_rts_matches_targets(const struct mad_cmd *rts,
                                   struct mad_resource *const *rt, const struct mad_rtvp *rtp, UINT nrt,
                                   const struct mad_resource *depth, const struct mad_rtvp *dp) {
    unsigned i;
    if (!rts || rts->nrt != nrt || rts->u.rts.depth != depth) return 0;
    for (i = 0; i < nrt; i++) if (IDECK_RT_SLOT(rts->u.rts, i) != rt[i] || !mad_rtvp_eq(&IDECK_RT_PART(rts->u.rts, i), &rtp[i])) return 0;
    if (depth && !mad_rtvp_eq(&rts->u.rts.dv, dp)) return 0;
    return 1;
}
static int mad_rp_tbdr_load_dontcare(const struct mad_resource *r, int is_discarded, int rp_discard_on, int tbdr_opt_on) {
    if (!r || !is_discarded) return 0;
    if (rp_discard_on) return 1;
    if (!tbdr_opt_on) return 0;
    if (r->is_swapchain || r->borrowed) return 0;
    return 1;
}
static int mad_rp_tbdr_store_dead(const struct mad_exec *e, const struct mad_resource *r, const struct mad_rtvp *v, int aspect) {
    const struct mad_list *l;
    unsigned j, steps = 0, other_clears = 0;
    int in_pass = 1, cur_same = 1, rebound = 1, saw_discard_in_pass = 0;
    int can_shader_read;
    if (!e || !r || !r->texture || !v) return 0;
    l = e->l;
    if (!l || l->has_bundle) return 0;
    if (r->is_swapchain || r->borrowed || r->placed_heap) return 0;
    if (r->desc.Flags & (D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS))
        return 0;
    if (e->q && e->q->device && e->q->device->has_query_heaps) return 0;
    if (g_capture_on || g_fault_diag || g_census_on || g_sd_state > 0 || g_skin_check > 0 || e->sk) return 0;
    if (e->q && e->q->rp_next && mad_rp_carry_on()) return 0;
    if (!e->nrt && !e->depth) return 0;
    can_shader_read = (r->srv_slot != 0 || r->uav_slot != 0 ||
                       !(r->desc.Flags & D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE));
    for (j = e->cur + 1; j < l->ncmds; j++) {
        const struct mad_cmd *c = &l->cmds[j];
        if (++steps > 512) return 0;
        switch (c->kind) {
        case MC_PSO: case MC_ROOT: case MC_HEAPS: case MC_VP: case MC_SCISSOR: case MC_TOPO:
        case MC_IB: case MC_VB: case MC_ROOTSIG: case MC_ROOT_CONST: case MC_DEPTH_BOUNDS: case MC_STENCIL_REF:
        case MC_CROOTSIG: case MC_CROOT: case MC_CROOT_CONST: case MC_BLEND_FACTOR: case MC_CBV_LATCH:
            break;
        case MC_RTS:
            rebound = mad_rts_has_res(c, r);
            if (!c->nrt && !c->u.rts.depth) {
                if (in_pass) {
                    in_pass = 0; cur_same = 0;
                    if (saw_discard_in_pass) return 1;
                }
            } else if (in_pass) {
                cur_same = mad_rts_matches_targets(c, e->rt, e->rtp, e->nrt, e->depth, &e->dp);
            }
            break;
        case MC_DRAW: case MC_DRAW_INDEXED:
            if ((c->kind == MC_DRAW && !c->u.draw.icount) || (c->kind == MC_DRAW_INDEXED && !c->u.drawi.inst))
                break;
            if (in_pass && cur_same) {
                saw_discard_in_pass = 0;
                break;
            }
            if (in_pass) {
                in_pass = 0;
                if (saw_discard_in_pass) return 1;
            }
            if (rebound || can_shader_read) return 0;
            break;
        case MC_DRAW_INDIRECT: case MC_DRAW_INDEXED_INDIRECT:
            if (in_pass && !cur_same && saw_discard_in_pass) return 1;
            return 0;
        case MC_DISPATCH: case MC_DISPATCH_INDIRECT:
            if (in_pass && saw_discard_in_pass) return 1;
            return 0;
        case MC_DISCARD:
            if (c->u.discard.res != r) break;
            if (!c->u.discard.whole) return 0;
            if (in_pass) saw_discard_in_pass = 1;
            else return 1;
            break;
        case MC_CLEAR_RT: case MC_CLEAR_DS:
            if (c->u.clear.res != r) {
                if (in_pass && (c->u.clear.nrect || !mad_clear_defer_on() || e->npend + ++other_clears >= 16)) {
                    in_pass = 0;
                    if (saw_discard_in_pass) return 1;
                }
                break;
            }
            if (in_pass && saw_discard_in_pass) return 1;
            if (c->u.clear.nrect || !mad_rtvp_eq(&c->u.clear.v, v)) return 0;
            if (!aspect) return c->kind == MC_CLEAR_RT ? 1 : 0;
            if (c->kind != MC_CLEAR_DS) return 0;
            if (r->has_stencil) {
                const UINT8 both = (UINT8)(D3D12_CLEAR_FLAG_DEPTH | D3D12_CLEAR_FLAG_STENCIL);
                return (c->u.clear.flags & both) == both ? 1 : 0;
            }
            return (aspect == 1 && (c->u.clear.flags & D3D12_CLEAR_FLAG_DEPTH)) ? 1 : 0;
        case MC_BARRIER:
            if (in_pass) {
                in_pass = 0;
                if (saw_discard_in_pass) return 1;
            }
            if (c->u.barrier.all) return 0;
            for (unsigned k = 0; k < c->u.barrier.n && k < 8; k++)
                if (c->u.barrier.res[k] == r) return 0;
            break;
        case MC_COPY_BB: case MC_COPY_B2T: case MC_COPY_T2B: case MC_COPY_T2T:
        case MC_RESOLVE: case MC_FILL_BB: case MC_FILL_TEX: case MC_WBI: case MC_BCD_FX:
            if (in_pass) {
                in_pass = 0;
                if (saw_discard_in_pass) return 1;
            }
            if (mad_cmd_names(c, r)) return 0;
            break;
        case MC_QUERY_BEGIN: case MC_QUERY_END: case MC_QUERY_RESOLVE:
            return 0;
        default:
            return 0;
        }
    }
    return saw_discard_in_pass ? 1 : 0;
}
static void exec_rp_tbdr_apply_stores(const struct mad_exec *e, struct WMTRenderPassInfo *rpi) {
    UINT i;
    LONG dropped = 0;
    for (i = 0; i < e->nrt && i < 8; i++) {
        if (!e->rt[i] || !rpi->colors[i].texture || rpi->colors[i].store_action != WMTStoreActionStore) continue;
        if (mad_rp_tbdr_store_dead(e, e->rt[i], &e->rtp[i], 0)) {
            rpi->colors[i].store_action = WMTStoreActionDontCare;
            dropped++;
        }
    }
    if (e->depth && rpi->depth.texture) {
        if (rpi->depth.store_action == WMTStoreActionStore && mad_rp_tbdr_store_dead(e, e->depth, &e->dp, 1)) {
            rpi->depth.store_action = WMTStoreActionDontCare;
            dropped++;
        }
        if (e->depth->has_stencil && rpi->stencil.texture &&
            rpi->stencil.store_action == WMTStoreActionStore && mad_rp_tbdr_store_dead(e, e->depth, &e->dp, 2)) {
            rpi->stencil.store_action = WMTStoreActionDontCare;
            dropped++;
        }
    }
    if (dropped) InterlockedExchangeAdd(&g_tbdr_nostore_att, dropped);
}
#endif

static void exec_end(struct mad_exec *e) {
    g_end_calls++;
    if (e->renc) { f6_end(e, F6_RENDER, e->renc); MTLCommandEncoder_endEncoding(e->renc); e->renc = 0; }
    if (e->benc) { f6_end(e, F6_BLIT, e->benc); MTLCommandEncoder_endEncoding(e->benc); e->benc = 0; }
    if (e->cenc) { f6_end(e, F6_COMPUTE, e->cenc); MTLCommandEncoder_endEncoding(e->cenc); e->cenc = 0; }
}

/* ==== TEST 1: Hardened fence-chain state machine =========================== */
static void test_fence_chain_state_machine(void) {
    struct mad_device dev = { .mtl_device = 1, .enc_fence = 0x999 };
    struct mad_queue q = { .device = &dev, .open_cb = 0x777 };
    struct mad_resource res[300];
    memset(res, 0, sizeof res);
    for (unsigned i = 0; i < 300; i++) res[i].id = i + 1;

    /* 1A. RT -> independent RT overlap (0 waits), then RT -> SRV barrier syncs both */
    trace_reset();
    struct mad_exec e = { .q = &q, .cb = 0x777, .mode = 6, .f6_sync_needed = 1, .f6_list_start = 1 };
    e.f6_att[0] = &res[0]; e.f6_natt = 1;
    f6_begin(&e, F6_RENDER, 0x101);
    assert(e.f6_enc_synced == 1 && g_fence_waits == 1 && g_trace[0].fence == dev.enc_fence);
    obj_handle_t f0 = q.f6_pool[e.f6_cur];
    f6_end(&e, F6_RENDER, 0x101);
    if (!f0) f0 = q.f6_pool[q.f6_pend[0].idx];
    assert(q.f6_npend == 1 && f0 != 0);

    unsigned waits_before = (unsigned)g_fence_waits;
    e.f6_att[0] = &res[1]; e.f6_natt = 1;
    f6_begin(&e, F6_RENDER, 0x102);
    assert(e.f6_enc_synced == 0 && (unsigned)g_fence_waits == waits_before);
    f6_end(&e, F6_RENDER, 0x102);
    obj_handle_t f1 = q.f6_pool[q.f6_pend[1].idx];
    assert(q.f6_npend == 2 && f1 != 0 && f1 != f0);

    /* Read-to-read barrier check */
    struct mad_cmd rar = {0};
    rar.u.barrier.n = 2; rar.u.barrier.cls[0] = BC_RAR; rar.u.barrier.cls[1] = BC_RAR;
    g_f6_rar = -1; g_cfg_f6_rar = 1;
    assert(f6_rar_only(&rar) == 1);
    g_f6_rar = -1; g_cfg_f6_rar = 0;
    assert(f6_rar_only(&rar) == 0);
    g_f6_rar = -1; g_cfg_f6_rar = 1;
    rar.u.barrier.cls[1] = BC_RAW_ATT;
    assert(f6_rar_only(&rar) == 0);
    rar.u.barrier.cls[1] = BC_RAR; rar.u.barrier.all = 1;
    assert(f6_rar_only(&rar) == 0);

    /* RT -> SRV barrier: next pass waits for both f0 and f1 */
    e.f6_sync_needed = 1;
    e.f6_att[0] = &res[2]; e.f6_natt = 1;
    unsigned t0 = g_ntrace;
    f6_begin(&e, F6_RENDER, 0x103);
    assert(q.f6_npend == 0 && e.f6_enc_synced == 1);
    assert(g_ntrace - t0 == 2);
    assert(g_trace[t0].fence == f0 && g_trace[t0 + 1].fence == f1);
    assert(!g_trace[t0].is_update && (g_trace[t0].stages == (WMTRenderStageVertex | WMTRenderStageObject)));
    f6_end(&e, F6_RENDER, 0x103);
    assert(q.f6_npend == 1);

    /* 1B. Same-RT reuse without barrier must still sync via attachment match */
    e.f6_att[0] = &res[2]; e.f6_natt = 1;
    long att_before = g_f6_att_sync;
    f6_begin(&e, F6_RENDER, 0x104);
    assert(e.f6_enc_synced == 1 && g_f6_att_sync == att_before + 1 && q.f6_npend == 0);
    f6_end(&e, F6_RENDER, 0x104);

    /* 1C. UAV -> Compute: barrier closes encoder and next compute waits for previous */
    e.f6_natt = 0; e.f6_sync_needed = 1;
    f6_begin(&e, F6_COMPUTE, 0x201);
    f6_end(&e, F6_COMPUTE, 0x201);
    obj_handle_t fc1 = q.f6_pool[q.f6_pend[0].idx];
    e.f6_sync_needed = 1; e.f6_natt = 0;
    t0 = g_ntrace;
    f6_begin(&e, F6_COMPUTE, 0x202);
    assert(g_ntrace - t0 == 1 && g_trace[t0].enc_kind == 2 && g_trace[t0].fence == fc1 && !g_trace[t0].is_update);
    f6_end(&e, F6_COMPUTE, 0x202);

    /* 1D. Blit -> Draw and Render -> open-Blit overlap without explicit barrier */
    f6_join(&q);
    assert(q.f6_npend == 0);
    e.f6_sync_needed = 0; e.f6_list_start = 0; e.benc = 0;
    exec_copy_f6_touch(&e, &res[10], &res[11]);
    assert(e.f6_natt == 2 && e.f6_att[0] == &res[10] && e.f6_att[1] == &res[11]);
    e.benc = 0x301;
    f6_begin(&e, F6_BLIT, e.benc);
    exec_end(&e);
    assert(q.f6_npend == 1 && q.f6_pend[0].kind == F6_BLIT);
    obj_handle_t fb1 = q.f6_pool[q.f6_pend[0].idx];
    e.f6_att[0] = &res[11]; e.f6_natt = 1;
    t0 = g_ntrace;
    f6_begin(&e, F6_RENDER, 0x105);
    assert(e.f6_enc_synced == 1 && g_ntrace - t0 == 1 && g_trace[t0].fence == fb1);
    f6_end(&e, F6_RENDER, 0x105);
    exec_copy_f6_touch(&e, &res[12], &res[13]);
    e.benc = 0x302;
    f6_begin(&e, F6_BLIT, e.benc);
    assert(e.f6_enc_synced == 0);
    exec_copy_f6_touch(&e, &res[11], &res[14]);
    assert(e.benc == 0 && e.f6_sync_needed == 1);
    f6_join(&q);
    assert(q.f6_npend == 0);

    /* 1E. Pending capacity 64, 128-slot pool uniqueness, chunked f6_encode (>47 waits) */
    trace_reset();
    e.f6_sync_needed = 0; e.f6_list_start = 0; e.f6_overflow_sync = 0;
    obj_handle_t seen_fences[MAD_F6_PEND_MAX];
    for (unsigned i = 0; i < MAD_F6_PEND_MAX; i++) {
        e.f6_att[0] = &res[20 + i]; e.f6_natt = 1;
        f6_begin(&e, F6_RENDER, 0x400 + i);
        assert(e.f6_enc_synced == 0);
        f6_end(&e, F6_RENDER, 0x400 + i);
        assert(q.f6_npend == i + 1);
        seen_fences[i] = q.f6_pool[q.f6_pend[i].idx];
        for (unsigned j = 0; j < i; j++) assert(seen_fences[i] != seen_fences[j]);
    }
    e.f6_list_start = 1;
    e.f6_att[0] = &res[200]; e.f6_natt = 1;
    t0 = g_ntrace;
    unsigned calls_before = g_encode_calls;
    f6_begin(&e, F6_RENDER, 0x4ff);
    assert(e.f6_enc_synced == 1 && q.f6_npend == 0);
    assert(g_ntrace - t0 == MAD_F6_PEND_MAX + 1);
    assert(g_encode_calls - calls_before == 2);
    assert(g_trace[t0].fence == dev.enc_fence);
    for (unsigned i = 0; i < MAD_F6_PEND_MAX; i++)
        assert(g_trace[t0 + 1 + i].fence == seen_fences[i] && !g_trace[t0 + 1 + i].is_update);
    f6_end(&e, F6_RENDER, 0x4ff);

    for (unsigned i = 1; i < MAD_F6_PEND_MAX; i++) {
        e.f6_att[0] = &res[20 + i]; e.f6_natt = 1;
        f6_begin(&e, F6_RENDER, 0x600 + i);
        f6_end(&e, F6_RENDER, 0x600 + i);
    }
    assert(q.f6_npend == MAD_F6_PEND_MAX);
    t0 = g_ntrace;
    f6_end(&e, F6_RENDER, 0x6ff);
    assert(q.f6_npend == MAD_F6_PEND_MAX);
    assert(e.f6_overflow_sync == 1 && e.f6_sync_needed == 1 && e.f6_list_start == 1);
    assert(g_ntrace - t0 == 1 && g_trace[t0].is_update && g_trace[t0].fence == dev.enc_fence);
    t0 = g_ntrace;
    f6_begin(&e, F6_COMPUTE, 0x700);
    assert(e.f6_overflow_sync == 0 && e.f6_enc_synced == 1 && q.f6_npend == 0);
    assert(g_ntrace - t0 == MAD_F6_PEND_MAX + 1);
    f6_end(&e, F6_COMPUTE, 0x700);
    f6_drain(&e, F6_BLIT, 0x701);
    assert(q.f6_npend == 0);

    /* Mode 3 write-set expansion */
    e.nwr = 0; e.wr_all = 0;
    for (unsigned i = 0; i < MAD_WR_MAX; i++) {
        exec_note_write(&e, &res[i]);
        exec_note_write(&e, &res[i]);
    }
    assert(e.nwr == MAD_WR_MAX && e.wr_all == 0);
    exec_note_write(&e, &res[MAD_WR_MAX]);
    assert(e.wr_all == 1);

    /* 1F. MetalFX / XeSS encoder boundary */
    trace_reset();
    e.mode = 6; e.npend = 2; e.renc = 0; e.benc = 0; e.cenc = 0;
    e.f6_sync_needed = 0; e.f6_list_start = 0; e.f6_overflow_sync = 0;
    e.f6_att[0] = &res[0]; e.f6_natt = 1; f6_begin(&e, F6_RENDER, 0x801); f6_end(&e, F6_RENDER, 0x801);
    e.f6_att[0] = &res[1]; e.f6_natt = 1; f6_begin(&e, F6_RENDER, 0x802); f6_end(&e, F6_RENDER, 0x802);
    obj_handle_t fx_f0 = q.f6_pool[q.f6_pend[0].idx], fx_f1 = q.f6_pool[q.f6_pend[1].idx];
    e.f6_list_start = 1;
    struct mad_cmd fx_cmd = {0};
    t0 = g_ntrace;
    deck_exec_bcd_fx(&e, &fx_cmd);
    assert(g_clear_flushes == 2);
    assert(g_fx_calls == 1 && g_fx_seen_npend == 0);
    assert(g_trace[t0].enc_kind == 1 && !g_trace[t0].is_update && g_trace[t0].fence == dev.enc_fence);
    assert(g_trace[t0 + 1].enc_kind == 1 && !g_trace[t0 + 1].is_update && g_trace[t0 + 1].fence == fx_f0);
    assert(g_trace[t0 + 2].enc_kind == 1 && !g_trace[t0 + 2].is_update && g_trace[t0 + 2].fence == fx_f1);
    assert(g_trace[t0 + 3].enc_kind == 1 && g_trace[t0 + 3].is_update && g_trace[t0 + 3].fence == dev.enc_fence);
    assert(g_trace[t0 + 4].enc_kind == 4);
    assert(g_trace[t0 + 5].enc_kind == 3 && g_trace[t0 + 5].fence == dev.enc_fence);
    assert(e.wr_all == 1 && e.fence_needed == 1);
    assert(e.f6_sync_needed == 1 && e.f6_list_start == 1 && e.f6_enc_synced == 0);
    unsigned t1 = g_ntrace;
    e.f6_att[0] = &res[3]; e.f6_natt = 1;
    f6_begin(&e, F6_RENDER, 0x803);
    assert(g_ntrace - t1 == 1 && g_trace[t1].fence == dev.enc_fence && !g_trace[t1].is_update);
    f6_end(&e, F6_RENDER, 0x803);
    f6_join(&q);
    assert(q.f6_npend == 0);
    puts("[1/9] PASS hardened fence-chain (RT->SRV, UAV->CS, Blit<->Draw, 64/128 chunking, overflow, MetalFX/XeSS)");
}

/* ==== TEST 2: Residency always-on skip condition =========================== */
static void test_residency_always_on(void) {
    struct mad_device dev = {0};
    assert(mad_should_skip_view_lists(NULL, 1) == 0);
    for (unsigned nsrv = 0; nsrv <= 512; nsrv += 128) {
        dev.nsrv = nsrv;
        assert(mad_should_skip_view_lists(&dev, 1) == 0);
        assert(mad_should_skip_view_lists(&dev, 0) == 0);
    }
    dev.resset = 0xCAFE;
    const unsigned counts[] = { 0, 1, 16, 128, 255, 256, 257, 4096 };
    for (unsigned i = 0; i < sizeof(counts) / sizeof(counts[0]); i++) {
        dev.nsrv = counts[i];
        assert(mad_should_skip_view_lists(&dev, 1) == 1);
        assert(mad_should_skip_view_lists(&dev, 0) == (counts[i] > 256 ? 1 : 0));
    }
    dev.borrowed_views = 1;
    dev.nsrv = 512;
    assert(mad_should_skip_view_lists(&dev, 1) == 0);
    assert(mad_should_skip_view_lists(&dev, 0) == 0);
    puts("[2/9] PASS residency-always skip condition (nsrv<=256 eliminated, legacy fallback, borrowed guard)");
}

/* ==== TEST 3: Extended lossless texture compression whitelist ============== */
static D3D12_RESOURCE_DESC make_tex2d(DXGI_FORMAT fmt, UINT flags) {
    D3D12_RESOURCE_DESC d;
    memset(&d, 0, sizeof d);
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    d.Width = 1920; d.Height = 1080;
    d.DepthOrArraySize = 1; d.MipLevels = 1;
    d.Format = fmt;
    d.SampleDesc.Count = 1; d.SampleDesc.Quality = 0;
    d.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    d.Flags = flags;
    return d;
}
static void test_rt_compression_whitelist(void) {
    assert(mad_rt_single_layout_policy(NULL, 1) == 0);

    /* Legacy 3 HDR color RTs: allowed in both ext=0 (1-mip/1-slice/1x) and ext=1 */
    const DXGI_FORMAT legacy[] = {
        DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R11G11B10_FLOAT, DXGI_FORMAT_R10G10B10A2_UNORM
    };
    for (unsigned i = 0; i < sizeof(legacy) / sizeof(legacy[0]); i++) {
        D3D12_RESOURCE_DESC d = make_tex2d(legacy[i], D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        assert(mad_rt_single_layout_policy(&d, 0) == 1);
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
    }

    /* Extended concrete color RTs (including concrete sRGB) + pure SRV (Flags=NONE) */
    const DXGI_FORMAT ext_color[] = {
        DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_B8G8R8A8_UNORM,
        DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, DXGI_FORMAT_B8G8R8A8_UNORM_SRGB,
        DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R32_FLOAT, DXGI_FORMAT_R16_FLOAT,
        DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R16G16_UNORM,
        DXGI_FORMAT_R16G16B16A16_UNORM, DXGI_FORMAT_R16G16B16A16_SNORM,
        DXGI_FORMAT_R32G32_FLOAT, DXGI_FORMAT_R32G32B32A32_FLOAT
    };
    for (unsigned i = 0; i < sizeof(ext_color) / sizeof(ext_color[0]); i++) {
        D3D12_RESOURCE_DESC d = make_tex2d(ext_color[i], D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        assert(mad_rt_single_layout_policy(&d, 0) == 0);
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
        /* Multi-mip, array/cube, 4x MSAA, pure SRV allowed in ext=1 only */
        D3D12_RESOURCE_DESC mm = d; mm.MipLevels = 5; mm.DepthOrArraySize = 6;
        assert(mad_rt_single_layout_policy(&mm, 0) == 0);
        assert(mad_rt_single_layout_policy(&mm, 1) == 1);
        D3D12_RESOURCE_DESC m0 = d; m0.MipLevels = 0;
        assert(mad_rt_single_layout_policy(&m0, 0) == 0);
        assert(mad_rt_single_layout_policy(&m0, 1) == 1);
        D3D12_RESOURCE_DESC ms4 = d; ms4.SampleDesc.Count = 4; ms4.DepthOrArraySize = 2;
        assert(mad_rt_single_layout_policy(&ms4, 0) == 0);
        assert(mad_rt_single_layout_policy(&ms4, 1) == 1);
        D3D12_RESOURCE_DESC srv = make_tex2d(ext_color[i], D3D12_RESOURCE_FLAG_NONE);
        srv.MipLevels = 4; srv.DepthOrArraySize = 4;
        assert(mad_rt_single_layout_policy(&srv, 0) == 0);
        assert(mad_rt_single_layout_policy(&srv, 1) == 1);
        /* Pure SRV with MSAA > 1 is invalid in D3D12 -> rejected */
        srv.SampleDesc.Count = 4; srv.MipLevels = 1;
        assert(mad_rt_single_layout_policy(&srv, 1) == 0);
        /* Wrong flags for color format must be rejected */
        d.Flags = D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL;
        assert(mad_rt_single_layout_policy(&d, 1) == 0);
    }

    /* Extended single-plane depth targets (single, multi-mip, shadow array, 4x MSAA) */
    const DXGI_FORMAT ext_depth[] = { DXGI_FORMAT_D32_FLOAT, DXGI_FORMAT_D16_UNORM };
    for (unsigned i = 0; i < sizeof(ext_depth) / sizeof(ext_depth[0]); i++) {
        D3D12_RESOURCE_DESC d = make_tex2d(ext_depth[i], D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL);
        assert(mad_rt_single_layout_policy(&d, 0) == 0);
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
        d.MipLevels = 4; d.DepthOrArraySize = 4; /* shadow cascade / Hi-Z */
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
        d.MipLevels = 1; d.SampleDesc.Count = 4; /* 4x MSAA depth */
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
        d.Flags = D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL | D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE;
        assert(mad_rt_single_layout_policy(&d, 0) == 0);
        assert(mad_rt_single_layout_policy(&d, 1) == 1);
        /* Depth with UAV or RT flag must be rejected */
        d.Flags = D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL | D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
        assert(mad_rt_single_layout_policy(&d, 1) == 0);
        d.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
        assert(mad_rt_single_layout_policy(&d, 1) == 0);
    }

    /* Strict negative cases: ALL TYPELESS, combined depth-stencil, integer */
    const DXGI_FORMAT banned[] = {
        DXGI_FORMAT_R8G8B8A8_TYPELESS, DXGI_FORMAT_B8G8R8A8_TYPELESS,
        DXGI_FORMAT_R16G16B16A16_TYPELESS, DXGI_FORMAT_R10G10B10A2_TYPELESS,
        DXGI_FORMAT_R32G32B32A32_TYPELESS, DXGI_FORMAT_R32_TYPELESS,
        DXGI_FORMAT_R16_TYPELESS, DXGI_FORMAT_R24G8_TYPELESS, DXGI_FORMAT_R32G8X24_TYPELESS,
        DXGI_FORMAT_D24_UNORM_S8_UINT, DXGI_FORMAT_D32_FLOAT_S8X24_UINT,
        DXGI_FORMAT_R32_UINT, DXGI_FORMAT_R32G32_UINT, DXGI_FORMAT_R8G8B8A8_UINT
    };
    for (unsigned i = 0; i < sizeof(banned) / sizeof(banned[0]); i++) {
        D3D12_RESOURCE_DESC rt = make_tex2d(banned[i], D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
        D3D12_RESOURCE_DESC ds = make_tex2d(banned[i], D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL);
        D3D12_RESOURCE_DESC sv = make_tex2d(banned[i], D3D12_RESOURCE_FLAG_NONE);
        assert(mad_rt_single_layout_policy(&rt, 1) == 0);
        assert(mad_rt_single_layout_policy(&ds, 1) == 0);
        assert(mad_rt_single_layout_policy(&sv, 1) == 0);
    }

    /* Negative usage/geometry cases: UAV, simultaneous, non-0 quality, MSAA+mips, 1D/3D, ROW_MAJOR */
    D3D12_RESOURCE_DESC base = make_tex2d(DXGI_FORMAT_R8G8B8A8_UNORM, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
    assert(mad_rt_single_layout_policy(&base, 1) == 1);
    D3D12_RESOURCE_DESC bad;
    bad = base; bad.Flags |= D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.Flags |= D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.SampleDesc.Quality = 1; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.SampleDesc.Count = 3; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.SampleDesc.Count = 16; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.SampleDesc.Count = 4; bad.MipLevels = 2; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.DepthOrArraySize = 0; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE3D; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE1D; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    bad = base; bad.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR; assert(mad_rt_single_layout_policy(&bad, 1) == 0);
    puts("[3/9] PASS extended PixelFormatView compression whitelist (multi-mip, array, MSAA, sRGB, pure-SRV, strict negatives)");
}

/* ==== TEST 4: ResetWait concurrent wake & fallback ========================= */
static volatile LONG g_rw_gen;
static int g_rw_payload[3];
static void *rw_waiter_fn(void *arg) {
    (void)arg;
    assert(deck_wait_reset(&g_rw_jobs, &g_rw_waiters) == 0);
    assert(RW_LOAD(&g_rw_jobs) == 0 && g_rw_payload[0] == 777);
    return NULL;
}
static void *rw_worker_fn(void *arg) {
    int slot = *(int *)arg;
    for (int i = 1; i <= 2000; i++) {
        while (RW_LOAD(&g_rw_gen) != i) sched_yield();
        g_rw_payload[slot] = i * 3 + slot;
        deck_complete_reset(&g_rw_jobs, &g_rw_waiters);
    }
    return NULL;
}
static void test_reset_wait_concurrent(void) {
    g_rw_jobs = 0; g_rw_waiters = 0; g_rw_calls = 0; g_rw_wakes = 0; g_rw_script = 0;
    assert(deck_wait_reset(&g_rw_jobs, &g_rw_waiters) == 0 && g_rw_calls == 0);

    g_rw_jobs = 1; g_rw_script = 1;
    assert(deck_wait_reset(&g_rw_jobs, &g_rw_waiters) == 3);
    assert(g_rw_waiters == 0 && g_rw_calls == 3 && g_rw_jobs == 1);
    deck_complete_reset(&g_rw_jobs, &g_rw_waiters);
    assert(g_rw_jobs == 0 && g_rw_wakes == 0);

    g_rw_script = 0; g_rw_calls = 0; g_rw_wakes = 0; g_rw_parked = 0; g_rw_hold = 1;
    g_rw_jobs = 3; g_rw_payload[0] = 0;
    pthread_t waiters[4];
    for (int i = 0; i < 4; i++) assert(!pthread_create(&waiters[i], NULL, rw_waiter_fn, NULL));
    while (RW_LOAD(&g_rw_parked) != 4) sched_yield();
    deck_complete_reset(&g_rw_jobs, &g_rw_waiters);
    deck_complete_reset(&g_rw_jobs, &g_rw_waiters);
    assert(RW_LOAD(&g_rw_wakes) == 0 && RW_LOAD(&g_rw_waiters) == 4);
    g_rw_payload[0] = 777;
    deck_complete_reset(&g_rw_jobs, &g_rw_waiters);
    for (int i = 0; i < 4; i++) assert(!pthread_join(waiters[i], NULL));
    assert(g_rw_waiters == 0 && g_rw_wakes == 1);
    g_rw_hold = 0;

    pthread_t workers[3];
    int slots[3] = { 0, 1, 2 };
    RW_STORE(&g_rw_gen, 0);
    for (int i = 0; i < 3; i++) assert(!pthread_create(&workers[i], NULL, rw_worker_fn, &slots[i]));
    for (int i = 1; i <= 2000; i++) {
        RW_STORE(&g_rw_jobs, 3);
        RW_STORE(&g_rw_gen, i);
        if (i % 7 == 0) sched_yield();
        assert(deck_wait_reset(&g_rw_jobs, &g_rw_waiters) == 0);
        for (int j = 0; j < 3; j++) assert(g_rw_payload[j] == i * 3 + j);
    }
    for (int i = 0; i < 3; i++) assert(!pthread_join(workers[i], NULL));
    assert(g_rw_waiters == 0 && g_rw_jobs == 0);
    puts("[4/9] PASS ResetWait concurrent wake, early return, timeout, fallback & 6000 replays");
}

/* ==== TEST 5: 96 B compact command stream + Snapshot exchange stress ======= */
struct snap_job {
    struct opt_compact_cmd *cmds;
    struct ideck_cmd_pool extra;
    unsigned ncmds;
    unsigned seed;
};
static struct mad_resource g_compact_res[9];
static void verify_compact_stream(const struct opt_compact_cmd *cmds, unsigned ncmds, unsigned seed) {
    for (unsigned i = 0; i < ncmds; i++) {
        const struct opt_compact_cmd *c = &cmds[i];
        if (c->kind == MC_RTS) {
            unsigned n = c->nrt;
            assert(n <= 8);
            struct mad_resource *rt[8];
            struct mad_rtvp v[8];
            ideck_cmd_load(&c->u.rts, rt, v);
            for (unsigned j = 0; j < 8; j++) {
                assert(rt[j] == (j < n ? &g_compact_res[j] : NULL));
                assert(v[j].level == (j < n ? (UINT16)((seed + i) & 0xFF) : 0));
                assert(v[j].slice == (j < n ? (UINT16)j : 0));
            }
            assert(c->u.rts.depth == &g_compact_res[8]);
        } else if (c->kind == MC_BCD_FX) {
            assert(c->u.fx != NULL);
            assert(c->u.fx->payload[0] == (UINT64)(seed ^ i));
            assert(c->u.fx->payload[17] == ~(UINT64)(seed + i));
        } else {
            assert(c->u.data[0] == (UINT64)(seed * 31u + i));
        }
    }
}
static void *compact_worker_fn(void *arg) {
    struct snap_job *j = (struct snap_job *)arg;
    verify_compact_stream(j->cmds, j->ncmds, j->seed);
    return NULL;
}
static void *compact_stress_thread(void *arg) {
    unsigned tid = (unsigned)(uintptr_t)arg;
    enum { NCMDS = 64 };
    struct opt_compact_cmd *list_cmds = calloc(NCMDS, sizeof *list_cmds);
    struct opt_compact_cmd *spare_cmds = calloc(NCMDS, sizeof *spare_cmds);
    struct ideck_cmd_pool list_pool = {0}, snap_pool = {0}, bundle_pool = {0};
    struct opt_compact_cmd bundle_cmds[16];
    assert(list_cmds && spare_cmds);

    for (unsigned frame = 0; frame < 300; frame++) {
        unsigned seed = tid * 10000u + frame + 1u;
        ideck_cmd_rewind(&bundle_pool);
        for (unsigned b = 0; b < 16; b++) {
            struct opt_compact_cmd *c = &bundle_cmds[b];
            memset(c, 0, sizeof *c);
            if (b % 3 == 0) {
                unsigned nrt = (frame + b) % 9;
                c->kind = MC_RTS; c->nrt = nrt;
                assert(ideck_cmd_targets(&bundle_pool, &c->u.rts, nrt));
                c->u.rts.depth = &g_compact_res[8];
                for (unsigned j = 0; j < nrt; j++) {
                    IDECK_RT_SLOT(c->u.rts, j) = &g_compact_res[j];
                    IDECK_RT_PART(c->u.rts, j) = (struct mad_rtvp){ (UINT16)((seed + b) & 0xFF), (UINT16)j, 1, 0 };
                }
            } else if (b == 15) {
                c->kind = MC_BCD_FX;
                c->u.fx = ideck_cmd_append(&bundle_pool, sizeof(*c->u.fx));
                assert(c->u.fx);
                c->u.fx->payload[0] = (UINT64)(seed ^ b);
                c->u.fx->payload[17] = ~(UINT64)(seed + b);
            } else {
                c->kind = MC_DRAW;
                c->u.data[0] = (UINT64)(seed * 31u + b);
            }
        }
        ideck_cmd_rewind(&list_pool);
        for (unsigned i = 0; i < NCMDS; i++) {
            struct opt_compact_cmd *c = &list_cmds[i];
            memset(c, 0, sizeof *c);
            if (i < 16) {
                if (bundle_cmds[i].kind == MC_BCD_FX) {
                    c->kind = MC_BCD_FX;
                    c->u.fx = ideck_cmd_append(&list_pool, sizeof(*c->u.fx));
                    assert(c->u.fx);
                    *c->u.fx = *bundle_cmds[i].u.fx;
                } else {
                    *c = bundle_cmds[i];
                    if (c->kind == MC_RTS) assert(ideck_cmd_clone_targets(&list_pool, &c->u.rts));
                }
            } else if (i % 4 == 0) {
                unsigned nrt = (seed + i) % 9;
                c->kind = MC_RTS; c->nrt = nrt;
                assert(ideck_cmd_targets(&list_pool, &c->u.rts, nrt));
                c->u.rts.depth = &g_compact_res[8];
                for (unsigned j = 0; j < nrt; j++) {
                    IDECK_RT_SLOT(c->u.rts, j) = &g_compact_res[j];
                    IDECK_RT_PART(c->u.rts, j) = (struct mad_rtvp){ (UINT16)((seed + i) & 0xFF), (UINT16)j, 1, 0 };
                }
            } else if (i == NCMDS - 1) {
                c->kind = MC_BCD_FX;
                c->u.fx = ideck_cmd_append(&list_pool, sizeof(*c->u.fx));
                assert(c->u.fx);
                c->u.fx->payload[0] = (UINT64)(seed ^ i);
                c->u.fx->payload[17] = ~(UINT64)(seed + i);
            } else {
                c->kind = MC_DRAW;
                c->u.data[0] = (UINT64)(seed * 31u + i);
            }
        }
        ideck_cmd_rewind(&bundle_pool);
        struct snap_job job = { .cmds = list_cmds, .extra = snap_pool, .ncmds = NCMDS, .seed = seed };
        ideck_cmd_exchange(&job.extra, &list_pool);
        list_cmds = spare_cmds;
        pthread_t worker;
        assert(!pthread_create(&worker, NULL, compact_worker_fn, &job));
        ideck_cmd_rewind(&list_pool);
        for (unsigned i = 0; i < NCMDS; i++) {
            memset(&list_cmds[i], 0, sizeof list_cmds[i]);
            list_cmds[i].kind = MC_RTS;
            list_cmds[i].nrt = 8;
            assert(ideck_cmd_targets(&list_pool, &list_cmds[i].u.rts, 8));
            for (unsigned j = 0; j < 8; j++) IDECK_RT_SLOT(list_cmds[i].u.rts, j) = &g_compact_res[7 - j];
        }
        assert(!pthread_join(worker, NULL));
        spare_cmds = job.cmds;
        snap_pool = job.extra;
        ideck_cmd_rewind(&snap_pool);
    }
    ideck_cmd_destroy(&list_pool);
    ideck_cmd_destroy(&snap_pool);
    ideck_cmd_destroy(&bundle_pool);
    free(list_cmds);
    free(spare_cmds);
    return NULL;
}
static void test_compact_snapshot_concurrent(void) {
    for (unsigned i = 0; i < 9; i++) g_compact_res[i].id = 1000 + i;
    pthread_t threads[4];
    for (uintptr_t i = 0; i < 4; i++)
        assert(!pthread_create(&threads[i], NULL, compact_stress_thread, (void *)i));
    for (int i = 0; i < 4; i++) assert(!pthread_join(threads[i], NULL));
    puts("[5/9] PASS 96 B compact command stream + bundle deep-copy + concurrent Snapshot exchange");
}

/* ==== TEST 6: Rolling retirement of pending[16] command buffers ============ */
static void test_rolling_retire_pending(void) {
    struct mad_device dev;
    struct mad_queue q;
    memset(&dev, 0, sizeof dev);
    memset(&q, 0, sizeof q);
    assert(!pthread_mutex_init(&dev.ring_lock.m, NULL));
    dev.ring_lock.is_ring_lock = 1;
    dev.mtl_device = 1;
    dev.gpu_event = 0xE1;
    q.device = &dev;

    /* 6A. Legacy fallback (rolling = 0): waits until 16, then drains all 16 in FIFO order */
    mock_cb_reset();
    g_mock_gpu_done = 500;
    for (unsigned i = 0; i < 15; i++) {
        q.pending[i] = 10 + i;
        q.pending_serial[i] = 10 + i;
    }
    q.npending = 15;
    assert(mad_queue_retire_pending(&q, 0) == 0 && q.npending == 15 && g_cb_retired_n == 0);
    q.pending[15] = 25; q.pending_serial[15] = 25; q.npending = 16;
    assert(mad_queue_retire_pending(&q, 0) == 16 && q.npending == 0 && g_cb_retired_n == 16);
    for (unsigned i = 0; i < 16; i++) assert(g_cb_retired_log[i] == 10 + i);
    assert(g_mock_mheap_reclaims == 1);

    /* 6B. High-watermark non-blocking head reclaim (rolling = 1) */
    mock_cb_reset();
    g_mock_gpu_done = 100;
    for (unsigned i = 0; i < 7; i++) { q.pending[i] = 1 + i; q.pending_serial[i] = 1 + i; }
    q.npending = 7;
    /* Below high watermark (<8): skip thunk & leave untouched */
    assert(mad_queue_retire_pending(&q, 1) == 0 && q.npending == 7 && g_cb_retired_n == 0);
    /* At high watermark (8), serials 10..17 with gpu_done=12 -> reaps 10,11,12 non-blocking */
    g_mock_gpu_done = 12;
    for (unsigned i = 0; i < 8; i++) { q.pending[i] = 10 + i; q.pending_serial[i] = 10 + i; }
    q.npending = 8;
    assert(mad_queue_retire_pending(&q, 1) == 3);
    assert(q.npending == 5 && g_rr_nonblock == 3 && g_rr_blocking == 0);
    assert(g_cb_retired_n == 3 && g_cb_retired_log[0] == 10 && g_cb_retired_log[1] == 11 && g_cb_retired_log[2] == 12);
    for (unsigned i = 0; i < 5; i++) {
        assert(q.pending[i] == 13 + i && q.pending_serial[i] == 13 + i);
    }
    assert(g_mock_mheap_reclaims == 1);

    /* 6C. Full 16 all in-flight -> bounded oldest 1..4 blocking wait (keeps 12..15 CBs in flight!) */
    /* Case 1: GPU finishes only oldest 1 while waiting */
    mock_cb_reset();
    g_mock_gpu_done = 99;
    g_cb_block_advance_step = 1;
    for (unsigned i = 0; i < 16; i++) { q.pending[i] = 100 + i; q.pending_serial[i] = 100 + i; }
    q.npending = 16;
    assert(mad_queue_retire_pending(&q, 1) == 1);
    assert(q.npending == 15 && g_rr_blocking == 1 && g_rr_nonblock == 0);
    assert(g_cb_retired_log[0] == 100 && q.pending[0] == 101 && q.pending[14] == 115);

    /* Case 2: GPU finishes 3 together while waiting on oldest */
    mock_cb_reset();
    g_mock_gpu_done = 199;
    g_cb_block_advance_step = 3;
    for (unsigned i = 0; i < 16; i++) { q.pending[i] = 200 + i; q.pending_serial[i] = 200 + i; }
    q.npending = 16;
    assert(mad_queue_retire_pending(&q, 1) == 3);
    assert(q.npending == 13 && g_rr_blocking == 3);
    assert(g_cb_retired_log[0] == 200 && g_cb_retired_log[1] == 201 && g_cb_retired_log[2] == 202);
    assert(q.pending[0] == 203 && q.pending[12] == 215);

    /* Case 3: GPU finishes 8 while waiting on oldest -> capped at 4 so 12 remain in flight */
    mock_cb_reset();
    g_mock_gpu_done = 299;
    g_cb_block_advance_step = 8;
    for (unsigned i = 0; i < 16; i++) { q.pending[i] = 300 + i; q.pending_serial[i] = 300 + i; }
    q.npending = 16;
    assert(mad_queue_retire_pending(&q, 1) == 4);
    assert(q.npending == 12 && g_rr_blocking == 4);
    for (unsigned i = 0; i < 4; i++) assert(g_cb_retired_log[i] == 300 + i);
    for (unsigned i = 0; i < 12; i++) assert(q.pending[i] == 304 + i && q.pending_serial[i] == 304 + i);

    /* Case 4: No gpu_event -> status-based non-blocking sweep stops at Scheduled, reaps Completed + Error */
    mock_cb_reset();
    dev.gpu_event = 0;
    for (unsigned i = 0; i < 10; i++) {
        q.pending[i] = 1 + i;
        q.pending_serial[i] = 0;
        g_cb_status_map[1 + i] = (i == 0) ? WMTCommandBufferStatusCompleted
                               : (i == 1) ? WMTCommandBufferStatusError
                               : WMTCommandBufferStatusScheduled;
    }
    q.npending = 10;
    assert(mad_queue_retire_pending(&q, 1) == 2 && q.npending == 8);
    assert(g_cb_retired_log[0] == 1 && g_cb_retired_log[1] == 2 && q.pending[0] == 3);
    dev.gpu_event = 0xE1;

    /* Case 5: 200-CB continuous streaming simulation (strict FIFO, zero leak, zero double-retire) */
    mock_cb_reset();
    g_mock_gpu_done = 0;
    g_cb_block_advance_step = 2;
    q.npending = 0;
    for (unsigned s = 1; s <= 200; s++) {
        /* Steady GPU progress on s<=70 and s>125 (non-blocking), GPU stall burst on 71..125 (triggers bounded blocking) */
        if ((s > 10 && s <= 70 && (s % 3) == 0) || (s > 125 && (s % 3) == 0)) {
            UINT64 cur = __atomic_load_n(&g_mock_gpu_done, __ATOMIC_SEQ_CST);
            if (s - 6 > cur) __atomic_store_n(&g_mock_gpu_done, s - 6, __ATOMIC_SEQ_CST);
        }
        if (q.npending) mad_queue_retire_pending(&q, 1);
        assert(q.npending < 16);
        q.pending[q.npending] = s;
        q.pending_serial[q.npending] = s;
        q.npending++;
    }
    /* Drain remaining tail */
    for (unsigned i = 0; i < q.npending; i++) mad_cb_retire(&dev, q.pending[i]);
    q.npending = 0;
    assert(g_cb_retired_n == 200);
    for (unsigned i = 0; i < 200; i++) assert(g_cb_retired_log[i] == i + 1);
    assert(g_rr_nonblock > 0 && g_rr_blocking > 0);
    assert(!pthread_mutex_destroy(&dev.ring_lock.m));
    puts("[6/9] PASS rolling-retire pending[16] (non-blocking >=8, bounded 1..4 wait, status fallback, 200-CB FIFO)");
}

/* ==== TEST 7: indirect-fast CommandSignature & runtime admission matrix ==== */
static void test_indirect_fast_admission(void) {
    /* 7A. CommandSignature admission matrix */
    assert(mad_cmdsig_indirect_fast_ok(NULL, NULL) == 0);
    D3D12_INDIRECT_ARGUMENT_DESC a1[2];
    memset(a1, 0, sizeof a1);
    D3D12_COMMAND_SIGNATURE_DESC d = { .ByteStride = 0, .NumArgumentDescs = 1, .pArgumentDescs = a1 };

    /* Pure single-arg Draw / DrawIndexed / Dispatch allowed with 0 or valid aligned stride */
    a1[0].Type = D3D12_INDIRECT_ARGUMENT_TYPE_DRAW;
    d.ByteStride = 0;  assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 16; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 32; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 12; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0); /* too short */
    d.ByteStride = 18; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0); /* unaligned */

    a1[0].Type = D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED;
    d.ByteStride = 0;  assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 20; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 24; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 16; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);
    d.ByteStride = 22; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);

    a1[0].Type = D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH;
    d.ByteStride = 0;  assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 12; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 16; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 1);
    d.ByteStride = 8;  assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);
    d.ByteStride = 14; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);

    /* Any state-mutating argument type MUST be rejected (both solo and multi-arg) */
    const D3D12_INDIRECT_ARGUMENT_TYPE mutators[] = {
        D3D12_INDIRECT_ARGUMENT_TYPE_VERTEX_BUFFER_VIEW,
        D3D12_INDIRECT_ARGUMENT_TYPE_INDEX_BUFFER_VIEW,
        D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT,
        D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT_BUFFER_VIEW,
        D3D12_INDIRECT_ARGUMENT_TYPE_SHADER_RESOURCE_VIEW,
        D3D12_INDIRECT_ARGUMENT_TYPE_UNORDERED_ACCESS_VIEW,
        D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_RAYS,
        D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_MESH,
    };
    for (unsigned i = 0; i < sizeof(mutators) / sizeof(mutators[0]); i++) {
        d.NumArgumentDescs = 1; d.ByteStride = 64;
        a1[0].Type = mutators[i];
        assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);
        /* Multi-arg: [mutator, DRAW_INDEXED] and [mutator, DISPATCH] MUST be rejected */
        d.NumArgumentDescs = 2;
        a1[1].Type = D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED;
        assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);
        a1[1].Type = D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH;
        assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);
    }
    d.NumArgumentDescs = 0; assert(mad_cmdsig_indirect_fast_ok(&d, a1) == 0);

    /* 7B. Full runtime exec_indirect_fast_why gate matrix */
    struct mad_resource arg_buf = { .id = 1, .buffer = 0xB1, .size = 4096 };
    struct mad_resource cnt_buf = { .id = 2, .buffer = 0xB2, .size = 64 };
    struct mad_resource ib_buf  = { .id = 3, .buffer = 0xB3, .size = 4096 };
    struct mad_resource rt0     = { .id = 4, .texture = 0x7101 };
    struct mad_pso gfx_pso = { .rps = 0x5101, .backend = MADEIRA_IR_BACKEND_MSC };
    struct mad_pso cs_pso  = { .cps = 0x5102, .backend = MADEIRA_IR_BACKEND_AIRCONV };
    struct mad_exec e;
    memset(&e, 0, sizeof e);
    e.renc = 0x6101; e.cenc = 0xC101; e.pso = &gfx_pso; e.cpso = &cs_pso;
    e.ib = &ib_buf; e.topo = D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    e.enc_nrt = 1; e.enc_rt[0] = &rt0;

    g_census_on = 0; g_fault_diag = 0; g_skip_ps_state = 0; g_sd_state = 0;
    g_skin_check = 0; g_capture_on = 0; g_list_seq = 100; g_mad_auto_dump = 0;
    g_dump_draws = 0; g_attachless_split = 0;

    struct mad_cmd c;
    memset(&c, 0, sizeof c);
    c.kind = MC_DRAW_INDEXED_INDIRECT;
    c.u.ind.args = &arg_buf; c.u.ind.off = 16; c.u.ind.count = 64; c.u.ind.stride = 20; c.u.ind.sig_ok = 1;

    /* Valid MSC & AIRCONV indexed draw, non-indexed draw, and compute dispatch */
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    gfx_pso.backend = MADEIRA_IR_BACKEND_AIRCONV;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    c.kind = MC_DRAW_INDIRECT; c.u.ind.stride = 16; e.ib = NULL;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    c.kind = MC_DISPATCH_INDIRECT; c.u.ind.stride = 12;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    cs_pso.backend = MADEIRA_IR_BACKEND_MSC;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);

    /* Exact buffer boundary fits (off + (count-1)*stride + rec_bytes == size) */
    c.kind = MC_DRAW_INDEXED_INDIRECT; e.ib = &ib_buf;
    c.u.ind.off = 0; c.u.ind.count = 10; c.u.ind.stride = 20;
    arg_buf.size = 9u * 20u + 20u;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    /* 1 byte short -> IFR_BOUNDS */
    arg_buf.size = 9u * 20u + 19u;
    assert(exec_indirect_fast_why(&e, &c) == IFR_BOUNDS);
    /* Huge offset near UINT64_MAX -> no overflow, IFR_BOUNDS */
    arg_buf.size = 4096;
    c.u.ind.off = ~(UINT64)0 - 3ull;
    assert(exec_indirect_fast_why(&e, &c) == IFR_BOUNDS);
    /* Unaligned offset / stride -> IFR_BOUNDS */
    c.u.ind.off = 2; assert(exec_indirect_fast_why(&e, &c) == IFR_BOUNDS);
    c.u.ind.off = 0; c.u.ind.stride = 22; assert(exec_indirect_fast_why(&e, &c) == IFR_BOUNDS);
    c.u.ind.stride = 20;

    /* Refusal gates */
    c.u.ind.count = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_ONE_RECORD); c.u.ind.count = 10;
    c.u.ind.sig_ok = 0; assert(exec_indirect_fast_why(&e, &c) == IFR_CMDSIG); c.u.ind.sig_ok = 1;
    c.u.ind.cnt = &cnt_buf; assert(exec_indirect_fast_why(&e, &c) == IFR_COUNT_BUF); c.u.ind.cnt = NULL;
    gfx_pso.gs_emu = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_GS_EMU); gfx_pso.gs_emu = 0;
    gfx_pso.has_tess = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_DXBC_TESS); gfx_pso.has_tess = 0;
    gfx_pso.tess = (void *)1; assert(exec_indirect_fast_why(&e, &c) == IFR_DXBC_TESS); gfx_pso.tess = NULL;
    e.topo = D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST;
    assert(exec_indirect_fast_why(&e, &c) == IFR_DXBC_TESS);
    e.topo = D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    g_capture_on = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_CAPTURE); g_capture_on = 0;
    e.cap_after = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_CAPTURE); e.cap_after = 0;
    g_skin_check = 1; assert(exec_indirect_fast_why(&e, &c) == IFR_DIAG); g_skin_check = 0;
    g_attachless_split = 1; e.enc_nrt = 0; e.enc_depth = NULL;
    assert(exec_indirect_fast_why(&e, &c) == IFR_DIAG);
    g_attachless_split = 0; e.enc_nrt = 1; e.enc_rt[0] = &rt0;
    e.ib = NULL; assert(exec_indirect_fast_why(&e, &c) == IFR_NO_IB); e.ib = &ib_buf;
    gfx_pso.rps = 0; assert(exec_indirect_fast_why(&e, &c) == IFR_NO_ENCODER); gfx_pso.rps = 0x5101;
    gfx_pso.backend = 99; assert(exec_indirect_fast_why(&e, &c) == IFR_BACKEND); gfx_pso.backend = MADEIRA_IR_BACKEND_MSC;
    assert(exec_indirect_fast_why(&e, &c) == IFR_USED);
    puts("[7/9] PASS indirect-fast admission matrix (CommandSignature, bounds, count-buf, GS/tess/capture/diag)");
}

/* ==== TEST 8: ring-share concurrent TSan/ASan stress + pressure trimming === */
struct ring_stress_ctx {
    struct mad_device *dev;
    volatile int stop;
    volatile UINT64 next_serial;
};
static void *ring_worker_thread(void *arg) {
    struct ring_stress_ctx *ctx = (struct ring_stress_ctx *)arg;
    struct mad_device *d = ctx->dev;
    struct mad_queue local_q;
    memset(&local_q, 0, sizeof local_q);
    local_q.device = d;
    obj_handle_t rings_arr[8];
    void *cpu_arr[8];
    UINT64 gpu_arr[8];
    struct mad_list l;
    memset(&l, 0, sizeof l);
    l.rings = rings_arr;
    l.ring_cpu = cpu_arr;
    l.ring_gpu = gpu_arr;

    for (unsigned iter = 0; iter < 350; iter++) {
        unsigned take = 1u + (iter % 5u);
        l.nrings = 0;
        for (unsigned k = 0; k < take; k++) {
            struct mad_ringchunk c;
            assert(mad_ring_chunk_get(d, &c) == 1);
            assert(c.buf != 0 && c.cpu != NULL);
            memset(c.cpu, (int)(iter & 0xFF), 64);
            l.rings[l.nrings] = c.buf;
            l.ring_cpu[l.nrings] = c.cpu;
            l.ring_gpu[l.nrings] = c.gpu;
            l.nrings++;
        }
        if ((iter % 3u) == 0) {
            /* Park -> unpark with monotonically increasing serial */
            UINT64 ser = __atomic_add_fetch(&ctx->next_serial, 1, __ATOMIC_SEQ_CST);
            mad_ring_park(&local_q, &l);
            assert(l.nrings == 0 && l.ring_q == NULL);
            mad_ring_unpark(&local_q, ser);
            assert(local_q.nring_parked == 0);
        } else if ((iter % 3u) == 1) {
            /* Direct retire (list Reset while GPU still in flight) */
            UINT64 ser = __atomic_add_fetch(&ctx->next_serial, 1, __ATOMIC_SEQ_CST);
            mad_ring_retire(d, &l, ser);
            assert(l.nrings == 0 && l.ring_q == NULL);
        } else {
            /* Immediate pool return (GPU already completed) */
            mad_ring_pool_put(d, &l);
            assert(l.nrings == 0 && l.ring_q == NULL);
        }
    }
    free(local_q.ring_parked);
    return NULL;
}
static void *ring_gpu_pressure_thread(void *arg) {
    struct ring_stress_ctx *ctx = (struct ring_stress_ctx *)arg;
    unsigned step = 0;
    while (!__atomic_load_n(&ctx->stop, __ATOMIC_ACQUIRE)) {
        UINT64 top = __atomic_load_n(&ctx->next_serial, __ATOMIC_ACQUIRE);
        if (top > 2) __atomic_store_n(&g_mock_gpu_done, top - 2, __ATOMIC_RELEASE);
        int pr = (int)(step % 4u);
        __atomic_store_n(&g_mock_pressure, pr, __ATOMIC_RELEASE);
        mad_ring_pool_trim(ctx->dev, pr);
        step++;
        sched_yield();
    }
    return NULL;
}
static void test_ring_share_pressure_and_tsan(void) {
    /* 8A. Pressure limit mapping */
    assert(mad_ring_pool_limit_for_pressure(0) == 64u);
    assert(mad_ring_pool_limit_for_pressure(1) == 16u);
    assert(mad_ring_pool_limit_for_pressure(2) == 4u);
    assert(mad_ring_pool_limit_for_pressure(3) == 0u);
    assert(mad_ring_pool_limit_for_pressure(9) == 0u);

    struct mad_device dev;
    memset(&dev, 0, sizeof dev);
    assert(!pthread_mutex_init(&dev.ring_lock.m, NULL));
    dev.ring_lock.is_ring_lock = 1;
    dev.mtl_device = 1;
    dev.gpu_event = 0xE2;

    /* 8B. Deterministic cap & lock-outside release trimming across tiers 0 -> 1 -> 2 -> 3 */
    mock_buf_reset();
    g_mock_gpu_done = 0;
    g_mock_pressure = 0;
    struct mad_ringchunk got[100];
    for (unsigned i = 0; i < 100; i++) assert(mad_ring_chunk_get(&dev, &got[i]) == 1);
    assert(__atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 100);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 100);
    assert(__atomic_load_n(&g_ring_chunks, __ATOMIC_SEQ_CST) == 100);
    /* Return all 100 under tier 0 -> capped at 64, 36 unresidented & freed outside ring_lock! */
    mad_ring_pool_put_chunks(&dev, got, 100);
    assert(dev.nring_pool == 64 && __atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 64);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 64);
    assert(__atomic_load_n(&g_ring_chunks, __ATOMIC_SEQ_CST) == 64);
    /* Tier 1 -> trim to 16 (48 freed outside lock) */
    assert(mad_ring_pool_trim(&dev, 1) == 48 && dev.nring_pool == 16);
    assert(__atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 16);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 16);
    /* Tier 2 -> trim to 4 (12 freed outside lock) */
    assert(mad_ring_pool_trim(&dev, 2) == 12 && dev.nring_pool == 4);
    assert(__atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 4);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 4);
    /* Tier 3 -> trim to 0 (4 freed outside lock) */
    assert(mad_ring_pool_trim(&dev, 3) == 4 && dev.nring_pool == 0);
    assert(__atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_ring_chunks, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_buf_lock_violations, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_res_lock_violations, __ATOMIC_SEQ_CST) == 0);

    /* 8C. Multi-threaded TSan + ASan concurrent stress (6 workers + 2 GPU/pressure threads) */
    mock_buf_reset();
    g_mock_gpu_done = 0;
    g_mock_pressure = 0;
    struct ring_stress_ctx ctx = { .dev = &dev, .stop = 0, .next_serial = 0 };
    pthread_t workers[6], trimmers[2];
    for (int i = 0; i < 2; i++) assert(!pthread_create(&trimmers[i], NULL, ring_gpu_pressure_thread, &ctx));
    for (int i = 0; i < 6; i++) assert(!pthread_create(&workers[i], NULL, ring_worker_thread, &ctx));
    for (int i = 0; i < 6; i++) assert(!pthread_join(workers[i], NULL));
    __atomic_store_n(&ctx.stop, 1, __ATOMIC_RELEASE);
    for (int i = 0; i < 2; i++) assert(!pthread_join(trimmers[i], NULL));

    /* Advance GPU past all retired serials, reclaim, then teardown via mad_ring_release_all */
    __atomic_store_n(&g_mock_gpu_done, ctx.next_serial + 10, __ATOMIC_SEQ_CST);
    mad_ring_reclaim_retired(&dev, 16, NULL);
    assert(dev.nring_retired == 0 && dev.nring_pool <= 16);
    mad_ring_release_all(&dev);
    assert(dev.nring_pool == 0 && dev.nring_retired == 0);
    assert(__atomic_load_n(&g_mock_buf_live, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_res_live, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_ring_chunks, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_buf_lock_violations, __ATOMIC_SEQ_CST) == 0);
    assert(__atomic_load_n(&g_mock_res_lock_violations, __ATOMIC_SEQ_CST) == 0);
    free(dev.ring_pool);
    free(dev.ring_retired);
    assert(!pthread_mutex_destroy(&dev.ring_lock.m));
    puts("[8/9] PASS ring-share TSan/ASan concurrent pool + pressure trimming (0 leaks, 0 UAF, 0 lock-held releases)");
}

/* ==== TEST 9: Safe Apple TBDR Render-Pass Load/Store (rp-tbdr-opt) ========= */
static struct mad_cmd mk_rts_cmd(struct ideck_cmd_pool *pool, struct mad_resource *rt0, struct mad_resource *rt1,
                                 struct mad_resource *depth, struct mad_rtvp v) {
    struct mad_cmd c;
    memset(&c, 0, sizeof c);
    c.kind = MC_RTS;
    c.nrt = rt1 ? 2u : (rt0 ? 1u : 0u);
    assert(ideck_cmd_targets(pool, &c.u.rts, c.nrt));
    if (rt0) { IDECK_RT_SLOT(c.u.rts, 0) = rt0; IDECK_RT_PART(c.u.rts, 0) = v; }
    if (rt1) { IDECK_RT_SLOT(c.u.rts, 1) = rt1; IDECK_RT_PART(c.u.rts, 1) = v; }
    c.u.rts.depth = depth;
    c.u.rts.dv = v;
    return c;
}
static struct mad_cmd mk_draw_cmd(UINT icount) {
    struct mad_cmd c;
    memset(&c, 0, sizeof c);
    c.kind = MC_DRAW;
    c.u.draw.vcount = 3;
    c.u.draw.icount = icount;
    return c;
}
static void test_rp_tbdr_load_store_matrix(void) {
    /* 9A. LoadAction & mad_discard_whole matrix */
    struct mad_resource temp_rt = {
        .id = 1, .texture = 0x7010, .tex_mips = 1,
        .desc = make_tex2d(DXGI_FORMAT_R16G16B16A16_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET)
    };
    struct mad_resource swap_rt = temp_rt;
    swap_rt.id = 2; swap_rt.texture = 0x7011; swap_rt.is_swapchain = 1;
    struct mad_resource borrowed_rt = temp_rt;
    borrowed_rt.id = 3; borrowed_rt.texture = 0x7012; borrowed_rt.borrowed = 1;
    struct mad_resource depth_f32 = {
        .id = 4, .texture = 0x7013, .tex_mips = 1, .is_depth = 1, .has_stencil = 0,
        .desc = make_tex2d(DXGI_FORMAT_D32_FLOAT,
                           D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL | D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE)
    };
    struct mad_resource depth_d24s8 = {
        .id = 5, .texture = 0x7014, .tex_mips = 1, .is_depth = 1, .has_stencil = 1,
        .desc = make_tex2d(DXGI_FORMAT_D24_UNORM_S8_UINT, D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL)
    };
    struct mad_resource other_rt = temp_rt;
    other_rt.id = 6; other_rt.texture = 0x7015;

    /* mad_discard_whole positive & negative */
    assert(mad_discard_whole(&temp_rt, NULL) == 1);
    D3D12_DISCARD_REGION dr = { .NumRects = 0, .pRects = NULL, .FirstSubresource = 0, .NumSubresources = 1 };
    assert(mad_discard_whole(&temp_rt, &dr) == 1);
    dr.NumRects = 1; assert(mad_discard_whole(&temp_rt, &dr) == 0); /* rect discard */
    dr.NumRects = 0; dr.FirstSubresource = 1; assert(mad_discard_whole(&temp_rt, &dr) == 0);
    /* Combined D24S8 has 2 planes -> NumSubresources=1 is partial (depth only)! */
    dr.FirstSubresource = 0; dr.NumSubresources = 1;
    assert(mad_discard_whole(&depth_d24s8, &dr) == 0);
    dr.NumSubresources = 2;
    assert(mad_discard_whole(&depth_d24s8, &dr) == 1);

    /* LoadActionDontCare policy: swapchain & borrowed protected under rp-tbdr-opt */
    assert(mad_rp_tbdr_load_dontcare(&temp_rt, 1, 0, 1) == 1);
    assert(mad_rp_tbdr_load_dontcare(&temp_rt, 0, 0, 1) == 0);
    assert(mad_rp_tbdr_load_dontcare(&temp_rt, 1, 0, 0) == 0); /* rp-tbdr-opt = 0 kill switch */
    assert(mad_rp_tbdr_load_dontcare(&swap_rt, 1, 0, 1) == 0);
    assert(mad_rp_tbdr_load_dontcare(&borrowed_rt, 1, 0, 1) == 0);
    assert(mad_rp_tbdr_load_dontcare(&depth_f32, 1, 0, 1) == 1);

    /* 9B & 9C. StoreAction lookahead full positive + negative matrix */
    struct mad_device dev = { .mtl_device = 1, .has_query_heaps = 0 };
    struct mad_queue q = { .device = &dev };
    struct mad_cmd cmds[32];
    struct mad_list l = { .cmds = cmds, .ncmds = 0, .has_bundle = 0 };
    struct mad_rtvp v0 = { 0, 0, 1, 0 };
    struct mad_rtvp v_mip1 = { 1, 0, 1, 0 };
    struct ideck_cmd_pool pool = {0};
    struct mad_exec e;

    g_census_on = 0; g_fault_diag = 0; g_sd_state = 0; g_capture_on = 0;
    g_skin_check = 0; g_cfg_rp_carry = 0; g_cfg_clear_defer = 1;

#define INIT_EXEC(rt0_, rt1_, depth_) do { \
    memset(&e, 0, sizeof e); \
    e.q = &q; e.l = &l; e.cur = 0; \
    e.nrt = (rt1_) ? 2u : ((rt0_) ? 1u : 0u); \
    e.rt[0] = (rt0_); e.rt[1] = (rt1_); e.depth = (depth_); \
    e.rtp[0] = v0; e.rtp[1] = v0; e.dp = v0; \
    l.has_bundle = 0; dev.has_query_heaps = 0; q.rp_next = NULL; \
    ideck_cmd_rewind(&pool); \
    memset(cmds, 0, sizeof cmds); \
    cmds[0] = mk_draw_cmd(1); \
} while (0)

    /* POS 1: Temp color RT -> immediate whole Discard -> DontCare */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &temp_rt; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 1);

    /* POS 2: Temp color RT -> immediate full ClearRT -> DontCare */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &temp_rt; cmds[1].u.clear.v = v0; cmds[1].u.clear.nrect = 0;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 1);

    /* POS 3: Single-plane D32F -> immediate full ClearDS(DEPTH) -> DontCare */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1].kind = MC_CLEAR_DS; cmds[1].u.clear.res = &depth_f32; cmds[1].u.clear.v = v0;
    cmds[1].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 1);

    /* POS 4: D24S8 -> full ClearDS(DEPTH|STENCIL) -> BOTH depth & stencil DontCare */
    INIT_EXEC(&temp_rt, NULL, &depth_d24s8);
    cmds[1].kind = MC_CLEAR_DS; cmds[1].u.clear.res = &depth_d24s8; cmds[1].u.clear.v = v0;
    cmds[1].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH | D3D12_CLEAR_FLAG_STENCIL;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 1) == 1);
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 2) == 1);

    /* POS 5: D24S8 -> whole DiscardResource -> BOTH depth & stencil DontCare */
    INIT_EXEC(&temp_rt, NULL, &depth_d24s8);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &depth_d24s8; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 1) == 1);
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 2) == 1);

    /* POS 6: Multi-draw same pass, then Discard(depth, whole) before ListEnd -> DontCare */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1] = mk_draw_cmd(1);
    cmds[2].kind = MC_PSO;
    cmds[3] = mk_draw_cmd(1);
    cmds[4].kind = MC_DISCARD; cmds[4].u.discard.res = &depth_f32; cmds[4].u.discard.whole = 1;
    l.ncmds = 5;
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 1);
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0); /* temp_rt NOT discarded -> Store! */

    /* POS 7: DENY_SHADER_RESOURCE depth survives an intervening unrelated pass -> ClearDS -> DontCare */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1] = mk_rts_cmd(&pool, &other_rt, NULL, NULL, v0);
    cmds[2] = mk_draw_cmd(1);
    cmds[3].kind = MC_CLEAR_DS; cmds[3].u.clear.res = &depth_f32; cmds[3].u.clear.v = v0;
    cmds[3].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH;
    l.ncmds = 4;
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 1);

    /* POS 8: MRT apply_stores: RT0=swapchain (Store), RT1=temp (DontCare), Depth=D32F (DontCare) */
    INIT_EXEC(&swap_rt, &temp_rt, &depth_f32);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &swap_rt; cmds[1].u.discard.whole = 1;
    cmds[2].kind = MC_DISCARD; cmds[2].u.discard.res = &temp_rt; cmds[2].u.discard.whole = 1;
    cmds[3].kind = MC_CLEAR_DS; cmds[3].u.clear.res = &depth_f32; cmds[3].u.clear.v = v0;
    cmds[3].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH;
    l.ncmds = 4;
    struct WMTRenderPassInfo rpi;
    memset(&rpi, 0, sizeof rpi);
    rpi.colors[0].texture = swap_rt.texture; rpi.colors[0].store_action = WMTStoreActionStore;
    rpi.colors[1].texture = temp_rt.texture; rpi.colors[1].store_action = WMTStoreActionStore;
    rpi.depth.texture = depth_f32.texture;   rpi.depth.store_action = WMTStoreActionStore;
    exec_rp_tbdr_apply_stores(&e, &rpi);
    assert(rpi.colors[0].store_action == WMTStoreActionStore);     /* Swapchain ALWAYS Store! */
    assert(rpi.colors[1].store_action == WMTStoreActionDontCare);  /* Temp RT dropped! */
    assert(rpi.depth.store_action == WMTStoreActionDontCare);      /* Temp Depth dropped! */

    /* ---- NEGATIVE GUARD MATRIX (ALL MUST STAY StoreActionStore == 0) ---- */

    /* NEG 1: Swapchain backbuffer even before full ClearRT */
    INIT_EXEC(&swap_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &swap_rt; cmds[1].u.clear.v = v0;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &swap_rt, &v0, 0) == 0);

    /* NEG 2: Borrowed drawable */
    INIT_EXEC(&borrowed_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &borrowed_rt; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &borrowed_rt, &v0, 0) == 0);

    /* NEG 3: Placed/aliased heap texture */
    struct mad_memheap heap = { .id = 1 };
    struct mad_resource placed_rt = temp_rt; placed_rt.placed_heap = &heap;
    INIT_EXEC(&placed_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &placed_rt; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &placed_rt, &v0, 0) == 0);

    /* NEG 4: UAV / Simultaneous-access texture */
    struct mad_resource uav_rt = temp_rt; uav_rt.desc.Flags |= D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    INIT_EXEC(&uav_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &uav_rt; cmds[1].u.clear.v = v0;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &uav_rt, &v0, 0) == 0);
    struct mad_resource sim_rt = temp_rt; sim_rt.desc.Flags |= D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
    INIT_EXEC(&sim_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &sim_rt; cmds[1].u.clear.v = v0;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &sim_rt, &v0, 0) == 0);

    /* NEG 5: Partial-rect ClearRT / ClearDS */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &temp_rt; cmds[1].u.clear.v = v0; cmds[1].u.clear.nrect = 1;
    cmds[2].kind = MC_CLEAR_DS; cmds[2].u.clear.res = &depth_f32; cmds[2].u.clear.v = v0;
    cmds[2].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH; cmds[2].u.clear.nrect = 1;
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 0);

    /* NEG 6: Mismatched mip/slice view Clear */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &temp_rt; cmds[1].u.clear.v = v_mip1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 7: D24S8/D32S8 partial-aspect clear (Depth-only OR Stencil-only -> BOTH stay Store!) */
    INIT_EXEC(&temp_rt, NULL, &depth_d24s8);
    cmds[1].kind = MC_CLEAR_DS; cmds[1].u.clear.res = &depth_d24s8; cmds[1].u.clear.v = v0;
    cmds[1].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 1) == 0);
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 2) == 0);
    cmds[1].u.clear.flags = D3D12_CLEAR_FLAG_STENCIL;
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 1) == 0);
    assert(mad_rp_tbdr_store_dead(&e, &depth_d24s8, &v0, 2) == 0);

    /* NEG 8: Partial Discard (whole == 0) */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &temp_rt; cmds[1].u.discard.whole = 0;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 9: Mid-pass Discard followed by another Draw in same pass -> Draw redefines it -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &temp_rt; cmds[1].u.discard.whole = 1;
    cmds[2] = mk_draw_cmd(1);
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 10: Intervening other-RT Draw when temp_rt CAN be sampled as SRV -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1] = mk_rts_cmd(&pool, &other_rt, NULL, NULL, v0);
    cmds[2] = mk_draw_cmd(1);
    cmds[3].kind = MC_CLEAR_RT; cmds[3].u.clear.res = &temp_rt; cmds[3].u.clear.v = v0;
    l.ncmds = 4;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 11: Intervening Compute Dispatch (SRV/UAV read) -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DISPATCH;
    cmds[2].kind = MC_CLEAR_RT; cmds[2].u.clear.res = &temp_rt; cmds[2].u.clear.v = v0;
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 12: Intervening ResourceBarrier naming r or barrier.all -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_BARRIER; cmds[1].u.barrier.n = 1; cmds[1].u.barrier.res[0] = &temp_rt;
    cmds[2].kind = MC_CLEAR_RT; cmds[2].u.clear.res = &temp_rt; cmds[2].u.clear.v = v0;
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    cmds[1].u.barrier.n = 0; cmds[1].u.barrier.all = 1;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 13: Barrier on OTHER resource splits pass -> subsequent Draw on same r reloads it -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_BARRIER; cmds[1].u.barrier.n = 1; cmds[1].u.barrier.res[0] = &other_rt;
    cmds[2] = mk_draw_cmd(1);
    cmds[3].kind = MC_DISCARD; cmds[3].u.discard.res = &temp_rt; cmds[3].u.discard.whole = 1;
    l.ncmds = 4;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 14: Intervening Copy / Resolve / MetalFX naming r -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_COPY_T2T; cmds[1].u.tt.src = &temp_rt; cmds[1].u.tt.dst = &other_rt;
    cmds[2].kind = MC_DISCARD; cmds[2].u.discard.res = &temp_rt; cmds[2].u.discard.whole = 1;
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    cmds[1].kind = MC_RESOLVE;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    struct bcd_fx_frame fx_f;
    memset(&fx_f, 0, sizeof fx_f);
    fx_f.color = &temp_rt;
    cmds[1].kind = MC_BCD_FX; cmds[1].u.fx = &fx_f;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 15: Intervening re-bind of r in a different pass + Draw -> Store! */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1] = mk_rts_cmd(&pool, &other_rt, NULL, &depth_f32, v0);
    cmds[2] = mk_draw_cmd(1);
    cmds[3].kind = MC_CLEAR_DS; cmds[3].u.clear.res = &depth_f32; cmds[3].u.clear.v = v0;
    cmds[3].u.clear.flags = D3D12_CLEAR_FLAG_DEPTH;
    l.ncmds = 4;
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 0);

    /* NEG 16: ExecuteBundle merged into list -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    l.has_bundle = 1;
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &temp_rt; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 17: ListEnd without Discard/Clear (cross-list reuse!) -> Store! */
    INIT_EXEC(&temp_rt, NULL, &depth_f32);
    cmds[1] = mk_draw_cmd(1);
    l.ncmds = 2;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    assert(mad_rp_tbdr_store_dead(&e, &depth_f32, &v0, 1) == 0);

    /* NEG 18: Indirect draw in pass (probe could split encoder) -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DRAW_INDIRECT;
    cmds[2].kind = MC_DISCARD; cmds[2].u.discard.res = &temp_rt; cmds[2].u.discard.whole = 1;
    l.ncmds = 3;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

    /* NEG 19: Query heaps / Capture / rp-carry active -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_DISCARD; cmds[1].u.discard.res = &temp_rt; cmds[1].u.discard.whole = 1;
    l.ncmds = 2;
    dev.has_query_heaps = 1; assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0); dev.has_query_heaps = 0;
    g_capture_on = 1; assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0); g_capture_on = 0;
    q.rp_next = &l; g_cfg_rp_carry = 1; assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);
    q.rp_next = NULL; g_cfg_rp_carry = 0;

    /* NEG 20: Rect-clear on OTHER resource splits pass before Draw 2 on r -> Store! */
    INIT_EXEC(&temp_rt, NULL, NULL);
    cmds[1].kind = MC_CLEAR_RT; cmds[1].u.clear.res = &other_rt; cmds[1].u.clear.v = v0; cmds[1].u.clear.nrect = 1;
    cmds[2] = mk_draw_cmd(1);
    cmds[3].kind = MC_DISCARD; cmds[3].u.discard.res = &temp_rt; cmds[3].u.discard.whole = 1;
    l.ncmds = 4;
    assert(mad_rp_tbdr_store_dead(&e, &temp_rt, &v0, 0) == 0);

#undef INIT_EXEC
    ideck_cmd_destroy(&pool);
    puts("[9/9] PASS rp-tbdr-opt Load/Store matrix (8 positive + 20 negative guards all verified)");
}

int main(void) {
#if defined(DECK_OPT_HAVE_WAVE3_EXTRACTED)
    puts("Running DeckD3D12OptTest [mode=extracted-pe-full]");
#elif defined(DECK_OPT_EXTRACTED)
    puts("Running DeckD3D12OptTest [mode=extracted-pe]");
#else
    puts("Running DeckD3D12OptTest [mode=standalone]");
#endif
    test_fence_chain_state_machine();
    test_residency_always_on();
    test_rt_compression_whitelist();
    test_reset_wait_concurrent();
    test_compact_snapshot_concurrent();
    test_rolling_retire_pending();
    test_indirect_fast_admission();
    test_ring_share_pressure_and_tsan();
    test_rp_tbdr_load_store_matrix();
    puts("ALL DeckD3D12OptTest CHECKS PASSED (9/9)");
    return 0;
}
