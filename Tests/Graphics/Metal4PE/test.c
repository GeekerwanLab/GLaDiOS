// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// PE control flow is extracted from the restored C source by run.py.
// Win32, the command payloads and Metal are simulated. No GPU is needed.
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <os/lock.h>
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
typedef os_unfair_lock SRWLOCK;
#define S_OK ((HRESULT)0)
#define DXGI_ERROR_DEVICE_REMOVED ((HRESULT)0x887A0005L)
#define STDMETHODCALLTYPE
#define InitializeSRWLock(p) (*(p)=(os_unfair_lock)OS_UNFAIR_LOCK_INIT)
#define AcquireSRWLockExclusive os_unfair_lock_lock
#define ReleaseSRWLockExclusive os_unfair_lock_unlock
#define EnterCriticalSection(p) ((void)(++*(p)))
#define LeaveCriticalSection(p) assert((*(p))-- > 0)
#define InterlockedIncrement(p) __atomic_add_fetch((p),1,__ATOMIC_SEQ_CST)
#define InterlockedDecrement(p) __atomic_sub_fetch((p),1,__ATOMIC_SEQ_CST)
#define InterlockedIncrement64 InterlockedIncrement
#define InterlockedExchange(p,n) __atomic_exchange_n((p),(n),__ATOMIC_SEQ_CST)
#define InterlockedExchange64 InterlockedExchange
#define InterlockedExchangeAdd(p,n) __atomic_fetch_add((p),(n),__ATOMIC_SEQ_CST)
#define InterlockedExchangeAdd64(p,n) __atomic_fetch_add((p),(n),__ATOMIC_SEQ_CST)
static LONG InterlockedCompareExchange(volatile LONG *p,LONG n,LONG expected) {
    __atomic_compare_exchange_n(p,&expected,n,0,__ATOMIC_SEQ_CST,__ATOMIC_SEQ_CST);
    return expected;
}
#define MAD_MTL4_MULTI_LIST_MAX 48u
#define MAD_MTL4_MULTI_SEG_MAX 256u
#define MAD_EB_ALIGN(n) (((n)+15u)&~(size_t)15u)
#define BCD_FX_TAG 0xbc170000u
#define MAD_F6_PEND_MAX 8u
#define MAD_LIST_HAS_M4_WORK 1u
#define MAD_LIST_HAS_M3_EDGE 4u
#define MAD_LIST_HAS_RTS_OR_FX 8u
enum { WMTStoreActionDontCare=0, WMTStoreActionStore=1, WMTStoreActionUnknown=99,
       MAD_EB_RENDER=0, MAD_EB_COMPUTE=1, MAD_EB_BLIT=2,
       MC_QUERY_END=100, MC_QUERY_RESOLVE, MC_BCD_FX, MC_DRAW, MC_DRAW_INDEXED,
       MC_DRAW_INDIRECT, MC_DRAW_INDEXED_INDIRECT, MC_DISPATCH, MC_DISPATCH_INDIRECT,
       MC_COPY_BB, MC_COPY_B2T, MC_COPY_T2B, MC_COPY_T2T, MC_FILL_BB, MC_FILL_TEX,
       MC_WBI, MC_RESOLVE, MC_CLEAR_RT, MC_CLEAR_DS, MC_BARRIER, MC_RTS, MC_DISCARD,
       MC_PSO, MC_TOPO, D3D12_QUERY_TYPE_OCCLUSION, D3D12_QUERY_TYPE_TIMESTAMP,
       D3D12_QUERY_HEAP_TYPE_OCCLUSION, D3D12_QUERY_HEAP_TYPE_TIMESTAMP, F6_BLIT };
enum {
    WMTRenderCommandNop = 1, WMTRenderCommandUseResource,
    WMTRenderCommandSetVertexBuffer, WMTRenderCommandSetVertexBufferOffset,
    WMTRenderCommandSetFragmentBuffer, WMTRenderCommandSetFragmentBufferOffset,
    WMTRenderCommandSetFragmentBytes, WMTRenderCommandSetFragmentTexture,
    WMTRenderCommandSetVertexTexture, WMTRenderCommandSetFragmentSamplerState,
    WMTRenderCommandSetVertexSamplerState, WMTRenderCommandSetRasterizerState,
    WMTRenderCommandSetViewports, WMTRenderCommandSetScissorRects,
    WMTRenderCommandSetPSO, WMTRenderCommandSetDSSO,
    WMTRenderCommandSetBlendFactorAndStencilRef, WMTRenderCommandSetBlendFactor,
    WMTRenderCommandSetVisibilityMode, WMTRenderCommandDraw,
    WMTRenderCommandDrawIndexed, WMTRenderCommandDrawIndirect,
    WMTRenderCommandDrawIndexedIndirect, WMTRenderCommandMemoryBarrier,
    WMTRenderCommandWaitForFence, WMTRenderCommandUpdateFence,
    WMTRenderCommandSetViewport, WMTRenderCommandSetScissorRect,
    WMTRenderCommandSetObjectBuffer, WMTRenderCommandSetObjectBufferOffset,
    WMTRenderCommandSetMeshBuffer, WMTRenderCommandSetMeshBufferOffset,
    WMTRenderCommandDrawMeshThreadgroups, WMTRenderCommandDrawMeshThreadgroupsIndirect,
    WMTRenderCommandDXMTGeometryDraw
};
enum {
    WMTComputeCommandNop = 1, WMTComputeCommandDispatch,
    WMTComputeCommandDispatchThreads, WMTComputeCommandDispatchIndirect,
    WMTComputeCommandSetPSO, WMTComputeCommandSetBuffer,
    WMTComputeCommandSetBufferOffset, WMTComputeCommandUseResource,
    WMTComputeCommandSetBytes, WMTComputeCommandSetTexture,
    WMTComputeCommandWaitForFence, WMTComputeCommandUpdateFence
};
enum {
    WMTBlitCommandNop = 1, WMTBlitCommandCopyFromBufferToBuffer,
    WMTBlitCommandCopyFromBufferToTexture, WMTBlitCommandCopyFromTextureToBuffer,
    WMTBlitCommandCopyFromTextureToTexture, WMTBlitCommandGenerateMipmaps,
    WMTBlitCommandWaitForFence, WMTBlitCommandUpdateFence,
    WMTBlitCommandFillBuffer, WMTBlitCommandOptimizeContentsForGPUAccess
};
typedef int D3D_PRIMITIVE_TOPOLOGY;
#define D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST 4
#define D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST 33
enum WMTCommandBufferStatus { WMTCommandBufferStatusCommitted=2, WMTCommandBufferStatusCompleted=4,
                              WMTCommandBufferStatusError=5 };
struct WMTRenderPassInfo { struct { UINT64 texture; UINT store_action; } colors[8],depth,stencil; };
struct wmtcmd_base { UINT type; union { void *ptr; } next; };
#include "requests.inc"
enum WMTPixelFormat { RGBA = 1, BGRA = 2 };
struct WMTFXTemporalScalerProps {
    unsigned input_content_width, input_content_height, reset, depth_reversed;
    float jitter_offset_x, jitter_offset_y, motion_vector_scale_x, motion_vector_scale_y, pre_exposure;
};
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
    struct WMTFXTemporalScalerProps base;
    UINT32 cx, cy, dx, dy, mx, my, ox, oy;
    obj_handle_t mask;
    UINT32 rx, ry;
};
struct bcd_fx_cache {
    SRWLOCK lock; int has_frame;
    UINT32 history;
    volatile LONG frame_count;
    obj_handle_t scaler;
    struct bcd_wmt_info descriptor;
};
typedef struct mad_resource {
    obj_handle_t bcd_fx_2d;
    obj_handle_t texture;
    obj_handle_t buffer;
    UINT64 buf_off, size;
    void *cpu;
    UINT32 tex_pf, width, height;
    int has_stencil;
    int refs;
} ID3D12Resource;
typedef struct mad_queryheap {
    struct { UINT Type, Count; } desc;
    obj_handle_t ts_buf;
    void *ts_cpu;
    volatile LONG sw_ts_pending;
    int refs;
} ID3D12QueryHeap;
struct wmtcmd_blit_copy_from_buffer_to_buffer {
    UINT type;
    union { void *ptr; } next;
    obj_handle_t src, dst;
    UINT64 src_offset, dst_offset, copy_length;
};
struct mad_rtvp { UINT level, layers; };
struct bcd_fx_frame {
    struct mad_resource *color, *depth, *motion, *output, *mask, *exposure;
    UINT32 out_w, out_h, flags, history;
    struct bcd_wmt_props props;
};
struct mad_tess { int is_gs; };
struct mad_pso {
    const char *vs_name;
    int is_compute;
    int gs_emu, has_tess;
    struct mad_tess *tess, *tess_strip;
};
struct mad_device {
    struct mad_m4_life *m4life;
    struct bcd_fx_cache bcd_fx;
    struct mad_mhret { obj_handle_t heap; UINT64 serial; void *mem; obj_handle_t obj; } *mhret;
    unsigned nmhret,mhret_cap;
    LONG device_lost,mtl4_m3_open,mtl4_m3_busy,mtl4_faulted,mtl4_fault_dumped,resset_dirty;
    LONG mtl4_rec_fail,mtl4_rec_ok,mtl4_batches_ok,mtl4_batches_fb,mtl4_not_ready;
    LONG mtl4_sw_abort,mtl4_sw_ts,mtl4_sw_fx,mtl4_sw_gstess,mtl4_sw_other,mtl4_handoffs;
    LONG mtl4_early_m3,mtl4_candidates;
    LONG mtl4_precheck_rej_faulted,mtl4_precheck_rej_fb_cap,mtl4_precheck_rej_m3_open,mtl4_precheck_rej_m3_inflight;
    LONG mtl4_lock_rej_fb_cap,mtl4_lock_rej_m3_open,mtl4_lock_rej_m3_inflight;
    LONG mtl4_m3_replays,mtl4_prepare_ok,mtl4_prepare_fail,mtl4_prepare_cancel,mtl4_wasted_prepare;
    LONG mtl4_op58_retry,mtl4_op58_retry_elided,mtl4_sw_resume_skipped_ready,mtl4_fatal_stops;
    LONG mtl4_m3_gated_open,mtl4_precheck_rej_pega_cost,mtl4_pega_gpu_signals,mtl4_pega_cpu_signals;
    LONG mtl4_pega_gate_fails,mtl4_rp_discard_patched,mtl4_fx_v2_segs;
    UINT32 mtl4_ts_freq_hz;
    LONG mtl4_hw_ts_writes,mtl4_hw_ts_resolves;
    LONG f5_nonrender;
    LONG64 gpu_serial,gpu_serial_committed,gpu_serial_failed,mtl4_sw_wait_ns;
    LONG64 mtl3_last_serial,mtl4_last_serial,mtl4_waited_mtl3,mtl3_waited_mtl4;
    int mtl4_ready_only,mtl4_record_guard,mtl4_pega_on,mtl4_mesh_on;
    int mtl4_fx_temporal_avail,fence_lock,heap_lock,nvis_pending,mtl4_active;
    int mtl4_fx_last_path,mtl4_fx_has_key;
    UINT32 mtl4_pega_min_score,mtl4_fx_last_key[10],mtl4_host_features,fx_providers;
    UINT64 mtl_device,mtl_queue,mtl4_queue,gpu_event,resset,enc_fence;
};
typedef struct mad_device ID3D12Device10;
struct mad_rp_carry {
    obj_handle_t renc;
    struct mad_resource *rp_disc[16];
    unsigned rp_ndisc;
};
struct mad_cmd {
    int kind;
    union {
        struct { struct mad_queryheap *heap; UINT type, index, count; struct mad_resource *dst; UINT64 off; } query;
        struct { struct mad_resource *res; int whole; } discard;
        const struct bcd_fx_frame *fx;
        const struct mad_pso *pso;
        D3D_PRIMITIVE_TOPOLOGY topo;
    } u;
};
struct mad_list {
    int closed,recorded_generation,detached,is_snap,nrings;
    struct {int generation;} *alloc;
    unsigned ncmds;
    UINT32 flags;
    UINT16 m4_work_score;
    const struct mad_cmd *cmds;
    UINT64 ring_batch;
    const char *script;
    unsigned refs;
    const struct mad_pso *pso;
};
typedef struct mad_list ID3D12CommandList;
struct mad_vis_query { struct mad_queryheap *heap; UINT index; UINT64 b, e; UINT64 end_seq; int applied, timestamp; };
struct mad_vis_resolve { struct mad_queryheap *heap; UINT type, start, count; struct mad_resource *dst; UINT64 off; UINT64 seq; };
struct mad_vis_batch {
    int active;
    int has_timestamp;
    UINT64 evseq;
    struct mad_vis_query *q; unsigned nq, qcap;
    struct mad_vis_resolve *r; unsigned nr, rcap;
};
typedef struct mad_queue {
    struct mad_device *device;
    struct mad_m4_batch *m4_open_batch;
    struct mad_rp_carry *rp_carry;
    struct mad_vis_batch *vis;
    struct { int motion; } xess;
    struct { unsigned idx; } f6_pend[MAD_F6_PEND_MAX];
    ID3D12CommandList *const *rp_lists;
    const struct mad_list *rp_next;
    UINT rp_nlists,rp_idx;
    UINT64 last_serial,batch_serial[64],batches,open_cb,executed,rejected;
    UINT64 pending[16],pending_serial[16],open_ticket,open_cmds;
    unsigned open_lists,npending,f6_npend;
    int type,nring_parked,wbi_flush,submit_lock;
    LONG64 open_cb_waited_mtl4;
    obj_handle_t m4_gate_event;
    UINT64 m4_gate_seq,open_cb_gate_val,m4_gate_gpu_pending;
} ID3D12CommandQueue;
struct mad_exec {
    struct mad_queue *q;
    struct mad_list *l;
    const struct mad_pso *pso;
    D3D_PRIMITIVE_TOPOLOGY topo;
    int mode,npend,sk,wr_all,fence_needed,f6_sync_needed,f6_list_start,f6_enc_synced;
    int f6_overflow_sync,f6_natt,f7_all,f7_reason,f7_open,f7_mask;
    int m4_rp_valid,m4_rp_barriers,rp_late;
    obj_handle_t cb,renc;
    unsigned enc_nrt;
    struct mad_resource *enc_rt[8], *enc_depth;
    struct mad_rtvp enc_rtp[8], enc_dp;
    UINT64 vis_prev;
};
struct mad_fence { UINT64 value; UINT64 committed; };
typedef struct mad_fence ID3D12Fence;
struct madeira_ctl_args {UINT32 op,ret; UINT64 ptr,len;};
struct mad_eb { struct mad_mtl4_rec mtl4_rec; };
enum { MAX_CB=8200, GATE_EV_BASE=80000, MAX_GATE_EV=16, RESOURCE=100000, OLD=90000, NEW=90001, NEW2=90002, MAX_REF=4096, MOCK_FB_RING=256 };
static struct mad_device dev;
static struct mad_eb g_eb;
static struct mad_queue qa,qb;
static void corrupt_batch_owner(struct mad_m4_batch *b, struct mad_queue *other);
static struct {
    int refs,committed,status;
    unsigned n;
    UINT64 signal;
    obj_handle_t gate_ev;
    UINT64 gate_wait_val;
    char bytes[320];
} cb[MAX_CB];
struct mock_fb_entry { UINT64 serial; INT32 err; };
static struct {
    unsigned made,committed,attempt,unres,released,encoded,scales,stale,cb_waits;
    unsigned m4,tokens,cancel,fin,host_consumed,tries,issued,emergency,op58_calls,op61_calls,op62_calls,op63_calls;
    unsigned rings_parked,draws_ok,bench_draw_bad_cb,fence_signals,fence_async_calls,cb_retired;
    unsigned m3_extra_rel_under_lock,scaler_old_released,scaler_new_released;
    unsigned gate_ev_next,gate_waits_encoded,gate_sig_only_calls,gate_cpu_sig_calls,gate_cpu_overtakes;
    UINT64 gate_val[MAX_GATE_EV],gate_gpu_queued[MAX_GATE_EV];
    unsigned gate_ev_released[MAX_GATE_EV];
    UINT64 completed,lookup_missing,feedback_error;
    int accept,split,force_full,interleave,multi,failures,bad_index,malformed,fail_pages,fail_alloc;
    int no_feedback,no_status,partial,old_released,drop,force_abort,fail_commit;
    int fail_cancel,commit_precommit_reject,fail_publish_m4,fail_publish_m3,signal_async_ok;
    int fb_faulted,use_ring,expect_scaler_width;
    int fail_new_gate_ev,fail_signal_only,hold_gate_gpu,ts_native_on,fx_on,m4_rp_carry,fail_ts_buf;
    unsigned ts_replay_writes,ts_replay_resolves,ts_replay_order_ok;
    unsigned m4_seg_counts[8];
    struct mad_mtl4_wmt_resolve_ts_seg last_ts_resolve;
    unsigned ts_resolve_count;
    struct wmtcmd_blit_copy_from_buffer_to_buffer last_ts_copy;
    unsigned ts_copy_count;
    UINT32 prep_fb_reason;
    UINT32 last_fx_seg_kind;
    struct mad_mtl4_fx_temporal_seg_v2 last_fx_v2;
    struct bcd_wmt_props last_replay_props;
    struct mock_fb_entry fb_ring[MOCK_FB_RING];
    unsigned fb_head;
    int fx_reset_log[64];
    char fx_path_log[64];
    unsigned fx_log_n;
    const struct bcd_fx_frame *active_fx_frame;
    unsigned char released_once[MAX_REF],unres_once[MAX_REF];
    UINT64 active,active_cb;
    char submitted[20000];
    unsigned n;
    DWORD clock_ms;
    unsigned dead_mask;
} spy;
static int g_sd_state,g_desc_guard,g_fence_strict,g_gpu_sync,g_ic_frames,g_upload_guard,g_sd_gpu_syncs;
static int g_capture_on,g_fault_diag,g_census_on,g_vt_on,g_sk_n,g_mtl4_any_active=1;
static volatile LONG g_mtl4_fx_inline_n,g_fence_waits,g_fence_updates,g_f6_joins,g_perf_signals;
static volatile LONG64 g_tr_store,g_tr_nostore;
static UINT64 g_cap_bytes;

static void fb_ring_push(UINT64 serial, INT32 err) {
    spy.fb_ring[spy.fb_head % MOCK_FB_RING].serial = serial;
    spy.fb_ring[spy.fb_head % MOCK_FB_RING].err = err;
    spy.fb_head++;
}
static int fb_ring_find(UINT64 serial, INT32 *err_out) {
    unsigned count = spy.fb_head < MOCK_FB_RING ? spy.fb_head : MOCK_FB_RING;
    unsigned start = spy.fb_head - count;
    for (unsigned i = start; i < spy.fb_head; i++) {
        const struct mock_fb_entry *e = &spy.fb_ring[i % MOCK_FB_RING];
        if (e->serial == serial) {
            if (err_out) *err_out = e->err;
            return 1;
        }
    }
    return 0;
}
static void fx_log(char path, int reset) {
    assert(spy.fx_log_n < sizeof spy.fx_path_log);
    spy.fx_path_log[spy.fx_log_n] = path;
    spy.fx_reset_log[spy.fx_log_n] = reset ? 1 : 0;
    spy.fx_log_n++;
}
static void NSObject_retain(obj_handle_t o) {
    if (o < MAX_CB) { assert(o && o <= spy.made); cb[o].refs++; }
    else assert(o >= GATE_EV_BASE);
}
static void NSObject_release(obj_handle_t o) {
    if (dev.fence_lock) spy.m3_extra_rel_under_lock++;
    if (o >= GATE_EV_BASE && o < GATE_EV_BASE + MAX_GATE_EV) {
        assert(!dev.fence_lock && !dev.heap_lock);
        spy.gate_ev_released[o - GATE_EV_BASE]++;
        return;
    }
    if (o == OLD) { spy.old_released++; spy.scaler_old_released++; return; }
    if (o == NEW || o == NEW2) { spy.scaler_new_released++; return; }
    if (o < MAX_CB) { assert(o && o <= spy.made && cb[o].refs > 0); cb[o].refs--; return; }
    assert(o > RESOURCE && o < RESOURCE + MAX_REF && !dev.fence_lock && !dev.heap_lock);
    unsigned i = (unsigned)(o - RESOURCE);
    assert(!spy.released_once[i]++ && spy.unres_once[i] == i % 2);
    spy.released++;
}
static void mad_unresident(struct mad_device *d, obj_handle_t o) {
    assert(d == &dev && !d->fence_lock && !d->heap_lock && o > RESOURCE && o < RESOURCE + MAX_REF);
    unsigned i = (unsigned)(o - RESOURCE);
    assert(i % 2 && !spy.unres_once[i]++ && !spy.released_once[i]);
    spy.unres++;
}
static enum WMTCommandBufferStatus MTLCommandBuffer_status(obj_handle_t h) {
    assert(!dev.fence_lock && cb[h].refs > 0 && cb[h].committed);
    return cb[h].status;
}
static bool fail(int at) {
    if (spy.failures && spy.bad_index == at) { spy.failures--; return true; }
    return false;
}
static obj_handle_t MTLCommandQueue_commandBuffer(obj_handle_t queue) {
    assert(queue == dev.mtl_queue && !dev.fence_lock);
    spy.attempt++;
    if (fail(-1)) return 0;
    assert(spy.made + 1 < MAX_CB);
    return ++spy.made;
}
static obj_handle_t MTLDevice_newSharedEvent(obj_handle_t d) {
    assert(d == dev.mtl_device && !dev.fence_lock);
    if (spy.fail_new_gate_ev) return 0;
    assert(spy.gate_ev_next < MAX_GATE_EV);
    return (obj_handle_t)(GATE_EV_BASE + spy.gate_ev_next++);
}
static UINT64 mock_event_signaled(obj_handle_t ev) {
    if (ev == dev.gpu_event) return spy.completed;
    assert(ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV);
    return spy.gate_val[ev - GATE_EV_BASE];
}
static void MTLSharedEvent_signalValue(obj_handle_t ev, UINT64 val) {
    assert(ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV);
    unsigned idx = (unsigned)(ev - GATE_EV_BASE);
    if (spy.gate_gpu_queued[idx] > spy.gate_val[idx]) spy.gate_cpu_overtakes++;
    if (val > spy.gate_val[idx]) spy.gate_val[idx] = val;
    spy.gate_cpu_sig_calls++;
}
static void MTLCommandBuffer_encodeWaitForEvent(obj_handle_t h, obj_handle_t ev, UINT64 val) {
    assert(h && !dev.fence_lock);
    if (ev == dev.gpu_event) {
        assert(val == (UINT64)dev.mtl4_last_serial && (dev.mtl4_m3_open > 0 || dev.mtl4_m3_gated_open > 0));
        spy.cb_waits++;
        return;
    }
    assert(ev >= GATE_EV_BASE && ev < GATE_EV_BASE + MAX_GATE_EV && dev.mtl4_m3_gated_open > 0 && val > 0);
    cb[h].gate_ev = ev;
    cb[h].gate_wait_val = val;
    spy.gate_waits_encoded++;
}
static void MTLCommandBuffer_encodeSignalEvent(obj_handle_t h, obj_handle_t ev, UINT64 val) {
    assert(h && ev == dev.gpu_event && val == (UINT64)dev.gpu_serial && dev.fence_lock && !cb[h].signal);
    cb[h].signal = val;
}
static void append(char c) {
    assert(spy.n + 1 < sizeof spy.submitted);
    spy.submitted[spy.n++] = c;
}
static void MTLCommandBuffer_commit(obj_handle_t h) {
    assert(dev.fence_lock && !spy.active && cb[h].refs && !cb[h].committed++ && cb[h].signal);
    for (unsigned i = 0; i < cb[h].n; i++) append(cb[h].bytes[i]);
    cb[h].status = spy.no_status ? WMTCommandBufferStatusCommitted : WMTCommandBufferStatusCompleted;
    spy.committed++;
    if (!spy.no_status) spy.completed = cb[h].signal;
    /* Fault injection: simulate post-commit mad_m4_publish failure inside mad_queue_flush. */
    if (spy.fail_publish_m3 && qa.m4_open_batch && qa.open_cb == h) {
        spy.fail_publish_m3 = 0;
        corrupt_batch_owner(qa.m4_open_batch, &qb);
    }
}
static obj_handle_t encoder(obj_handle_t h) {
    assert(h && !spy.active && cb[h].refs && !cb[h].committed && cb[h].n < sizeof cb[h].bytes);
    if (fail((int)cb[h].n)) return 0;
    spy.active_cb = h;
    return spy.active = h + 1;
}
static void encode(obj_handle_t enc, struct wmtcmd_base *c, char k) {
    assert(enc == spy.active && enc && c && !c->next.ptr &&
           (c->type == (unsigned)k || (k == 'B' && c->type == WMTBlitCommandCopyFromBufferToBuffer)));
    obj_handle_t h = spy.active_cb;
    cb[h].bytes[cb[h].n++] = k;
    spy.encoded++;
}
#define MTLCommandBuffer_renderCommandEncoder(h,r) encoder(h)
#define MTLCommandBuffer_computeCommandEncoder(h,c) encoder(h)
#define MTLCommandBuffer_blitCommandEncoder(h) encoder(h)
static obj_handle_t (MTLCommandBuffer_renderCommandEncoder)(obj_handle_t h, struct WMTRenderPassInfo *rp) {
    assert(rp->colors[0].texture);
    return encoder(h);
}
static obj_handle_t (MTLCommandBuffer_computeCommandEncoder)(obj_handle_t h, bool concurrent) {
    assert(concurrent);
    return encoder(h);
}
static obj_handle_t (MTLCommandBuffer_blitCommandEncoder)(obj_handle_t h) { return encoder(h); }
static void MTLRenderCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { encode(h, p, 'R'); }
static void MTLComputeCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { encode(h, p, 'C'); }
static void MTLBlitCommandEncoder_encodeCommands(obj_handle_t h, struct wmtcmd_base *p) { encode(h, p, 'B'); }
static void MTLCommandEncoder_endEncoding(obj_handle_t h) { assert(spy.active == h); spy.active = 0; }
static obj_handle_t MTLDevice_newTemporalScaler(obj_handle_t d, const void *desc) {
    const struct bcd_wmt_info *di = (const struct bcd_wmt_info *)desc;
    assert(d == dev.mtl_device);
    if (spy.expect_scaler_width) assert(di->base.output_width == (unsigned)spy.expect_scaler_width);
    spy.scales++;
    if (fail(-2)) return 0;
    return (di->base.output_width == 640u) ? NEW : NEW2;
}
static void MTLCommandBuffer_encodeTemporalScale(obj_handle_t h, obj_handle_t scaler,
    obj_handle_t a, obj_handle_t out, obj_handle_t depth, obj_handle_t motion, obj_handle_t exposure,
    obj_handle_t extra, const void *props) {
    const struct bcd_wmt_props *pr = (const struct bcd_wmt_props *)props;
    assert(a && out && depth && motion && !extra && h && cb[h].refs);
    (void)exposure;
    if (spy.expect_scaler_width == 640 && scaler != NEW) spy.stale++;
    spy.last_replay_props = *pr;
    fx_log('R', (int)pr->base.reset);
    cb[h].bytes[cb[h].n++] = 'F';
}
static void complete_m4(UINT64 serial) {
    assert(dev.fence_lock && serial == (UINT64)dev.gpu_serial);
    spy.m4++;
    for (unsigned i = 0; i < g_eb.mtl4_rec.nseg; i++) {
        UINT32 k = g_eb.mtl4_rec.segs[i].kind;
        if (k < 8u) spy.m4_seg_counts[k]++;
        if (k == MAD_MTL4_SEG_RESOLVE_TIMESTAMPS && g_eb.mtl4_rec.segs[i].head) {
            spy.last_ts_resolve = *(const struct mad_mtl4_wmt_resolve_ts_seg *)g_eb.mtl4_rec.segs[i].head;
            spy.ts_resolve_count++;
        } else if (k == 2u && g_eb.mtl4_rec.segs[i].head &&
                   g_eb.mtl4_rec.segs[i].head->type == WMTBlitCommandCopyFromBufferToBuffer) {
            spy.last_ts_copy = *(const struct wmtcmd_blit_copy_from_buffer_to_buffer *)g_eb.mtl4_rec.segs[i].head;
            spy.ts_copy_count++;
        }
        if ((k == MAD_MTL4_SEG_FX_TEMPORAL || k == MAD_MTL4_SEG_FX_TEMPORAL_V2) && g_eb.mtl4_rec.segs[i].head) {
            const struct mad_mtl4_fx_temporal_seg *fxs =
                (const struct mad_mtl4_fx_temporal_seg *)g_eb.mtl4_rec.segs[i].head;
            spy.last_fx_seg_kind = k;
            if (k == MAD_MTL4_SEG_FX_TEMPORAL_V2)
                spy.last_fx_v2 = *(const struct mad_mtl4_fx_temporal_seg_v2 *)g_eb.mtl4_rec.segs[i].head;
            else {
                memset(&spy.last_fx_v2, 0, sizeof spy.last_fx_v2);
                spy.last_fx_v2.base = *fxs;
            }
            fx_log('4', (int)(fxs->flags & 1u));
        }
    }
    if (spy.use_ring) {
        if (serial != spy.lookup_missing)
            fb_ring_push(serial, serial == spy.feedback_error ? -17 : 0);
    }
    if (!spy.no_feedback) spy.completed = serial;
    append('4');
    /* Fault injection: simulate post-commit mad_m4_publish failure inside mad_mtl4_submit_rec. */
    if (spy.fail_publish_m4 && g_eb.mtl4_rec.batch) {
        spy.fail_publish_m4 = 0;
        corrupt_batch_owner(g_eb.mtl4_rec.batch, &qb);
    }
}
static void MadeiraCtl(struct madeira_ctl_args *a) {
    if (a->op == 63) {
        struct mad_mtl4_feedback_req *f = (void *)(uintptr_t)a->ptr;
        spy.op63_calls++;
        assert(!dev.fence_lock && f->queue_handle == dev.mtl4_queue);
        if (spy.fb_faulted) {
            f->faulted = 1;
            f->last_error_code = -20;
        }
        if (!spy.no_feedback && f->lookup_serial && f->lookup_serial != spy.lookup_missing) {
            if (spy.use_ring) {
                INT32 err = 0;
                if (fb_ring_find(f->lookup_serial, &err)) {
                    f->lookup_found = 1;
                    if (err) f->lookup_error_code = err;
                }
            } else {
                f->lookup_found = 1;
                if (f->lookup_serial == spy.feedback_error) f->lookup_error_code = -17;
            }
        }
        a->ret = 1;
    } else if (a->op == 61 || a->op == 58) {
        struct mad_mtl4_wmt_batch *r = (void *)(uintptr_t)a->ptr;
        assert(r->queue_handle == dev.mtl4_queue && r->segment_count && r->flags == 0x50u);
        if (a->op == 61) {
            spy.op61_calls++;
            assert(!dev.fence_lock);
            if (spy.interleave) dev.mtl4_m3_open++;
            if (spy.prep_fb_reason) {
                r->out_fallback_reason = spy.prep_fb_reason;
                a->ret = 0;
            } else {
                a->ret = spy.accept && !spy.force_full ? ++spy.tokens : 0;
            }
        } else {
            spy.op58_calls++;
            assert(dev.fence_lock);
            if (spy.partial == 1) {
                r->out_completion_serial = 77;
                a->ret = 0;
            } else if (spy.accept) {
                if (spy.partial > 1) spy.partial--;
                complete_m4(r->signal_value);
                a->ret = 1;
            } else {
                a->ret = 0;
            }
        }
    } else {
        struct mad_mtl4_commit_prepared_req *r = (void *)(uintptr_t)a->ptr;
        spy.op62_calls++;
        assert(a->op == 62);
        if (r->flags & MAD_MTL4_COMMIT_FLAG_SIGNAL_ONLY) {
            assert(dev.fence_lock && r->queue_handle == dev.mtl4_queue);
            assert(r->signal_event_handle >= GATE_EV_BASE &&
                   r->signal_event_handle < GATE_EV_BASE + MAX_GATE_EV && r->signal_value > 0);
            spy.gate_sig_only_calls++;
            if (spy.fail_signal_only) {
                a->ret = 0;
            } else {
                unsigned idx = (unsigned)(r->signal_event_handle - GATE_EV_BASE);
                if (r->signal_value > spy.gate_gpu_queued[idx]) spy.gate_gpu_queued[idx] = r->signal_value;
                if (!spy.hold_gate_gpu && r->signal_value > spy.gate_val[idx]) spy.gate_val[idx] = r->signal_value;
                a->ret = 1;
            }
            return;
        }
        assert(r->prepared_token == spy.tokens);
        if (r->flags & MAD_MTL4_COMMIT_FLAG_CANCEL) {
            /* Cancel MUST ALWAYS run outside fence_lock! */
            assert(!dev.fence_lock);
            spy.cancel++;
            a->ret = spy.fail_cancel ? 0 : 1;
        } else if (spy.fail_commit) {
            assert(dev.fence_lock);
            if (spy.commit_precommit_reject) {
                r->flags |= MAD_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
                spy.host_consumed++;
            }
            a->ret = 0;
        } else {
            assert(dev.fence_lock);
            complete_m4(r->signal_value);
            spy.fin++;
            a->ret = 1;
        }
    }
}
#define mad_mtl4_split_submit_on() (spy.split)
#define mad_mtl4_now_ns_pe() 1ull
#define MTLSharedEvent_signaledValue(e) mock_event_signaled(e)
#define mad_m4_trace_push_locked(...) assert(dev.fence_lock)
#define mad_m4_trace_dump_locked(...) assert(dev.fence_lock)
#define mad_ring_unpark(...) abort()
#define mad_vis_retire_serial(...) ((void)0)
#define mad_vis_flush(...) assert(dev.fence_lock)
#define mad_vis_flush_mtl4(...) assert(dev.fence_lock)
#define mad_ticket_commit(...) abort()
#define mad_ug_gpu_copy(...) abort()
#define mad_cbmeta_put(...) ((void)0)
#define mad_queue_revive(d) assert((d)==&dev)
#define mad_grow(...) (abort(),0)
#define mad_fault_info_on() 0
#define MTLResidencySet_commit(e) assert((e)==dev.resset)
#define f6_join(q) ((q)->f6_npend=0)
#define mad_rolling_retire_on() 1
#define mad_eb_cur() (&g_eb)
#define mad_eb_flush_cur(...) ((void)0)
#define mad_eb_repoint(...) abort()
#define mad_mtl4_wmt_op_ok(kind,op,mesh) ((void)(kind), (void)(op), (void)(mesh), !spy.force_abort)
#define mad_eb_size(kind, p, pay, plen) (spy.malformed ? 0u : ((kind) == MAD_EB_BLIT && (p)->type == WMTBlitCommandCopyFromBufferToBuffer ? sizeof(struct wmtcmd_blit_copy_from_buffer_to_buffer) : sizeof(struct wmtcmd_base)))
#define mad_tick_ms() spy.clock_ms
#define Sleep(n) (spy.clock_ms+=(n))
static void d3d12_log(const char *format, ...) { (void)format; }
static void mad_queue_retire_pending(struct mad_queue *q, int rolling) {
    assert(rolling);
    for (unsigned i = 0; i < q->npending; i++) NSObject_release(q->pending[i]);
    q->npending = 0;
}
static void *checked_malloc(size_t n);
static void *checked_realloc(void *p, size_t n);
#define malloc checked_malloc
#define realloc checked_realloc
#include "logic.inc"
#undef malloc
#undef realloc
static void corrupt_batch_owner(struct mad_m4_batch *b, struct mad_queue *other) {
    b->owner = other;
}
static void *checked_malloc(size_t n) {
    if (n == sizeof(struct mad_m4_batch) && spy.fail_pages) { spy.emergency++; return NULL; }
    return malloc(n);
}
static void *checked_realloc(void *p, size_t n) { return spy.fail_alloc ? NULL : realloc(p, n); }
#define mad_mtl4_cmd_needs_mtl3_state_d(d,c,pso,topo) ((void)(d), (void)(pso), (void)(topo), (c)->kind == 'M')
#define mad_mtl4_cmd_is_gpu_work(c) ((c)->kind != 'M')
static int script_fx_frame_supported(const struct mad_device *d, const struct bcd_fx_frame *p) {
    UINT32 has_off;
    if (!d || !p || !p->color || !p->depth || !p->motion || !p->output) return 0;
    has_off = p->props.cx | p->props.cy | p->props.dx | p->props.dy |
              p->props.mx | p->props.my | p->props.ox | p->props.oy |
              p->props.rx | p->props.ry;
    if (has_off && !(d->mtl4_host_features & MAD_MTL4_FEAT_FX_SUBRECT_OFFSETS)) return 0;
    return 1;
}
#define mad_mtl4_fx_frame_supported(d,p) script_fx_frame_supported((d),(p))
#define ideck_xess_drop(q) ((void)(q))
#define mad_enc_fence_obj(d) ((d)->enc_fence)
#define f6_fence(q,i) ((obj_handle_t)((i)+1))
#define f6_encode(...) ((void)0)
#define MAD_SKIP(e) ((void)(e))
#define mad_ring_park(q,l) ((void)(q), (void)(l), spy.rings_parked++)
#define mad_ring_share_on() 0
#define exec_end(e) ((void)(e))
#define exec_flush_clear(e,x) ((void)(e), (void)(x))
#define mad_skin_end(e) ((void)(e))
#define mad_strict_cb_wait(...) abort()
#define mad_ticket_new() 0
#define mad_strict_drain(...) abort()
#define mad_capture_drain(...) abort()
#define mad_sync_diag_load() abort()
#define mad_ug_verify(...) ((void)0)
#define mad_capture_flush(...) ((void)0)
#define mad_skin_flush(...) ((void)0)
static void bcd_fx_encode(struct mad_exec *e, const struct mad_cmd *c) {
    struct mad_device *d = e->q->device;
    const struct bcd_fx_frame *p = c->u.fx;
    int reset;
    assert(e->cb && e->cb != MAD_MTL4_VCB_HANDLE && p);
    AcquireSRWLockExclusive(&d->bcd_fx.lock);
    reset = (!d->bcd_fx.has_frame || d->bcd_fx.history != p->history || p->props.base.reset) ? 1 : 0;
    d->bcd_fx.has_frame = 1;
    d->bcd_fx.history = p->history;
    ReleaseSRWLockExclusive(&d->bcd_fx.lock);
    fx_log('3', reset);
    cb[e->cb].bytes[cb[e->cb].n++] = 'F';
}
static int mad_signal_async(struct mad_queue *q, ID3D12Fence *fence, UINT64 value) {
    (void)q; (void)fence; (void)value;
    spy.fence_async_calls++;
    return spy.signal_async_ok;
}
static void mad_fence_committed(struct mad_fence *f, UINT64 value) { f->committed = value; }
static void mad_cb_retire(struct mad_device *d, obj_handle_t h) {
    (void)d;
    spy.cb_retired++;
    NSObject_release(h);
}
static HRESULT ID3D12Fence_Signal(ID3D12Fence *f, UINT64 value) {
    spy.fence_signals++;
    f->value = value;
    return S_OK;
}
#include "extra.inc"

static struct mad_mtl4_fx_temporal_seg fx = {
    .color_tex=1, .output_tex=2, .depth_tex=3, .motion_tex=4,
    .exposure_tex=5, .mask_tex=6, .input_width=320, .output_width=640
};
static void record(struct mad_mtl4_rec *r, char op) {
    struct WMTRenderPassInfo rp = {0};
    rp.colors[0].texture = 1;
    unsigned kind = op=='R' ? 0 : op=='C' ? 1 : op=='B' ? 2 : op=='F' ? MAD_MTL4_SEG_FX_TEMPORAL : 99;
    obj_handle_t enc = mad_mtl4_rec_open(r, kind, kind==1 ? 2 : 0, kind==0 ? &rp : NULL);
    if (!enc) return;
    if (op == 'F') { r->segs[r->cur_seg].head = (void *)&fx; return; }
    struct wmtcmd_base cmd = { .type = (unsigned)op };
    mad_mtl4_rec_push(r, enc, (int)kind, &cmd);
}
static void exec_draw(struct mad_exec *e, const struct mad_cmd *c) {
    (void)c;
    if (!e->cb) { spy.bench_draw_bad_cb++; return; }
    spy.draws_ok++;
    if (e->cb == MAD_MTL4_VCB_HANDLE) {
        record(&g_eb.mtl4_rec, 'R');
    } else {
        assert(cb[e->cb].refs && !cb[e->cb].committed);
        cb[e->cb].bytes[cb[e->cb].n++] = 'D';
    }
}
static void mad_exec_list(struct mad_queue *q, struct mad_list *l, obj_handle_t buffer) {
    struct mad_eb *m4_eb = &g_eb;
    int m4_mode = buffer == MAD_MTL4_VCB_HANDLE, m4_in_mtl3 = 0;
    unsigned m4_handoffs = 0;
    struct mad_exec e;
    memset(&e, 0, sizeof e);
    e.q = q; e.l = l; e.cb = buffer; e.pso = l->pso; e.topo = D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST;
    for (unsigned i = 0; i < l->ncmds; i++) {
        struct mad_cmd x = { .kind = l->script[i] }, *c = &x;
        if (l->script[i] == 'X' && spy.active_fx_frame) {
            x.kind = MC_BCD_FX;
            x.u.fx = spy.active_fx_frame;
        } else if (l->script[i] == 'D') {
            x.kind = MC_DRAW;
        }
#include "handoff.inc"
        if (x.kind == MC_DRAW) {
#include "bench_m4.inc"
            exec_draw(&e, c);
            continue;
        }
        if (x.kind == MC_BCD_FX) {
            if (!deck_exec_bcd_fx_mtl4(&e, c)) {
                if (m4_mode && !m4_in_mtl3 && m4_eb)
                    m4_eb->mtl4_rec.incomplete = m4_eb->mtl4_rec.aborted = 1;
                else
                    deck_exec_bcd_fx(&e, c);
            }
            continue;
        }
        if (e.cb == MAD_MTL4_VCB_HANDLE) {
            record(&g_eb.mtl4_rec, (char)c->kind);
            if (spy.m4_rp_carry && c->kind == 'R' && q->rp_carry && q->rp_next)
                q->rp_carry->renc = (obj_handle_t)(MAD_MTL4_VENC_TAG | (UINT64)g_eb.mtl4_rec.cur_seg);
            if (!i) for (unsigned k = 0; k < l->refs; k++) {
                unsigned id = ++spy.issued;
                mad_es_release_ex(RESOURCE + id, id % 2);
            }
        } else {
            assert(e.cb && cb[e.cb].refs && !cb[e.cb].committed);
            cb[e.cb].bytes[cb[e.cb].n++] = (char)c->kind;
            if (!i && q->m4_open_batch) for (unsigned k = 0; k < l->refs; k++) {
                unsigned id = ++spy.issued;
                assert(mad_m4_pin(q->m4_open_batch, RESOURCE + id, id % 2));
            }
        }
    }
}
#define NSAutoreleasePool_alloc_init() 0
static struct mad_eb *mad_es_begin(void) { return &g_eb; }
#define mad_es_finish(b) assert(!(b)->mtl4_rec.recording)
#define mad_mtl4_multi_list_on() spy.multi
#define mad_m4_rp_carry_on() spy.m4_rp_carry
#define mad_rs_on() 0
#define mad_tick() 0
#define mad_rs_step(which,t) ((void)*(t))
#define mad_prebuild_lists(...) ((void)0)
static void script_rp_close(struct mad_queue *q) {
    if (q->rp_carry && q->rp_carry->renc) q->rp_carry->renc = 0;
}
#define mad_rp_close(q) script_rp_close(q)
#define mad_rp_next(...) NULL
#include "run.inc"

/* Include REAL M2/M3-PE extracted implementations under clean names to test actual PE logic. */
#undef mad_mtl4_wmt_op_ok
#undef mad_mtl4_cmd_needs_mtl3_state_d
#undef mad_mtl4_fx_frame_supported
#undef mad_rp_next
#define mad_mtl4_fx_on() (spy.fx_on)
#define mad_mtl4_ts_native_on() (spy.ts_native_on)
#define bcd_fx_color_format(pf) ((pf) == RGBA || (pf) == BGRA)
static obj_handle_t mad_qheap_ensure_ts_buf(struct mad_device *d, struct mad_queryheap *qh) {
    (void)d;
    if (!qh || qh->desc.Type != D3D12_QUERY_HEAP_TYPE_TIMESTAMP ||
        !qh->desc.Count || qh->desc.Count > 65536u || spy.fail_ts_buf)
        return 0;
    if (!qh->ts_buf) {
        unsigned id = ++spy.issued;
        if ((id % 2) == 0) id = ++spy.issued;
        qh->ts_buf = (obj_handle_t)(RESOURCE + id);
    }
    return qh->ts_buf;
}
#undef mad_grow
static int mad_grow(void **arr, unsigned *cap, unsigned need, size_t elem) {
    unsigned nc = *cap ? *cap : 8u;
    void *p;
    if (need <= *cap) return 1;
    while (nc < need) nc *= 2u;
    p = realloc(*arr, (size_t)nc * elem);
    if (!p) return 0;
    *arr = p;
    *cap = nc;
    return 1;
}
static void qheap_AddRef(ID3D12QueryHeap *h) { h->refs++; }
static void ID3D12Resource_AddRef(ID3D12Resource *r) { r->refs++; }
static void test_free_vis(struct mad_queue *q) {
    if (!q->vis) return;
    free(q->vis->q);
    free(q->vis->r);
    free(q->vis);
    q->vis = NULL;
}
static int exec_enc_has(const struct mad_exec *e, const struct mad_resource *r) {
    if (!e || !r) return 0;
    for (unsigned k = 0; k < e->enc_nrt && k < 8; k++) if (e->enc_rt[k] == r) return 1;
    return e->enc_depth == r;
}
static int mad_rp_plain(const struct mad_cmd *c, struct mad_resource *const *rt, UINT nrt, const struct mad_resource *depth) {
    (void)rt; (void)nrt; (void)depth;
    return c->kind == MC_DISCARD || c->kind == MC_PSO || c->kind == MC_TOPO;
}
static int exec_rp_dead(struct mad_exec *e, struct mad_resource *r, const struct mad_rtvp *v, int aspect) {
    (void)e; (void)v;
    if (aspect == 1) return (spy.dead_mask & (1u << 8)) != 0;
    if (aspect == 2) return (spy.dead_mask & (1u << 9)) != 0;
    for (unsigned k = 0; k < e->enc_nrt && k < 8; k++)
        if (e->enc_rt[k] == r) return (spy.dead_mask & (1u << k)) != 0;
    return 0;
}
static LONG64 mad_tr_bytes(struct mad_resource *r, UINT level, UINT layers, int stencil) {
    (void)r; (void)level; (void)layers;
    return stencil ? 1024 : 4096;
}
#include "m2_real.inc"
static void m2_test_list_push_switch(struct mad_list *l, int kind) {
#include "list_push_switch.inc"
}

static void begin_case(void) {
    memset(&spy, 0, sizeof spy);
    memset(&dev, 0, sizeof dev);
    memset(&qa, 0, sizeof qa);
    memset(&qb, 0, sizeof qb);
    memset(cb, 0, sizeof cb);
    memset(&g_eb, 0, sizeof g_eb);
    dev.m4life = mad_m4_life_new();
    assert(dev.m4life);
    dev.mtl_device = 1; dev.mtl_queue = 2; dev.mtl4_queue = 3; dev.gpu_event = 4; dev.resset = 5;
    dev.mtl4_record_guard = dev.mtl4_ready_only = dev.mtl4_active = 1;
    dev.mtl4_fx_temporal_avail = 1;
    spy.fx_on = 1;
    dev.gpu_serial = dev.gpu_serial_committed = spy.completed = 100;
    spy.expect_scaler_width = 640;
    g_tr_store = 65536; g_tr_nostore = 0;
    qa.device = qb.device = &dev;
    InitializeSRWLock(&dev.bcd_fx.lock);
}
static void end_case(void) {
    assert(!dev.fence_lock && !dev.heap_lock && !qa.submit_lock && !qb.submit_lock);
    assert(!dev.mtl4_m3_open && !dev.mtl4_m3_gated_open && !qa.open_cb && !qb.open_cb);
    assert(!qa.open_cb_gate_val && !qb.open_cb_gate_val);
    assert(!g_eb.mtl4_rec.batch && !g_eb.mtl4_rec.recording && !g_eb.mtl4_rec.nseg);
    mad_mtl4_rec_free(&g_eb.mtl4_rec);
    mad_queue_retire_pending(&qa, 1); mad_queue_retire_pending(&qb, 1);
    assert(mad_m4_drain(&dev, 3));
    assert(!dev.m4life && spy.tokens == spy.fin + spy.cancel + spy.host_consumed);
    assert(spy.released == spy.issued && spy.unres == (spy.issued + 1) / 2);
    for (unsigned i = 1; i <= spy.made; i++) assert(!cb[i].refs);
}
/* Cleanup helper for terminal quarantine cases where mad_m4_drain MUST return 0. */
static void end_quarantined_case(void) {
    assert(!dev.fence_lock && !dev.heap_lock && !qa.submit_lock && !qb.submit_lock);
    assert(!dev.mtl4_m3_open && !dev.mtl4_m3_gated_open && !qa.open_cb && !qb.open_cb);
    assert(!qa.open_cb_gate_val && !qb.open_cb_gate_val);
    assert(!g_eb.mtl4_rec.batch && !g_eb.mtl4_rec.recording && !g_eb.mtl4_rec.nseg);
    assert(!mad_m4_drain(&dev, 3));
    assert(dev.m4life != NULL);
    mad_mtl4_rec_free(&g_eb.mtl4_rec);
    mad_queue_retire_pending(&qa, 1); mad_queue_retire_pending(&qb, 1);
    /* Reclaim test-harness heap only (avoid ASan leak reports on intentionally quarantined life). */
    struct mad_m4_life *l = dev.m4life;
    struct mad_m4_batch *lists[5] = { l->active, l->head, l->old, l->grace, l->cache };
    for (int k = 0; k < 5; k++) {
        struct mad_m4_batch *b = lists[k];
        while (b) {
            struct mad_m4_batch *nx = b->next;
            while (b) {
                struct mad_m4_batch *m = b->more;
                if (!b->spare) free(b);
                b = m;
            }
            b = nx;
        }
    }
    free(l);
    dev.m4life = NULL;
}
static struct mad_list script(const char *ops, unsigned refs) {
    return (struct mad_list){
        .closed = 1, .script = ops, .ncmds = (unsigned)strlen(ops),
        .flags = (ops[0] != '3') ? MAD_LIST_HAS_M4_WORK : 0u,
        .refs = refs,
    };
}
static void issue(struct mad_queue *q, const char *ops, unsigned refs) {
    struct mad_list l = script(ops, refs), *p = &l;
    mad_ecl_run(q, 1, &p);
}
static void ordinary(struct mad_queue *q) {
    assert(mad_mtl4_open_mtl3_cb(q));
    mad_queue_flush(q);
}

/* ---- Existing G10 Regression Suites (updated for Pillar 1A) -------------- */
static void replay(const char *name, const char *ops, int at, int failures, bool reuse, bool stale) {
    begin_case();
    if (stale) { dev.bcd_fx.scaler = OLD; dev.bcd_fx.descriptor.base.output_width = 1280; }
    if (reuse) {
        /* Disable ready_only so qa.open_cb is flushed before M4 entry and replayed cleanly. */
        dev.mtl4_ready_only = 0;
        issue(&qa, "3", 0);
        assert(qa.open_cb);
    }
    spy.bad_index = at; spy.failures = failures;
    issue(&qa, ops, 1);
    int fatal = failures > 1;
    assert(!spy.stale && !spy.active && !spy.released);
    assert(!spy.failures && !!dev.device_lost == fatal);
    assert(qa.open_lists == (unsigned)!fatal && qa.open_cmds == (fatal ? 0u : (unsigned)strlen(ops)));
    assert(qa.rejected == (unsigned)fatal && qa.executed == (unsigned)(!fatal + (unsigned)reuse));
    assert(!!qa.open_cb == !fatal && !spy.m4 && spy.committed == (unsigned)reuse);
    mad_queue_flush(&qa);
    assert(spy.committed == (unsigned)((unsigned)reuse + (unsigned)!fatal));
    if (reuse) assert(spy.submitted[0] == '3');
    assert(!strcmp(spy.submitted + reuse, fatal ? "" : ops));
    assert(dev.m4life->retries == !!failures && dev.m4life->recovered == (failures == 1));
    printf("REPLAY case=%s failures=%d input=%s committed=%s rejected=%llu stale=%u retries=%d\n",
           name, failures, ops, spy.submitted, (unsigned long long)qa.rejected, spy.stale, dev.m4life->retries);
    end_case();
}
static void replay_cases(void) {
    replay("mixed", "RCBRCB", 0, 0, 0, 0);
    replay("reuse", "BCR", 0, 0, 1, 0);
    replay("fx", "RFB", 0, 0, 0, 0);
    for (int n = 1; n <= 2; n++) {
        replay("missing_cb", "RCB", -1, n, 0, 0);
        replay("missing_render", "BRC", 1, n, 0, 0);
        replay("missing_compute", "RCB", 1, n, 0, 0);
        replay("missing_blit", "CBR", 1, n, 0, 0);
        replay("missing_scaler", "RFB", -2, n, 0, 0);
        replay("stale_scaler", "RFB", -2, n, 0, 1);
        replay("first", "RCB", 0, n, 0, 0);
        replay("last", "RFB", 2, n, 0, 0);
    }
    for (int mode = 0; mode < 4; mode++) {
        begin_case();
        spy.malformed = mode == 0;
        spy.fail_alloc = mode == 1;
        spy.accept = 1;
        spy.force_abort = mode == 3;
        issue(&qa, mode == 2 ? "?" : "R", 1);
        mad_queue_flush(&qa);
        if (mode == 3) assert(!dev.device_lost && !strcmp(spy.submitted, "R"));
        else assert(dev.device_lost && !spy.n && qa.rejected == 1 && !qa.executed);
        end_case();
    }
    for (int f = 0; f < 3; f++) {
        begin_case();
        spy.multi = 1; spy.bad_index = 3; spy.failures = f;
        struct mad_list a = script("RB", 1), b = script("CB", 1), c = script("3", 0);
        struct mad_list *lists[] = { &a, &b, &c };
        mad_ecl_run(&qa, 3, lists);
        mad_queue_flush(&qa);
        if (f < 2) assert(!strcmp(spy.submitted, "RBCB3") && qa.executed == 3 && !qa.rejected);
        else assert(!spy.n && !qa.executed && qa.rejected == 3 && dev.device_lost);
        end_case();
    }
    /* Test mid-list M3->M4 resume for BOTH ready_only=0 (resumes to "4M4") and ready_only=1 (stays M3 -> "4MCB"). */
    for (int ro = 0; ro <= 1; ro++) {
        for (int accept = 0; accept < 2; accept++) {
            begin_case();
            dev.mtl4_ready_only = ro;
            spy.accept = accept;
            issue(&qa, "RBMCB", 1);
            mad_queue_flush(&qa);
            const char *expect = !accept ? "RBMCB" : (ro ? "4MCB" : "4M4");
            assert(!strcmp(spy.submitted, expect) && qa.executed == 1 && !qa.rejected);
            assert(dev.mtl4_handoffs == 1);
            if (accept && ro) assert(dev.mtl4_sw_resume_skipped_ready >= 1);
            if (!ro) assert(dev.mtl4_sw_resume_skipped_ready == 0);
            end_case();
        }
    }
    puts("PASS replay controls=3 transient=8 terminal=8 invalid_or_aborted=4 multi=3 split=4");
}
static void lifetime(unsigned b_first, int route, int oom) {
    begin_case();
    spy.fail_pages = oom;
    if (!route) issue(&qa, "RCB", 257);
    else {
        assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
        record(&g_eb.mtl4_rec, 'B');
        for (unsigned i = 1; i <= 257; i++) {
            if (i % 2) mad_es_release_ex(RESOURCE + i, 1);
            else mad_mtl4_rec_retain_def(&g_eb.mtl4_rec, RESOURCE + i);
            spy.issued++;
        }
    }
    assert(!spy.released && !spy.unres);
    for (unsigned i = 0; i < b_first; i++) ordinary(&qb);
    assert(!spy.released && !spy.unres);
    spy.no_status = spy.no_feedback = 1;
    if (route) {
        spy.accept = 1; spy.split = route >= 2; spy.force_full = route == 3;
        assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
    } else mad_queue_flush(&qa);
    UINT64 actual = qa.last_serial;
    assert(actual && dev.m4life->head->serial == actual && !spy.unres && !spy.released);
    spy.completed = actual + 1024;
    spy.no_status = 0;
    for (int k = 0; k < 4; k++) ordinary(&qb);
    assert(!spy.unres && !spy.released);
    if (!route) cb[qa.pending[0]].status = WMTCommandBufferStatusCompleted;
    spy.no_feedback = 0;
    mad_m4_collect(&dev, 0);
    assert(spy.released == 257 && spy.unres == 129 && !dev.m4life->receipts);
    if (oom) assert(dev.m4life->emergency >= 9);
    printf("RETIRE path=%d other=%u oom=%d actual=%llu before_submit=0 before_proof=0 released=%u unres=%u\n",
           route, b_first, oom, (unsigned long long)actual, spy.released, spy.unres);
    end_case();
}
static void lifetime_cases(void) {
    unsigned count = 0;
    unsigned first[] = { 0, 1, 2, 3, 4, 16, 257, 4096 };
    for (unsigned i = 0; i < sizeof first / sizeof first[0]; i++)
        for (int path = 0; path <= 3; path++)
            for (int oom = 0; oom < 2; oom++) {
                lifetime(first[i], path, oom);
                count++;
            }
    for (int m4 = 0; m4 < 2; m4++) {
        begin_case();
        spy.accept = m4;
        issue(&qa, "RB", 257);
        mad_queue_flush(&qa);
        assert(!spy.released);
        ordinary(&qb);
        assert(!spy.released);
        ordinary(&qb);
        assert(spy.released == 257 && spy.unres == 129);
        end_case();
    }
    begin_case();
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_mtl4_defer_free(&dev, RESOURCE + (++spy.issued), 1);
    for (int k = 0; k < 16; k++) ordinary(&qb);
    assert(!spy.released);
    assert(!mad_m4_publish(&qb, &qa.m4_open_batch, qa.open_cb, 100));
    assert(!mad_m4_publish(&qa, &qa.m4_open_batch, qa.open_cb + 1, 100));
    assert(!mad_m4_publish(&qa, &qa.m4_open_batch, qa.open_cb, 0));
    mad_queue_flush(&qa);
    ordinary(&qb);
    assert(!spy.released);
    ordinary(&qb);
    assert(spy.released == 1);
    end_case();
    begin_case();
    spy.accept = 1; spy.no_feedback = 1; spy.use_ring = 1;
    for (int i = 0; i < MAD_M4_MAX_FEEDBACK + 5; i++) {
        issue(&qa, "R", 1);
        mad_queue_flush(&qa);
    }
    assert(spy.m4 == MAD_M4_MAX_FEEDBACK && spy.committed == 5 && !spy.released);
    assert(dev.mtl4_precheck_rej_fb_cap == 5);
    spy.no_feedback = 0;
    for (int i = 0; i < 4; i++) mad_m4_collect(&dev, 0);
    assert(!dev.m4life->receipts && spy.released == spy.issued - 2);
    end_case();
    for (int m4 = 0; m4 < 2; m4++) {
        begin_case();
        spy.accept = m4; spy.no_feedback = spy.no_status = 1;
        issue(&qa, "R", 257);
        mad_queue_flush(&qa);
        assert(!mad_m4_drain(&dev, 3) && dev.device_lost && !spy.released && spy.clock_ms == 3);
        if (!m4) cb[qa.pending[0]].status = WMTCommandBufferStatusError;
        spy.feedback_error = qa.last_serial; spy.no_feedback = 0;
        end_case();
    }
    printf("PASS lifetime matrix=%u grace=2 cross_owner=3 missing_receipt=1 teardown=2\n", count);
}
static void guard_cases(void) {
    /* Pre-existing open M3 CB: Pillar 1A precheck skips op 61 completely (0 wasted prepares). */
    for (int path = 0; path < 3; path++) {
        begin_case();
        spy.accept = 1; spy.split = path != 0; spy.force_full = path == 2;
        assert(mad_mtl4_open_mtl3_cb(&qb));
        UINT64 serial = dev.gpu_serial;
        issue(&qa, "B", 1);
        assert(qa.open_cb && !spy.m4 && dev.mtl4_m3_open == 2 && (UINT64)dev.gpu_serial == serial);
        assert(spy.tokens == 0 && spy.cancel == 0 && dev.mtl4_wasted_prepare == 0);
        assert(dev.mtl4_precheck_rej_m3_open >= 1);
        mad_queue_flush(&qa); mad_queue_flush(&qb);
        issue(&qa, "B", 1);
        assert(!qa.open_cb && spy.m4 == 1 && !dev.mtl4_m3_open);
        mad_mtl4_sync_publish_mtl3_atomic(&dev, 7);
        mad_mtl4_sync_publish_mtl3_locked(&dev, 6);
        assert(dev.mtl3_waited_mtl4 == 7);
        end_case();
    }
    /* Concurrent M3 open DURING op 61 prepare: lock re-check cancels outside fence_lock. */
    begin_case();
    spy.split = spy.interleave = spy.accept = 1;
    issue(&qa, "B", 1);
    assert(qa.open_cb && !spy.m4 && spy.cancel == 1 && spy.tokens == 1 && dev.gpu_serial == 100);
    assert(dev.mtl4_lock_rej_m3_open == 1 && dev.mtl4_wasted_prepare == 1 && dev.mtl4_prepare_cancel == 1);
    dev.mtl4_m3_open--;
    mad_queue_flush(&qa);
    end_case();
    /* Rejected commit where cancel succeeds -> safe M3 replay. */
    begin_case();
    spy.split = spy.fail_commit = spy.accept = 1;
    issue(&qa, "CB", 1); mad_queue_flush(&qa);
    assert(spy.cancel == 1 && !spy.m4 && !strcmp(spy.submitted, "CB") && dev.mtl4_wasted_prepare == 1);
    end_case();
    puts("PASS guard paths=3 during_prepare=1 rejected_commit=1");
}

/* ---- Suite A Group 1: op 58 Partial Submit ----------------------------- */
static void partial_op58_cases(void) {
    /* 1a: Direct mad_m4_finish with partial op 58 submit. */
    begin_case();
    spy.accept = 1; spy.partial = 1;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    record(&g_eb.mtl4_rec, 'B');
    for (unsigned i = 1; i <= 4; i++) {
        mad_es_release_ex(RESOURCE + (++spy.issued), i % 2);
    }
    int res = mad_m4_finish(&qa, &g_eb.mtl4_rec);
    assert(res == MAD_M4_FAILED);
    assert(dev.device_lost == 1 && mad_m4_stopped(&dev));
    assert(device_GetDeviceRemovedReason(&dev) == DXGI_ERROR_DEVICE_REMOVED);
    assert(dev.mtl4_fatal_stops == 1);
    assert(!g_eb.mtl4_rec.batch && !g_eb.mtl4_rec.recording && !g_eb.mtl4_rec.nseg);
    assert(spy.committed == 0 && spy.n == 0);      /* ZERO M3 replay! */
    assert(spy.released == 0 && spy.unres == 0);   /* ZERO premature free! */
    assert(dev.m4life->active != NULL);            /* quarantined batch stays on l->active */
    end_quarantined_case();

    /* 1b: End-to-end mad_ecl_run (single + multi-list) + post-stop re-entrancy rejection. */
    for (int multi = 0; multi <= 1; multi++) {
        begin_case();
        spy.accept = 1; spy.partial = 1; spy.multi = multi;
        struct mad_list a = script("RB", 2), b = script("CB", 2);
        struct mad_list *lists[] = { &a, &b };
        mad_ecl_run(&qa, multi ? 2u : 1u, lists);
        assert(dev.device_lost == 1 && mad_m4_stopped(&dev));
        assert(qa.executed == 0 && qa.rejected == (unsigned)(multi ? 2 : 1));
        assert(spy.committed == 0 && spy.n == 0 && spy.released == 0);
        /* Re-entrancy: further ECL, flush, and Signal must be rejected with 0 GPU work. */
        struct mad_fence f = { 0, 0 };
        unsigned prev_op58 = spy.op58_calls;
        mad_ecl_run(&qa, 1, lists);
        assert(qa.rejected == (unsigned)(multi ? 3 : 2) && spy.op58_calls == prev_op58);
        assert(mad_signal_run(&qa, &f, 1) == DXGI_ERROR_DEVICE_REMOVED);
        assert(f.value == 0 && spy.fence_signals == 0 && spy.committed == 0);
        mad_queue_flush(&qa);
        assert(spy.committed == 0);
        end_quarantined_case();
    }
    puts("PASS suiteA_partial_op58 direct=1 ecl_single=1 ecl_multi=1 reentry=2");
}

/* ---- Suite A Group 2: op 62 Commit & Cancel Matrix --------------------- */
static void op62_cancel_matrix_cases(void) {
    /* 2a: op 62 commit fails + cancel fails (no PRECOMMIT flag) -> ambiguous commit -> mad_m4_stop, 0 replay, quarantine. */
    begin_case();
    spy.accept = 1; spy.split = 1; spy.fail_commit = 1; spy.fail_cancel = 1;
    issue(&qa, "CB", 2);
    assert(dev.device_lost == 1 && mad_m4_stopped(&dev));
    assert(device_GetDeviceRemovedReason(&dev) == DXGI_ERROR_DEVICE_REMOVED);
    assert(spy.cancel == 1 && spy.committed == 0 && spy.n == 0 && spy.released == 0);
    assert(qa.executed == 0 && qa.rejected == 1);
    end_quarantined_case();

    /* 2b: op 62 commit fails + cancel succeeds -> safe M3 replay, no device removal. */
    begin_case();
    spy.accept = 1; spy.split = 1; spy.fail_commit = 1; spy.fail_cancel = 0;
    issue(&qa, "CB", 2);
    mad_queue_flush(&qa);
    assert(!dev.device_lost && !mad_m4_stopped(&dev));
    assert(device_GetDeviceRemovedReason(&dev) == S_OK);
    assert(spy.cancel == 1 && !strcmp(spy.submitted, "CB") && qa.executed == 1 && !qa.rejected);
    end_case();

    /* 2c1: op 62 commit fails WITH REJECTED_PRECOMMIT & transient (op63 fq.faulted==0) ->
     * no cancel needed, M3 replay succeeds, mtl4_faulted stays 0, next M4 batch STILL succeeds! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_COMMIT_PRECOMMIT_FLAG;
    spy.accept = 1; spy.split = 1; spy.fail_commit = 1; spy.fail_cancel = 1;
    spy.commit_precommit_reject = 1; spy.fb_faulted = 0;
    issue(&qa, "CB", 2);
    mad_queue_flush(&qa);
    assert(!dev.mtl4_faulted && !dev.device_lost && !mad_m4_stopped(&dev));
    assert(device_GetDeviceRemovedReason(&dev) == S_OK);
    assert(spy.cancel == 0 && spy.host_consumed == 1 && !strcmp(spy.submitted, "CB") && qa.executed == 1 && !qa.rejected);
    /* Verify Metal 4 remains usable on the next submission after a transient pre-commit reject. */
    spy.fail_commit = 0; spy.commit_precommit_reject = 0;
    issue(&qa, "RB", 1);
    assert(spy.m4 == 1 && !dev.mtl4_faulted);
    end_case();

    /* 2c2: op 62 commit fails WITH REJECTED_PRECOMMIT & faulted (op63 fq.faulted==1) ->
     * no cancel needed, op63 trips mtl4_faulted=1, !device_lost, M3 replay succeeds! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_COMMIT_PRECOMMIT_FLAG;
    spy.accept = 1; spy.split = 1; spy.fail_commit = 1; spy.fail_cancel = 1;
    spy.commit_precommit_reject = 1; spy.fb_faulted = 1;
    issue(&qa, "CB", 2);
    mad_queue_flush(&qa);
    assert(dev.mtl4_faulted == 1 && !dev.device_lost && !mad_m4_stopped(&dev));
    assert(device_GetDeviceRemovedReason(&dev) == S_OK);
    assert(spy.cancel == 0 && spy.host_consumed == 1 && !strcmp(spy.submitted, "CB") && qa.executed == 1 && !qa.rejected);
    end_case();

    /* 2d: Ready-cancel fails after concurrent M3 open during op 61 -> pre-commit, so mtl4_faulted=1, M3 replay succeeds! */
    begin_case();
    spy.accept = 1; spy.split = 1; spy.interleave = 1; spy.fail_cancel = 1;
    issue(&qa, "RB", 2);
    dev.mtl4_m3_open--;
    mad_queue_flush(&qa);
    assert(dev.mtl4_faulted == 1 && !dev.device_lost && !mad_m4_stopped(&dev));
    assert(spy.cancel == 1 && !strcmp(spy.submitted, "RB") && qa.executed == 1 && !qa.rejected);
    end_case();
    puts("PASS suiteA_op62_matrix ambiguous_stop=1 cancel_ok=1 precommit_transient=1 precommit_faulted=1 ready_cancel_fail=1");
}

/* ---- Suite A Group 3: Publish Failure After Real Commit ---------------- */
static void publish_fail_cases(void) {
    /* 3a & 3b: M4 publish fail after op 58 (split=0) and op 62 (split=1) commit. */
    for (int split = 0; split <= 1; split++) {
        begin_case();
        spy.accept = 1; spy.split = split; spy.fail_publish_m4 = 1;
        issue(&qa, "RB", 3);
        assert(dev.device_lost == 1 && mad_m4_stopped(&dev));
        assert(spy.m4 == 1 && spy.committed == 0);   /* M4 committed, ZERO M3 replay! */
        assert(spy.released == 0 && spy.unres == 0); /* ZERO early free! */
        assert(dev.m4life->active != NULL);          /* quarantined! */
        end_quarantined_case();
    }
    /* 3c: M3 publish fail inside mad_queue_flush -> extra CB ref released OUTSIDE fence_lock, stop inside fence_lock, Signal refused. */
    begin_case();
    spy.fail_publish_m3 = 1;
    issue(&qa, "3", 0);
    assert(qa.open_cb && qa.m4_open_batch);
    {
        unsigned id = ++spy.issued;
        assert(mad_m4_pin(qa.m4_open_batch, RESOURCE + id, id % 2));
    }
    mad_queue_flush(&qa);
    assert(dev.device_lost == 1 && mad_m4_stopped(&dev));
    assert(qa.m4_open_batch == NULL && qa.open_cb == 0);
    assert(spy.m3_extra_rel_under_lock == 0);        /* extra CB ref released AFTER LeaveCriticalSection(&fence_lock)! */
    assert(spy.committed == 1 && spy.released == 0);
    struct mad_fence f = { 0, 0 };
    assert(mad_signal_run(&qa, &f, 5) == DXGI_ERROR_DEVICE_REMOVED);
    assert(f.value == 0 && spy.fence_signals == 0);
    /* Wait for quarantined CB release check before tearing down harness. */
    end_quarantined_case();
    puts("PASS suiteA_publish_fail m4_op58=1 m4_op62=1 m3_flush=1");
}

/* ---- Suite A Group 4: 256 Ring, 128 Cap, 1024 Pending, Reserve OOM ----- */
static void ring_cap_and_exhaustion_cases(void) {
    /* 4a: 128 uncollected M4 receipts fit cleanly in 256-entry ring with late feedback recovery. */
    begin_case();
    spy.accept = 1; spy.no_feedback = 1; spy.use_ring = 1;
    for (int i = 0; i < MAD_M4_MAX_FEEDBACK + 3; i++) {
        issue(&qa, "R", 1);
        mad_queue_flush(&qa);
    }
    assert(spy.m4 == MAD_M4_MAX_FEEDBACK && spy.committed == 3);
    assert(dev.m4life->receipts == MAD_M4_MAX_FEEDBACK);
    spy.no_feedback = 0;
    for (int i = 0; i < 4; i++) mad_m4_collect(&dev, 0);
    assert(dev.m4life->receipts == 0 && !dev.device_lost);
    end_case();

    /* 4b: End-to-end negative control — bypassing the 128 cap and publishing >256 uncollected M4 batches
     * into dev.m4life evicts the oldest serials from the 256-entry ring, so mad_m4_collect cannot confirm
     * the head batch and mad_m4_drain fails & quarantines the device! */
    begin_case();
    spy.use_ring = 1;
    UINT64 first_evicted = 0;
    for (unsigned i = 0; i < MOCK_FB_RING + 4u; i++) {
        struct mad_m4_batch *b = mad_m4_begin(&qa);
        assert(b);
        unsigned id = ++spy.issued;
        assert(mad_m4_pin(b, RESOURCE + id, id % 2));
        UINT64 s = (UINT64)InterlockedIncrement64(&dev.gpu_serial);
        if (i == 0) first_evicted = s;
        fb_ring_push(s, 0);
        assert(mad_m4_publish(&qa, &b, 0, s));
    }
    assert(dev.m4life->receipts == (LONG)(MOCK_FB_RING + 4u));
    assert(!fb_ring_find(first_evicted, NULL));
    assert(dev.m4life->head && dev.m4life->head->serial == first_evicted);
    mad_m4_collect(&dev, 0);
    /* Evicted oldest serial permanently blocks FIFO confirmation -> 0 released, drain returns 0! */
    assert(dev.m4life->head && dev.m4life->head->serial == first_evicted);
    assert(spy.released == 0 && !mad_m4_drain(&dev, 3) && dev.device_lost == 1);
    end_quarantined_case();

    /* 4c1: MAD_M4_MAX_PENDING (1024) COMPLETED batches -> collect-before-stop recovers cleanly! */
    begin_case();
    for (unsigned i = 0; i < MAD_M4_MAX_PENDING; i++) {
        assert(mad_mtl4_open_mtl3_cb(&qa));
        /* Bypass auto-collect inside mad_queue_flush by publishing directly as completed CBs. */
        obj_handle_t h = qa.open_cb;
        EnterCriticalSection(&dev.fence_lock);
        UINT64 s = (UINT64)InterlockedIncrement64(&dev.gpu_serial);
        MTLCommandBuffer_encodeSignalEvent(h, dev.gpu_event, s);
        MTLCommandBuffer_commit(h);
        NSObject_retain(h);
        assert(mad_m4_publish(&qa, &qa.m4_open_batch, h, s));
        mad_mtl4_sync_close_mtl3(&dev);
        LeaveCriticalSection(&dev.fence_lock);
        NSObject_release(h);
        qa.open_cb = 0;
    }
    assert(dev.m4life->posted - dev.m4life->done == MAD_M4_MAX_PENDING);
    /* Next mad_m4_begin MUST collect completed batches instead of falsely stopping device! */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    assert(!mad_m4_stopped(&dev) && !dev.device_lost);
    mad_queue_flush(&qa);
    end_case();

    /* 4c2: MAD_M4_MAX_PENDING (1024) UNCONFIRMED batches -> 1025th stops device cleanly, late confirm drains. */
    begin_case();
    spy.no_status = 1;
    obj_handle_t held[MAD_M4_MAX_PENDING];
    for (unsigned i = 0; i < MAD_M4_MAX_PENDING; i++) {
        assert(mad_mtl4_open_mtl3_cb(&qa));
        obj_handle_t h = qa.open_cb;
        held[i] = h;
        EnterCriticalSection(&dev.fence_lock);
        UINT64 s = (UINT64)InterlockedIncrement64(&dev.gpu_serial);
        MTLCommandBuffer_encodeSignalEvent(h, dev.gpu_event, s);
        MTLCommandBuffer_commit(h);
        NSObject_retain(h);
        assert(mad_m4_publish(&qa, &qa.m4_open_batch, h, s));
        mad_mtl4_sync_close_mtl3(&dev);
        LeaveCriticalSection(&dev.fence_lock);
        qa.open_cb = 0;
    }
    assert(dev.m4life->posted - dev.m4life->done == MAD_M4_MAX_PENDING);
    assert(mad_m4_begin(&qa) == NULL);
    assert(mad_m4_stopped(&dev) && dev.device_lost == 1);
    /* Complete all 1024 CBs late -> mad_m4_drain (shutdown loop 2048) drains all 1024 in one call! */
    for (unsigned i = 0; i < MAD_M4_MAX_PENDING; i++) {
        cb[held[i]].status = WMTCommandBufferStatusCompleted;
        NSObject_release(held[i]);
    }
    end_case();

    /* 4d: Reserve-page exhaustion (32 reserve pages * 32 refs = 1024 succeed; 1025th stops cleanly). */
    begin_case();
    spy.fail_pages = 1; spy.accept = 1;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    for (unsigned i = 0; i < MAD_M4_RESERVE * MAD_M4_PAGE_REFS; i++) {
        unsigned id = ++spy.issued;
        mad_es_release_ex(RESOURCE + id, id % 2);
    }
    assert(!g_eb.mtl4_rec.incomplete && !dev.device_lost && dev.m4life->emergency == MAD_M4_RESERVE);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
    end_case();

    begin_case();
    spy.fail_pages = 1; spy.accept = 1;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    for (unsigned i = 0; i < MAD_M4_RESERVE * MAD_M4_PAGE_REFS; i++) {
        unsigned id = ++spy.issued;
        mad_es_release_ex(RESOURCE + id, id % 2);
    }
    /* 1025th pin exhausts all 32 reserve pages -> mad_m4_stop, incomplete=1, 0 early free, 0 replay. */
    unsigned extra_id = ++spy.issued;
    mad_es_release_ex(RESOURCE + extra_id, extra_id % 2);
    assert(dev.device_lost == 1 && mad_m4_stopped(&dev) && g_eb.mtl4_rec.incomplete);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_FAILED);
    assert(spy.m4 == 0 && spy.committed == 0 && spy.released == 0);
    /* Wait: extra_id was quarantined (never pinned) so spy.issued - 1 were abandoned to l->old. */
    spy.issued--;
    end_case();
    puts("PASS suiteA_caps ring_128=1 ring_neg_evict=1 max_pending_recover=1 max_pending_stop=1 reserve_1024=1 reserve_1025=1");
}

/* ---- Suite A Group 5: mad_m4_stop Propagation & Re-entrancy ------------ */
static void stop_propagation_and_reentrancy_cases(void) {
    /* 5a: Open M3 CB abandoned without commit when device stops before mad_queue_flush. */
    begin_case();
    assert(mad_mtl4_open_mtl3_cb(&qb));
    assert(qb.open_cb && qb.m4_open_batch && dev.mtl4_m3_open == 1);
    mad_m4_stop(&dev, "synthetic stop");
    assert(device_GetDeviceRemovedReason(&dev) == DXGI_ERROR_DEVICE_REMOVED);
    mad_queue_flush(&qb);
    assert(spy.committed == 0 && qb.open_cb == 0 && qb.m4_open_batch == NULL && dev.mtl4_m3_open == 0);
    /* Signal refused after stop. */
    struct mad_fence f = { 0, 0 };
    assert(mad_signal_run(&qb, &f, 10) == DXGI_ERROR_DEVICE_REMOVED);
    assert(f.value == 0 && spy.fence_signals == 0 && spy.fence_async_calls == 0);
    end_case();

    /* 5b: Signal calls mad_queue_flush which hits mismatched batch -> stops -> Signal returns DEVICE_REMOVED! */
    begin_case();
    assert(mad_mtl4_open_mtl3_cb(&qa));
    qa.m4_open_batch->owner = &qb; /* corrupt owner to trigger mismatched batch stop inside mad_queue_flush */
    struct mad_fence f2 = { 0, 0 };
    assert(mad_signal_run(&qa, &f2, 20) == DXGI_ERROR_DEVICE_REMOVED);
    assert(mad_m4_stopped(&dev) && qa.open_cb == 0 && dev.mtl4_m3_open == 0);
    assert(spy.committed == 0 && f2.value == 0 && spy.fence_signals == 0);
    /* Reclaim the corrupted batch left on l->active via quarantined teardown. */
    end_quarantined_case();
    puts("PASS suiteA_stop_prop flush_abandon=1 signal_refuse=1 mismatch_flush_signal=1");
}

/* ---- Suite A Group 6: Temporal Scaler History Transitions -------------- */
static void temporal_scaler_transition_cases(void) {
    struct mad_resource col = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource dep = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource mot = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource out = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 640, .height = 360 };
    struct bcd_fx_frame f_a = {
        .color = &col, .depth = &dep, .motion = &mot, .output = &out,
        .out_w = 640, .out_h = 360, .flags = 0, .history = 1u,
    };
    struct bcd_fx_frame f_b = f_a;
    f_b.out_w = 1280; f_b.out_h = 720;

    begin_case();
    spy.expect_scaler_width = 0; /* allow both 640 and 1280 */
    spy.active_fx_frame = &f_a;
    spy.accept = 1;
    /* Frame 0: M4 first frame -> reset=1; commits -> has_frame=1, last_path=2. */
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 1 && spy.fx_path_log[0] == '4' && spy.fx_reset_log[0] == 1);
    assert(dev.bcd_fx.has_frame == 1 && dev.mtl4_fx_last_path == 2 && dev.mtl4_fx_has_key == 1);

    /* Frame 1: M4 consecutive same res/history -> reset=0! */
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 2 && spy.fx_path_log[1] == '4' && spy.fx_reset_log[1] == 0);

    /* Frame 2: M4->M3 fallback replay (accept=0) -> reset=1, last_path=1! */
    spy.accept = 0;
    issue(&qa, "X", 0);
    mad_queue_flush(&qa);
    assert(spy.fx_log_n == 3 && spy.fx_path_log[2] == 'R' && spy.fx_reset_log[2] == 1);
    assert(dev.bcd_fx.has_frame == 1 && dev.mtl4_fx_last_path == 1 && dev.bcd_fx.scaler == NEW);

    /* Frame 3: M3->M4 resume (accept=1) -> reset=1, last_path=2! */
    spy.accept = 1;
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 4 && spy.fx_path_log[3] == '4' && spy.fx_reset_log[3] == 1);
    assert(dev.mtl4_fx_last_path == 2);

    /* Frame 4: Direct M3 deck_exec_bcd_fx after M4 -> forces has_frame=0 -> reset=1, last_path=1! */
    {
        struct mad_list l = script("3", 0);
        struct mad_cmd cmd = { .kind = MC_BCD_FX, .u.fx = &f_a };
        struct mad_exec e;
        memset(&e, 0, sizeof e);
        assert(mad_mtl4_open_mtl3_cb(&qa));
        e.q = &qa; e.l = &l; e.cb = qa.open_cb;
        deck_exec_bcd_fx(&e, &cmd);
        mad_queue_flush(&qa);
        assert(spy.fx_log_n == 5 && spy.fx_path_log[4] == '3' && spy.fx_reset_log[4] == 1);
        assert(dev.mtl4_fx_last_path == 1 && dev.bcd_fx.has_frame == 1);
    }

    /* Frame 5 & 6: Resolution change A -> B -> A on M4 -> both set reset=1! */
    spy.active_fx_frame = &f_b;
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 6 && spy.fx_path_log[5] == '4' && spy.fx_reset_log[5] == 1);
    /* Replay res B on M3 -> replaces NEW (640) with NEW2 (1280), old NEW retired via mad_m4_old (NOT freed yet!). */
    spy.accept = 0;
    unsigned prev_new_rel = spy.scaler_new_released;
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 7 && spy.fx_path_log[6] == 'R' && spy.fx_reset_log[6] == 1);
    assert(dev.bcd_fx.scaler == NEW2 && spy.scaler_new_released == prev_new_rel);
    mad_queue_flush(&qa);
    ordinary(&qb); ordinary(&qb);
    assert(spy.scaler_new_released == prev_new_rel + 1); /* old NEW released only after 2-batch grace! */
    /* Back to res A on M4 -> reset=1! */
    spy.accept = 1; spy.active_fx_frame = &f_a;
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 8 && spy.fx_path_log[7] == '4' && spy.fx_reset_log[7] == 1);
    end_case();

    /* Frame 0 OOM/abort on fresh device MUST NOT poison bcd_fx.has_frame! */
    begin_case();
    spy.expect_scaler_width = 0;
    spy.active_fx_frame = &f_a;
    spy.accept = 1; spy.fail_alloc = 0;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    {
        struct mad_list l = script("X", 0);
        struct mad_cmd cmd = { .kind = MC_BCD_FX, .u.fx = &f_a };
        struct mad_exec e;
        memset(&e, 0, sizeof e);
        e.q = &qa; e.l = &l; e.cb = MAD_MTL4_VCB_HANDLE;
        assert(deck_exec_bcd_fx_mtl4(&e, &cmd) == 1);
        /* Recording has NOT been submitted yet: bcd_fx.has_frame MUST still be 0! */
        assert(dev.bcd_fx.has_frame == 0 && dev.mtl4_fx_last_path == 0);
        /* Now simulate recording failure (malformed/incomplete -> finish fails). */
        g_eb.mtl4_rec.incomplete = 1;
        assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_FAILED);
        assert(dev.bcd_fx.has_frame == 0 && dev.mtl4_fx_last_path == 0);
    }
    end_case();

    /* Follow-up fresh run after aborted attempt 0: reset MUST still be 1! */
    begin_case();
    spy.expect_scaler_width = 0;
    spy.active_fx_frame = &f_a;
    spy.accept = 1;
    issue(&qa, "X", 0);
    assert(spy.fx_log_n == 1 && spy.fx_path_log[0] == '4' && spy.fx_reset_log[0] == 1);
    end_case();
    puts("PASS suiteA_temporal_fx transitions=8 old_scaler_grace=1 no_oom_poison=1");
}

/* ---- Suite A Group 7: Benchmark Split-Batch Errors --------------------- */
static void benchmark_split_error_cases(void) {
    struct mad_vis_batch vis = { .active = 0, .has_timestamp = 1 };
    struct mad_pso bench_pso = { .vs_name = "MainBenchmarkVS", .is_compute = 0 };

    /* 7a: M3 ideck_benchmark_boundary post-split flush triggers mad_m4_stop -> returns 0, no draw with cb==0! */
    begin_case();
    qa.vis = &vis;
    spy.fail_publish_m3 = 1;
    struct mad_list l3 = script("3D", 0);
    l3.pso = &bench_pso;
    struct mad_list *p3 = &l3;
    mad_ecl_run(&qa, 1, &p3);
    assert(mad_m4_stopped(&dev) && qa.open_cb == 0 && spy.bench_draw_bad_cb == 0 && spy.draws_ok == 0);
    assert(qa.rejected == 1 && qa.executed == 0);
    end_quarantined_case();

    /* 7b: M4 benchmark split — prefix succeeds, rings parked, post-split succeeds cleanly. */
    begin_case();
    qa.vis = &vis;
    spy.accept = 1; spy.multi = 1;
    struct mad_list a = script("R", 1), b = script("RD", 1);
    a.pso = b.pso = &bench_pso;
    b.nrings = 1; b.detached = 1;
    struct mad_list *lists[] = { &a, &b };
    mad_ecl_run(&qa, 2, lists);
    assert(!mad_m4_stopped(&dev) && spy.m4 == 2 && spy.rings_parked == 1 && spy.draws_ok == 1);
    assert(qa.executed == 2 && qa.rejected == 0);
    end_case();

    /* 7c: M4 benchmark split — prefix fails with partial op 58 -> stops, 0 draws, 0 replay, 0 early free! */
    begin_case();
    qa.vis = &vis;
    spy.accept = 1; spy.multi = 1; spy.partial = 1;
    struct mad_list a2 = script("R", 1), b2 = script("RD", 1);
    a2.pso = b2.pso = &bench_pso;
    struct mad_list *lists2[] = { &a2, &b2 };
    mad_ecl_run(&qa, 2, lists2);
    assert(mad_m4_stopped(&dev) && spy.committed == 0 && spy.draws_ok == 0 && spy.released == 0);
    assert(qa.executed == 0 && qa.rejected == 2);
    end_quarantined_case();

    /* 7d: M4 benchmark split — prefix (list a3) commits cleanly, post-split fails with partial op 58 ->
     * committed_lists credits list a3 (executed==1, rejected==1), 0 replay of prefix, 0 early free! */
    begin_case();
    qa.vis = &vis;
    spy.accept = 1; spy.multi = 1;
    struct mad_list a3 = script("R", 1), b3 = script("RD", 1);
    a3.pso = b3.pso = &bench_pso;
    /* Set partial after 1st M4 commit via bench_fail_second? Even simpler: fail after split via mad_m4_stop
     * or test partial on second op58 by setting spy.partial_after = 1! */
    struct mad_list *lists3[] = { &a3, &b3 };
    spy.partial = 2; /* 2 = succeed 1st op58, then partial-fail 2nd op58! */
    mad_ecl_run(&qa, 2, lists3);
    assert(mad_m4_stopped(&dev) && spy.m4 == 1 && spy.committed == 0 && spy.draws_ok == 1 && spy.released == 0);
    assert(qa.executed == 1 && qa.rejected == 1);
    end_quarantined_case();
    puts("PASS suiteA_bench_split m3_stop=1 m4_ok_ring_park=1 m4_pre_partial=1 m4_post_partial_credit=1");
}

/* ---- Suite A Group 8: Pillar 1A Waste Elimination & Telemetry ---------- */
static void pillar1a_waste_and_telemetry_cases(void) {
    /* 8a: Lookahead separation — 3 eligible lists -> exactly 3 candidates (not inflated by lookahead). */
    begin_case();
    spy.accept = 1; spy.multi = 1;
    struct mad_list a = script("R", 0), b = script("C", 0), c = script("B", 0);
    struct mad_list *lists[] = { &a, &b, &c };
    mad_ecl_run(&qa, 3, lists);
    assert(dev.mtl4_candidates == 3);
    /* Explicitly invoke lookahead (is_lookahead=1) and assert candidates stays 3! */
    assert(mad_mtl4_list_eligible_ex(&qa, &a, 1) == 1);
    assert(dev.mtl4_candidates == 3);
    end_case();

    /* 8b: Precheck rejections before op 61 (faulted, fb_cap, m3_open, m3_inflight). */
    begin_case();
    spy.accept = 1; spy.split = 1;
    /* Faulted */
    dev.mtl4_faulted = 1;
    issue(&qa, "R", 0);
    assert(dev.mtl4_precheck_rej_faulted == 1 && spy.op61_calls == 0 && dev.mtl4_wasted_prepare == 0);
    mad_queue_flush(&qa);
    dev.mtl4_faulted = 0;
    /* M3 in-flight serial ahead of GPU completed */
    dev.mtl3_last_serial = (LONG64)(spy.completed + 5);
    issue(&qa, "R", 0);
    assert(dev.mtl4_precheck_rej_m3_inflight == 1 && spy.op61_calls == 0 && dev.mtl4_wasted_prepare == 0);
    mad_queue_flush(&qa);
    /* Past failed M3 serial already waited past (mtl4_waited_mtl3 >= mtl3_last_serial) MUST NOT block M4! */
    dev.gpu_serial_failed = dev.mtl3_last_serial;
    dev.mtl4_waited_mtl3 = dev.mtl3_last_serial;
    struct mad_list ok_l = script("R", 0);
    assert(mad_mtl4_list_eligible_ex(&qa, &ok_l, 1) == 1);
    end_case();

    /* 8c: Op 58 retry elided when op 61 returns non-zero out_fallback_reason, vs retried when reason == 0. */
    begin_case();
    spy.accept = 1; spy.split = 1; spy.prep_fb_reason = 5u;
    issue(&qa, "R", 0);
    mad_queue_flush(&qa);
    assert(dev.mtl4_prepare_fail == 1 && dev.mtl4_op58_retry_elided == 1 && dev.mtl4_op58_retry == 0);
    assert(spy.op58_calls == 0 && !strcmp(spy.submitted, "R"));
    end_case();

    begin_case();
    spy.accept = 1; spy.split = 1; spy.force_full = 1; spy.prep_fb_reason = 0u;
    issue(&qa, "R", 0);
    mad_queue_flush(&qa);
    assert(dev.mtl4_prepare_fail == 1 && dev.mtl4_op58_retry == 1 && dev.mtl4_op58_retry_elided == 0);
    assert(spy.op58_calls == 1 && spy.m4 == 1);
    end_case();
    puts("PASS suiteA_pillar1a lookahead_sep=1 precheck_rej=2 op58_elide=1 op58_retry=1");
}

/* ---- M1-C: PEGA NC-1..NC-8 & Cost-Model Gate --------------------------- */
static void pega_nc_cases(void) {
    /* NC-1: Gated open encodes wait outside fence_lock; interleaved M4 triggers op 62 SIGNAL_ONLY. */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    dev.mtl4_pega_min_score = 0;
    spy.accept = 1; spy.split = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    assert(dev.mtl4_m3_gated_open == 1 && dev.mtl4_m3_open == 0 && qa.open_cb_gate_val == 1);
    assert(qa.m4_gate_event >= GATE_EV_BASE && spy.gate_waits_encoded == 1);
    /* Interleaved M4 on qb succeeds while qa holds gated M3 CB open! */
    issue(&qb, "RB", 1);
    assert(spy.m4 == 1 && dev.mtl4_last_serial == 101);
    mad_queue_flush(&qa);
    assert(spy.gate_sig_only_calls == 1 && dev.mtl4_pega_gpu_signals == 1 && dev.mtl4_pega_cpu_signals == 0);
    assert(dev.mtl4_m3_gated_open == 0 && qa.open_cb_gate_val == 0 && spy.gate_cpu_overtakes == 0);
    assert(dev.mtl3_waited_mtl4 == 101);
    end_case();

    /* NC-2: m4_gate_gpu_pending CPU-overtake guard + negative control! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 1; spy.hold_gate_gpu = 1;
    /* CB1: interleaved M4 -> GPU SIGNAL_ONLY(ev, 1), held pending on GPU (gate_val==0, gpu_queued==1). */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    issue(&qb, "R", 0);
    mad_queue_flush(&qa);
    assert(qa.m4_gate_gpu_pending == 1 && spy.gate_val[0] == 0 && spy.gate_gpu_queued[0] == 1);
    assert(dev.mtl4_pega_gpu_signals == 1 && spy.gate_cpu_overtakes == 0);
    /* CB2: ZERO new M4 batches! Guard MUST still force GPU SIGNAL_ONLY(ev, 2) to prevent CPU overtake! */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_queue_flush(&qa);
    assert(qa.m4_gate_gpu_pending == 2 && dev.mtl4_pega_gpu_signals == 2 && dev.mtl4_pega_cpu_signals == 0);
    assert(spy.gate_cpu_overtakes == 0);
    /* GPU completes both gate signals -> CB3 with 0 new M4 now safely takes CPU fast path! */
    spy.gate_val[0] = 2;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_queue_flush(&qa);
    assert(dev.mtl4_pega_cpu_signals == 1 && spy.gate_val[0] == 3 && spy.gate_cpu_overtakes == 0);
    /* Negative control: disabling m4_gate_gpu_pending while GPU signal is pending triggers CPU overtake! */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    issue(&qb, "R", 0);
    mad_queue_flush(&qa);
    assert(qa.m4_gate_gpu_pending == 4 && spy.gate_gpu_queued[0] == 4 && spy.gate_val[0] == 3);
    qa.m4_gate_gpu_pending = 0; /* deliberately break guard */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_queue_flush(&qa);
    assert(spy.gate_cpu_overtakes == 1); /* negative control PROVEN! */
    end_case();

    /* NC-3: Unprotected CB (Present/LSFG -> mtl4_m3_open > 0) still blocks M4 even with PEGA ON. */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 1; spy.split = 1;
    obj_handle_t pres_cb = MTLCommandQueue_commandBuffer(dev.mtl_queue);
    NSObject_retain(pres_cb);
    (void)mad_mtl4_sync_open_mtl3(&dev, pres_cb);
    assert(dev.mtl4_m3_open == 1 && dev.mtl4_m3_gated_open == 0);
    issue(&qb, "RB", 0);
    assert(spy.m4 == 0 && dev.mtl4_precheck_rej_m3_open >= 1 && spy.op61_calls == 0);
    mad_queue_flush(&qb);
    mad_mtl4_sync_close_mtl3(&dev);
    NSObject_release(pres_cb);
    issue(&qb, "RB", 0);
    assert(spy.m4 == 1);
    end_case();

    /* NC-4: Zero-M4 gated open + flush takes CPU fast path (0 op 62 calls). */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    mad_queue_flush(&qa);
    assert(spy.gate_sig_only_calls == 0 && dev.mtl4_pega_gpu_signals == 0 && dev.mtl4_pega_cpu_signals == 1);
    assert(spy.gate_val[0] == 1 && dev.mtl4_m3_gated_open == 0);
    end_case();

    /* NC-5: Empirically grounded cost-model gate under mtl4_m3_gated_open > 0 (calibrated default 128). */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    dev.mtl4_pega_min_score = 128;
    spy.accept = 1; spy.split = 1;
    /* Without open gated M3 CB, tiny score=1 list is admitted (no PEGA cost to pay). */
    {
        struct mad_list tiny = script("R", 0);
        tiny.m4_work_score = 1;
        struct mad_list *lp = &tiny;
        mad_ecl_run(&qb, 1, &lp);
        assert(spy.m4 == 1 && dev.mtl4_precheck_rej_pega_cost == 0);
    }
    /* Open gated M3 CB on qa -> now cost gate is active! */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    assert(dev.mtl4_m3_gated_open == 1);
    /* Small & mid lists (score=64 and score=113 < 128) rejected to M3 with 0 op 61/62 waste! */
    {
        unsigned prev61 = spy.op61_calls;
        struct mad_list s64 = script("R", 0), s113 = script("R", 0);
        s64.m4_work_score = 64; s113.m4_work_score = 113;
        struct mad_list *lp1 = &s64, *lp2 = &s113;
        mad_ecl_run(&qb, 1, &lp1);
        mad_queue_flush(&qb);
        mad_ecl_run(&qb, 1, &lp2);
        assert(spy.m4 == 1 && dev.mtl4_precheck_rej_pega_cost == 2 && spy.op61_calls == prev61);
        mad_queue_flush(&qb);
    }
    /* Large list (score=128 >= 128) admitted to M4! */
    {
        struct mad_list big = script("R", 0);
        big.m4_work_score = 128;
        struct mad_list *lp = &big;
        mad_ecl_run(&qb, 1, &lp);
        assert(spy.m4 == 2 && dev.mtl4_precheck_rej_pega_cost == 2);
    }
    /* Multi-list coalesced run (4 x score 32 = 128) admitted when multi=1! */
    {
        spy.multi = 1;
        struct mad_list m[4];
        struct mad_list *lps[4];
        for (int k = 0; k < 4; k++) { m[k] = script("R", 0); m[k].m4_work_score = 32; lps[k] = &m[k]; }
        mad_ecl_run(&qb, 4, lps);
        assert(spy.m4 == 3 && dev.mtl4_precheck_rej_pega_cost == 2);
        spy.multi = 0;
    }
    /* Sweep mode (min_score == 0) admits tiny list even while gated M3 CB is open. */
    {
        dev.mtl4_pega_min_score = 0;
        struct mad_list tiny2 = script("R", 0);
        tiny2.m4_work_score = 1;
        struct mad_list *lp = &tiny2;
        mad_ecl_run(&qb, 1, &lp);
        assert(spy.m4 == 4);
    }
    mad_queue_flush(&qa);
    end_case();

    /* NC-6: Two gated queues qa & qb interleaved out-of-order with M4 batches. */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    assert(mad_mtl4_open_mtl3_cb(&qb));
    assert(qa.m4_gate_event != qb.m4_gate_event && dev.mtl4_m3_gated_open == 2);
    /* Interleave an M4 batch directly via rec on a third virtual submit path (advance mtl4_last_serial). */
    dev.mtl4_last_serial = (LONG64)(++dev.gpu_serial);
    mad_queue_flush(&qb); /* flush B before A (out-of-order!) */
    assert(dev.mtl4_m3_gated_open == 1 && dev.mtl4_pega_gpu_signals == 1);
    dev.mtl4_last_serial = (LONG64)(++dev.gpu_serial);
    mad_queue_flush(&qa);
    assert(dev.mtl4_m3_gated_open == 0 && dev.mtl4_pega_gpu_signals == 2 && spy.gate_cpu_overtakes == 0);
    end_case();

    /* NC-7a: Faulted q4 / op 62 SIGNAL_ONLY failure with UNCOMPLETED M4 -> fail-closed stop, CB NOT committed! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 1; spy.no_feedback = 1; spy.fail_signal_only = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    issue(&qb, "R", 0); /* commits M4 serial 101, spy.completed remains 100 (< 101)! */
    assert(dev.mtl4_last_serial == 101 && spy.completed == 100);
    mad_queue_flush(&qa);
    assert(mad_m4_stopped(&dev) && dev.device_lost == 1 && dev.mtl4_pega_gate_fails == 1);
    assert(spy.committed == 0 && qa.open_cb == 0 && dev.mtl4_m3_gated_open == 0 && spy.gate_val[0] == 0);
    spy.no_feedback = 0;
    end_case();

    /* NC-7b: op 62 SIGNAL_ONLY fails, but M4 IS provably completed & no pending GPU gate -> safe CPU fallback! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 1; spy.fail_signal_only = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    issue(&qb, "R", 0); /* commits M4 serial 101 AND spy.completed advances to 101 */
    assert(dev.mtl4_last_serial == 101 && spy.completed == 101);
    mad_queue_flush(&qa);
    assert(!mad_m4_stopped(&dev) && !dev.device_lost && spy.committed == 1);
    assert(dev.mtl4_pega_cpu_signals == 1 && dev.mtl4_pega_gate_fails == 0 && dev.mtl4_m3_gated_open == 0);
    end_case();

    /* NC-8: Abandoned gated CB never CPU-signals gv; queue_Release retires m4_gate_event via mad_m4_old grace! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    spy.accept = 0; spy.failures = 1; spy.bad_index = 0; /* retry 0 opens gated CB gv=1 & abandons; retry 1 gv=2 ok */
    issue(&qa, "RB", 0);
    assert(qa.open_cb && qa.open_cb_gate_val == 2 && spy.gate_val[0] == 0); /* abandon NEVER CPU-signaled gv=1! */
    assert(dev.mtl4_m3_gated_open == 1);
    mad_queue_flush(&qa);
    assert(dev.mtl4_m3_gated_open == 0 && spy.gate_val[0] == 2);
    /* Stop-before-flush abandon also never CPU-signals gv=3. */
    assert(mad_mtl4_open_mtl3_cb(&qa));
    assert(qa.open_cb_gate_val == 3 && dev.mtl4_m3_gated_open == 1);
    mad_m4_stop(&dev, "nc8 abandon");
    mad_queue_flush(&qa);
    assert(dev.mtl4_m3_gated_open == 0 && qa.open_cb_gate_val == 0 && spy.gate_val[0] == 2);
    end_case();

    /* NC-8b: queue_Release retires q->m4_gate_event via mad_m4_old (2-batch grace, NOT immediate free!). */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_pega_on = 1;
    assert(mad_mtl4_open_mtl3_cb(&qa));
    obj_handle_t gev = qa.m4_gate_event;
    assert(gev == GATE_EV_BASE);
    mad_queue_flush(&qa);
    /* Simulate queue_Release retirement path (after qa flushed). */
    qa.m4_gate_event = 0;
    mad_m4_old(&dev, gev, 0);
    assert(spy.gate_ev_released[0] == 0);
    ordinary(&qb); /* moves from l->old into l->grace (grace = done + 2) */
    assert(spy.gate_ev_released[0] == 0);
    ordinary(&qb); /* +1 batch: still in grace */
    assert(spy.gate_ev_released[0] == 0);
    ordinary(&qb); /* +2 batches: retired safely */
    assert(spy.gate_ev_released[0] == 1);
    end_case();
    puts("PASS m1c_pega nc1=1 nc2_guard_and_neg=1 nc3_unprot=1 nc4_zero_m4=1 nc5_cost=1 nc6_2q=1 nc7_failclosed=2 nc8_abandon_retire=2");
}

/* ---- M2-PE: rp-discard, M3_EDGE pruning, Object/Mesh, FX V2 Subrect ---- */
static void m2_compat_perf_cases(void) {
    /* M2-1: In-place rp-discard (Store -> DontCare) in eb->mtl4_rec.rps[rp_idx] + safe replay/abort. */
    begin_case();
    struct mad_resource rt0 = { .texture = 11 }, rt1 = { .texture = 12 }, ds = { .texture = 13, .has_stencil = 1 };
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    struct WMTRenderPassInfo rp = {0};
    rp.colors[0].texture = rt0.texture; rp.colors[0].store_action = WMTStoreActionStore;
    rp.colors[1].texture = rt1.texture; rp.colors[1].store_action = WMTStoreActionStore;
    rp.depth.texture = ds.texture;      rp.depth.store_action = WMTStoreActionStore;
    rp.stencil.texture = ds.texture;    rp.stencil.store_action = WMTStoreActionStore;
    obj_handle_t venc = mad_mtl4_rec_open(&g_eb.mtl4_rec, 0, 0, &rp);
    assert(venc && !g_eb.mtl4_rec.aborted);
    struct wmtcmd_base draw_cmd = { .type = 'R' };
    mad_mtl4_rec_push(&g_eb.mtl4_rec, venc, MAD_EB_RENDER, &draw_cmd);
    /* Mark color0 (bit 0) and depth (bit 8) dead; color1 (bit 1) and stencil (bit 9) live. */
    spy.dead_mask = (1u << 0) | (1u << 8);
    struct mad_exec ex = {0};
    ex.q = &qa; ex.cb = MAD_MTL4_VCB_HANDLE; ex.renc = venc; ex.rp_late = 2;
    ex.enc_nrt = 2; ex.enc_rt[0] = &rt0; ex.enc_rt[1] = &rt1; ex.enc_depth = &ds;
    exec_rp_late_store_mtl4(&ex);
    assert(ex.rp_late == 0);
    assert(g_eb.mtl4_rec.rps[0].colors[0].store_action == WMTStoreActionDontCare);
    assert(g_eb.mtl4_rec.rps[0].colors[1].store_action == WMTStoreActionStore);
    assert(g_eb.mtl4_rec.rps[0].depth.store_action == WMTStoreActionDontCare);
    assert(g_eb.mtl4_rec.rps[0].stencil.store_action == WMTStoreActionStore);
    assert(dev.mtl4_rp_discard_patched == 1 && g_tr_nostore == 8192);
    /* M3 fallback replay of patched render pass succeeds cleanly! */
    spy.accept = 0;
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
    mad_queue_flush(&qa);
    assert(!strcmp(spy.submitted, "R") && !dev.device_lost);
    /* Abnormal mid-pass abort without calling exec_rp_late_store_mtl4 keeps safe Store action! */
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    venc = mad_mtl4_rec_open(&g_eb.mtl4_rec, 0, 0, &rp);
    assert(venc && !g_eb.mtl4_rec.aborted);
    assert(g_eb.mtl4_rec.rps[0].colors[0].store_action == WMTStoreActionStore);
    mad_mtl4_rec_push(&g_eb.mtl4_rec, venc, MAD_EB_RENDER, &draw_cmd);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
    mad_queue_flush(&qa);
    end_case();

    /* M2-2: MAD_LIST_HAS_M3_EDGE pruning + O(1) m4_work_score accounting (REAL list_push_switch.inc!). */
    begin_case();
    struct mad_list l = {0};
    m2_test_list_push_switch(&l, MC_QUERY_END);
    m2_test_list_push_switch(&l, MC_QUERY_RESOLVE);
    assert((l.flags & MAD_LIST_HAS_M3_EDGE) == 0 && l.m4_work_score == 0);
    m2_test_list_push_switch(&l, MC_DRAW);
    m2_test_list_push_switch(&l, MC_DISPATCH);
    m2_test_list_push_switch(&l, MC_BARRIER);
    m2_test_list_push_switch(&l, MC_COPY_BB);
    assert((l.flags & MAD_LIST_HAS_M4_WORK) != 0 && (l.flags & MAD_LIST_HAS_M3_EDGE) == 0);
    assert(l.m4_work_score == 1u + 2u + 1u + 1u);
    m2_test_list_push_switch(&l, MC_BCD_FX);
    assert((l.flags & (MAD_LIST_HAS_M3_EDGE | MAD_LIST_HAS_RTS_OR_FX)) == (MAD_LIST_HAS_M3_EDGE | MAD_LIST_HAS_RTS_OR_FX));
    mad_list_add_m4_score(&l, 70000u);
    assert(l.m4_work_score == 0xffffu); /* saturates cleanly without wraparound */
    end_case();

    /* M2-3: Object/Mesh (gs_emu 1 & 2, tess !is_gs) REAL wmt_op_ok + pso_needs_mtl3 + cmd_needs_mtl3! */
    begin_case();
    const UINT16 mesh_ops[6] = {
        WMTRenderCommandSetObjectBuffer, WMTRenderCommandSetObjectBufferOffset,
        WMTRenderCommandSetMeshBuffer, WMTRenderCommandSetMeshBufferOffset,
        WMTRenderCommandDrawMeshThreadgroups, WMTRenderCommandDrawMeshThreadgroupsIndirect
    };
    for (int i = 0; i < 6; i++) {
        assert(mad_mtl4_wmt_op_ok(MAD_EB_RENDER, mesh_ops[i], 0) == 0);
        assert(mad_mtl4_wmt_op_ok(MAD_EB_RENDER, mesh_ops[i], 1) == 1);
    }
    assert(mad_mtl4_wmt_op_ok(MAD_EB_RENDER, WMTRenderCommandDXMTGeometryDraw, 1) == 0);
    struct mad_tess tess_hd = { .is_gs = 0 }, tess_gs = { .is_gs = 1 };
    struct mad_pso p_plain = {0};
    struct mad_pso p_gs1   = { .gs_emu = 1 };
    struct mad_pso p_gs2   = { .gs_emu = 2, .has_tess = 1 };
    struct mad_pso p_hd    = { .has_tess = 1, .tess = &tess_hd };
    struct mad_pso p_dxgs  = { .tess = &tess_gs };
    struct mad_pso p_strip = { .tess_strip = &tess_gs };
    struct mad_pso p_place = { .has_tess = 1 };
    struct mad_cmd c_draw  = { .kind = MC_DRAW };
    /* mesh_on == 0: all GS/tess/patchlist stay on M3. */
    dev.mtl4_mesh_on = 0;
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_plain) == 0);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_gs1) == 1);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_gs2) == 1);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_hd) == 1);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_gs2, D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST) == 1);
    /* mesh_on == 1: gs_emu 1/2 and tess !is_gs admitted (incl. patchlist), DXBC GS & strip & placeholder stay on M3! */
    dev.mtl4_mesh_on = 1;
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_gs1) == 0);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_gs2) == 0);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_hd) == 0);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_dxgs) == 1);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_strip) == 1);
    assert(mad_mtl4_pso_needs_mtl3(&dev, &p_place) == 1);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_gs1, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 0);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_gs2, D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST) == 0);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_hd, D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST) == 0);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_plain, D3D_PRIMITIVE_TOPOLOGY_1_CONTROL_POINT_PATCHLIST) == 1);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_dxgs, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 1);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_draw, &p_strip, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 1);
    /* Native vs non-native timestamp query routing in real cmd_needs_mtl3_state_d. */
    struct mad_cmd c_qocc = { .kind = MC_QUERY_END, .u.query.type = D3D12_QUERY_TYPE_OCCLUSION };
    struct mad_cmd c_qts  = { .kind = MC_QUERY_END, .u.query.type = D3D12_QUERY_TYPE_TIMESTAMP };
    spy.ts_native_on = 0;
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_qocc, NULL, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 0);
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_qts, NULL, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 1);
    spy.ts_native_on = 1;
    assert(mad_mtl4_cmd_needs_mtl3_state_d(&dev, &c_qts, NULL, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST) == 0);
    end_case();

    /* M2-4: FX V2 Subrect Offsets (160B seg, bit 16 gate, V1 zero-offset, M3 fallback replay, ready_only isolation). */
    begin_case();
    spy.expect_scaler_width = 0;
    struct mad_resource col = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource dep = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource mot = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct mad_resource out = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 640, .height = 360 };
    struct mad_resource msk = { .bcd_fx_2d = OLD, .tex_pf = RGBA, .width = 320, .height = 180 };
    struct bcd_fx_frame f_zero = {
        .color = &col, .depth = &dep, .motion = &mot, .output = &out, .mask = &msk,
        .out_w = 640, .out_h = 360, .history = 7u,
    };
    struct bcd_fx_frame f_off = f_zero;
    f_off.props.cx = 10; f_off.props.cy = 20;
    f_off.props.dx = 30; f_off.props.dy = 40;
    f_off.props.mx = 50; f_off.props.my = 60;
    f_off.props.rx = 70; f_off.props.ry = 80;
    f_off.props.ox = 90; f_off.props.oy = 100;
    /* Without bit 16: zero offsets supported, non-zero offsets rejected! */
    dev.mtl4_host_features = 0;
    assert(mad_mtl4_fx_frame_supported(&dev, &f_zero) == 1);
    assert(mad_mtl4_fx_frame_supported(&dev, &f_off) == 0);
    /* With bit 16: non-zero offsets supported! */
    dev.mtl4_host_features = MAD_MTL4_FEAT_FX_SUBRECT_OFFSETS;
    assert(mad_mtl4_fx_frame_supported(&dev, &f_off) == 1);
    /* ready_only isolates temporal history (mtl4_fx_temporal_avail == 0) -> rejected even with bit 16! */
    dev.mtl4_fx_temporal_avail = 0;
    assert(mad_mtl4_fx_frame_supported(&dev, &f_off) == 0);
    dev.mtl4_fx_temporal_avail = 1;
    /* End-to-end zero-offset emit -> V1 (4u), mtl4_fx_v2_segs == 0. */
    spy.accept = 1; spy.active_fx_frame = &f_zero;
    issue(&qa, "X", 0);
    assert(spy.last_fx_seg_kind == MAD_MTL4_SEG_FX_TEMPORAL && dev.mtl4_fx_v2_segs == 0);
    /* End-to-end non-zero offset emit -> V2 (5u, 160B), all 10 offsets exact, mtl4_fx_v2_segs == 1! */
    spy.active_fx_frame = &f_off;
    issue(&qa, "X", 0);
    assert(spy.last_fx_seg_kind == MAD_MTL4_SEG_FX_TEMPORAL_V2 && dev.mtl4_fx_v2_segs == 1);
    assert(spy.last_fx_v2.color_off_x == 10 && spy.last_fx_v2.color_off_y == 20);
    assert(spy.last_fx_v2.depth_off_x == 30 && spy.last_fx_v2.depth_off_y == 40);
    assert(spy.last_fx_v2.motion_off_x == 50 && spy.last_fx_v2.motion_off_y == 60);
    assert(spy.last_fx_v2.mask_off_x == 70 && spy.last_fx_v2.mask_off_y == 80);
    assert(spy.last_fx_v2.output_off_x == 90 && spy.last_fx_v2.output_off_y == 100);
    /* M3 fallback replay of V2 segment preserves all 10 offsets on bcd_wmt_props! */
    spy.accept = 0;
    memset(&spy.last_replay_props, 0, sizeof spy.last_replay_props);
    issue(&qa, "X", 0);
    mad_queue_flush(&qa);
    assert(spy.last_replay_props.cx == 10 && spy.last_replay_props.cy == 20);
    assert(spy.last_replay_props.dx == 30 && spy.last_replay_props.dy == 40);
    assert(spy.last_replay_props.mx == 50 && spy.last_replay_props.my == 60);
    assert(spy.last_replay_props.rx == 70 && spy.last_replay_props.ry == 80);
    assert(spy.last_replay_props.ox == 90 && spy.last_replay_props.oy == 100);
    end_case();
    puts("PASS m2_compat_perf rp_discard=2 m3_edge_score=1 object_mesh=1 fx_v2_subrect=1");
}

/* ---- M3-PE: N1 Hardware Timestamps + m4-rp-carry Safety Guards --------- */
static void m3_n1_timestamps_and_rp_carry_cases(void) {
    /* TS-1 & TS-2: Same-batch HW timestamp write+resolve on READBACK & GPU-only DEFAULT buffers! */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_COUNTER_HEAP_TS;
    dev.mtl4_ts_freq_hz = 24000000u;
    spy.ts_native_on = 1;
    spy.accept = 1;
    assert(mad_mtl4_hw_ts_on(&dev) == 1);
    /* Verify gated OFF when host lacks bit 17 or freq == 0 or ts_native == 0. */
    dev.mtl4_ts_freq_hz = 0; assert(mad_mtl4_hw_ts_on(&dev) == 0);
    dev.mtl4_ts_freq_hz = 24000000u;
    spy.ts_native_on = 0; assert(mad_mtl4_hw_ts_on(&dev) == 0);
    spy.ts_native_on = 1;
    /* Allocate dedicated odd ts_buf handle so unres+release checks stay exact! */
    struct mad_queryheap qh = { .desc = { .Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP, .Count = 80 } };
    qh.ts_buf = OLD; /* OLD doesn't collide with RESOURCE unres parity */
    UINT64 rb_mem[8] = {0};
    struct mad_resource dst_rb  = { .buffer = NEW,  .buf_off = 64,  .size = 64, .cpu = rb_mem };
    struct mad_resource dst_def = { .buffer = NEW2, .buf_off = 128, .size = 64, .cpu = NULL }; /* GPU-only DEFAULT! */
    struct mad_exec ex = { .q = &qa, .cb = MAD_MTL4_VCB_HANDLE };
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    struct mad_cmd c_e0 = { .kind = MC_QUERY_END, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0 } };
    struct mad_cmd c_e1 = { .kind = MC_QUERY_END, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 1 } };
    struct mad_cmd c_r_rb  = { .kind = MC_QUERY_RESOLVE, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0, .count = 2, .dst = &dst_rb,  .off = 0 } };
    struct mad_cmd c_r_def = { .kind = MC_QUERY_RESOLVE, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0, .count = 2, .dst = &dst_def, .off = 16 } };
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e1) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_def) == 1);
    assert(dev.mtl4_hw_ts_writes == 2 && dev.mtl4_hw_ts_resolves == 2 && qa.vis == NULL);
    /* Verify seg 7 targeted GPU-only DEFAULT buffer at buf_off + off = 144 with SCALE_NS! */
    assert(g_eb.mtl4_rec.nseg == 4);
    assert(g_eb.mtl4_rec.segs[0].kind == MAD_MTL4_SEG_WRITE_TIMESTAMP);
    assert(g_eb.mtl4_rec.segs[1].kind == MAD_MTL4_SEG_WRITE_TIMESTAMP);
    assert(g_eb.mtl4_rec.segs[2].kind == MAD_MTL4_SEG_RESOLVE_TIMESTAMPS);
    assert(g_eb.mtl4_rec.segs[3].kind == MAD_MTL4_SEG_RESOLVE_TIMESTAMPS);
    {
        const struct mad_mtl4_wmt_resolve_ts_seg *rs_def =
            (const struct mad_mtl4_wmt_resolve_ts_seg *)g_eb.mtl4_rec.segs[3].head;
        assert(rs_def->dst_buffer == NEW2 && rs_def->dst_offset == 144ull &&
               rs_def->start_local == 0u && rs_def->count == 2u &&
               rs_def->flags == MAD_MTL4_TS_RESOLVE_FLAG_SCALE_NS);
    }
    /* mad_m4_finish calls mad_mtl4_ts_flush_heap_bufs -> appends coalesced resolve into qh.ts_buf (OLD)! */
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
    assert(spy.m4 == 1 && spy.m4_seg_counts[MAD_MTL4_SEG_WRITE_TIMESTAMP] == 2);
    assert(spy.m4_seg_counts[MAD_MTL4_SEG_RESOLVE_TIMESTAMPS] == 3); /* rb + def + heap ts_buf flush */
    assert(spy.last_ts_resolve.dst_buffer == OLD && spy.last_ts_resolve.dst_offset == 0ull &&
           spy.last_ts_resolve.start_local == 0u && spy.last_ts_resolve.count == 2u &&
           spy.last_ts_resolve.flags == MAD_MTL4_TS_RESOLVE_FLAG_SCALE_NS);

    /* TS-3: Cross-batch resolve (Batch B resolves indices written in Batch A via qh.ts_buf blit copy!). */
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_def) == 1);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
    assert(spy.ts_copy_count == 1 && spy.last_ts_copy.src == OLD && spy.last_ts_copy.src_offset == 0ull &&
           spy.last_ts_copy.dst == NEW2 && spy.last_ts_copy.dst_offset == 144ull &&
           spy.last_ts_copy.copy_length == 16ull);

    /* TS-4: >64 cap fallback: 64 HW writes succeed, 65th cleanly returns 0 without aborting! */
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    for (UINT idx = 0; idx < MAD_MTL4_TS_MAX_PER_BATCH; idx++) {
        struct mad_cmd ce = { .kind = MC_QUERY_END, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = idx } };
        assert(mad_mtl4_exec_query_end_hw(&ex, &ce) == 1);
    }
    {
        struct mad_cmd c65 = { .kind = MC_QUERY_END, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 64 } };
        assert(mad_mtl4_exec_query_end_hw(&ex, &c65) == 0);
        assert(!g_eb.mtl4_rec.aborted && g_eb.mtl4_rec.ts_count == MAD_MTL4_TS_MAX_PER_BATCH);
    }
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);

    /* TS-5a: Same-batch M3 fallback replay (spy.accept = 0) skips segs 6/7, encodes R, populates REAL q->vis! */
    spy.accept = 0;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e1) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 1);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
    assert(qa.vis && qa.vis->has_timestamp && qa.vis->nq == 2 && qa.vis->nr == 1 && qa.vis->evseq == 3);
    assert(qa.vis->q[0].index == 0 && qa.vis->q[0].end_seq == 1 &&
           qa.vis->q[1].index == 1 && qa.vis->q[1].end_seq == 2 &&
           qa.vis->r[0].start == 0 && qa.vis->r[0].count == 2 && qa.vis->r[0].seq == 3);
    assert(qh.sw_ts_pending == 2);
    qh.sw_ts_pending = 0;
    test_free_vis(&qa);
    mad_queue_flush(&qa);
    assert(!dev.device_lost && spy.submitted[spy.n - 1] == 'R');

    /* TS-5b: Mixed cross-batch M3 fallback replay encodes blit copy ('B') + skips segs 6/7 + runs REAL ts fallback! */
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 1);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
    assert(qa.vis && qa.vis->nq == 1 && qa.vis->nr == 1 && qa.vis->q[0].end_seq == 1 && qa.vis->r[0].seq == 2);
    assert(qh.sw_ts_pending == 1);
    qh.sw_ts_pending = 0;
    test_free_vis(&qa);
    mad_queue_flush(&qa);
    assert(!dev.device_lost && spy.n >= 2 && spy.submitted[spy.n - 2] == 'R' && spy.submitted[spy.n - 1] == 'B');

    /* TS-6: qheap_Release retires qh.ts_buf via mad_mtl4_defer_free(..., 1) (mad_m4_old 2-batch grace!). */
    {
        unsigned tid = ++spy.issued;
        assert((tid % 2) == 1); /* odd id verifies mad_unresident + NSObject_release! */
        obj_handle_t hbuf = RESOURCE + tid;
        mad_mtl4_defer_free(&dev, hbuf, 1);
        assert(spy.released == 0 && spy.unres == 0);
        ordinary(&qb); /* moves l->old -> l->grace */
        assert(spy.released == 0 && spy.unres == 0);
        ordinary(&qb); /* +1 batch: still in grace */
        assert(spy.released == 0 && spy.unres == 0);
        ordinary(&qb); /* +2 batches: unresident + released safely! */
        assert(spy.released == 1 && spy.unres == 1);
    }

    /* TS-7: count > 64 resolve (write 0..1, resolve 0..128) MUST flush 0..1 into tbuf BEFORE blit + replay cleanly! */
    {
        struct mad_queryheap qh128 = { .desc = { .Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP, .Count = 128 }, .ts_buf = OLD };
        struct mad_resource dst128 = { .buffer = NEW2, .buf_off = 0, .size = 128 * 8, .cpu = NULL };
        struct mad_cmd ce0 = { .kind = MC_QUERY_END, .u.query = { .heap = &qh128, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0 } };
        struct mad_cmd ce1 = { .kind = MC_QUERY_END, .u.query = { .heap = &qh128, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 1 } };
        struct mad_cmd cr128 = { .kind = MC_QUERY_RESOLVE, .u.query = { .heap = &qh128, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0, .count = 128, .dst = &dst128, .off = 0 } };
        spy.accept = 1;
        spy.ts_copy_count = 0;
        assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
        assert(mad_mtl4_exec_query_end_hw(&ex, &ce0) == 1);
        assert(mad_mtl4_exec_query_end_hw(&ex, &ce1) == 1);
        assert(mad_mtl4_exec_query_resolve_hw(&ex, &cr128) == 1);
        /* Verify seg order: [WRITE(0), WRITE(1), RESOLVE(0..1 -> OLD), BLIT(OLD -> NEW2, 1024B)]! */
        assert(g_eb.mtl4_rec.nseg == 4);
        assert(g_eb.mtl4_rec.segs[2].kind == MAD_MTL4_SEG_RESOLVE_TIMESTAMPS);
        assert(g_eb.mtl4_rec.segs[3].kind == 2u);
        {
            const struct mad_mtl4_wmt_resolve_ts_seg *rs =
                (const struct mad_mtl4_wmt_resolve_ts_seg *)g_eb.mtl4_rec.segs[2].head;
            assert(rs->dst_buffer == OLD && rs->dst_offset == 0ull &&
                   rs->start_local == 0u && rs->count == 2u &&
                   rs->flags == MAD_MTL4_TS_RESOLVE_FLAG_SCALE_NS);
        }
        assert(g_eb.mtl4_rec.ts_nresolve == 1 && g_eb.mtl4_rec.ts_resolves[0].count == 128u);
        assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
        assert(spy.ts_copy_count == 1 && spy.last_ts_copy.copy_length == 1024ull);
        /* Also verify M3 fallback replay of count > 64 resolve! */
        spy.accept = 0;
        assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
        assert(mad_mtl4_exec_query_end_hw(&ex, &ce0) == 1);
        assert(mad_mtl4_exec_query_end_hw(&ex, &ce1) == 1);
        assert(mad_mtl4_exec_query_resolve_hw(&ex, &cr128) == 1);
        assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
        assert(qa.vis && qa.vis->nq == 2 && qa.vis->nr == 1 && qa.vis->r[0].count == 128u && qh128.sw_ts_pending == 2);
        qh128.sw_ts_pending = 0;
        test_free_vis(&qa);
        mad_queue_flush(&qa);
    }

    /* TS-8: sw_ts_pending > 0 M3<->M4 coherence bail + recovery once drained! */
    spy.accept = 1;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    __atomic_store_n(&qh.sw_ts_pending, 1, __ATOMIC_RELEASE);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 0);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 0);
    assert(!g_eb.mtl4_rec.aborted && g_eb.mtl4_rec.nseg == 0);
    /* Drain completes -> M4 HW path immediately recovers! */
    __atomic_store_n(&qh.sw_ts_pending, 0, __ATOMIC_RELEASE);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e1) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 1);
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);

    /* TS-9: Out-of-order q->vis replay prepend + evseq shift (later fallback q->vis entries stay AFTER replayed HW!). */
    spy.accept = 0;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    record(&g_eb.mtl4_rec, 'R');
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
    assert(mad_mtl4_exec_query_end_hw(&ex, &c_e1) == 1);
    assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_rb) == 1);
    /* Simulate a later fallback write #65 + fallback resolve pushed to qa.vis before MAD_M4_REPLAY! */
    qa.vis = calloc(1, sizeof *qa.vis);
    assert(qa.vis && mad_grow((void **)&qa.vis->q, &qa.vis->qcap, 1, sizeof *qa.vis->q));
    assert(mad_grow((void **)&qa.vis->r, &qa.vis->rcap, 1, sizeof *qa.vis->r));
    qa.vis->q[0] = (struct mad_vis_query){ .heap = &qh, .index = 64, .end_seq = 1, .timestamp = 1 };
    qa.vis->r[0] = (struct mad_vis_resolve){ .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .start = 64, .count = 1, .dst = &dst_rb, .off = 0, .seq = 2 };
    qa.vis->nq = 1; qa.vis->nr = 1; qa.vis->evseq = 2; qa.vis->has_timestamp = 1;
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_REPLAY);
    /* shift = 2 writes + 1 resolve = 3 -> replayed entries get [1, 2, 3], pre-existing shifted to [4, 5]! */
    assert(qa.vis->nq == 3 && qa.vis->nr == 2 && qa.vis->evseq == 5);
    assert(qa.vis->q[0].index == 0 && qa.vis->q[0].end_seq == 1);
    assert(qa.vis->q[1].index == 1 && qa.vis->q[1].end_seq == 2);
    assert(qa.vis->q[2].index == 64 && qa.vis->q[2].end_seq == 4);
    assert(qa.vis->r[0].start == 0 && qa.vis->r[0].seq == 3);
    assert(qa.vis->r[1].start == 64 && qa.vis->r[1].seq == 5);
    assert(qh.sw_ts_pending == 2);
    qh.sw_ts_pending = 0;
    test_free_vis(&qa);
    mad_queue_flush(&qa);

    /* TS-10: !tbuf (Count > 65536 and OOM) & unaligned dst->buf_off cleanly return 0 without aborting! */
    spy.accept = 1;
    assert(mad_m4_start(&qa, &g_eb.mtl4_rec));
    {
        struct mad_queryheap qh_huge = { .desc = { .Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP, .Count = 65537 } };
        struct mad_queryheap qh_oom  = { .desc = { .Type = D3D12_QUERY_HEAP_TYPE_TIMESTAMP, .Count = 16 } };
        struct mad_resource dst_unaligned = { .buffer = NEW, .buf_off = 4, .size = 64, .cpu = rb_mem };
        struct mad_cmd c_huge = { .kind = MC_QUERY_END, .u.query = { .heap = &qh_huge, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0 } };
        struct mad_cmd c_oom  = { .kind = MC_QUERY_END, .u.query = { .heap = &qh_oom,  .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0 } };
        struct mad_cmd c_r_unaligned = { .kind = MC_QUERY_RESOLVE, .u.query = { .heap = &qh, .type = D3D12_QUERY_TYPE_TIMESTAMP, .index = 0, .count = 2, .dst = &dst_unaligned, .off = 0 } };
        assert(mad_mtl4_exec_query_end_hw(&ex, &c_huge) == 0 && !g_eb.mtl4_rec.aborted);
        spy.fail_ts_buf = 1;
        assert(mad_mtl4_exec_query_end_hw(&ex, &c_oom) == 0 && !g_eb.mtl4_rec.aborted);
        spy.fail_ts_buf = 0;
        assert(mad_mtl4_exec_query_end_hw(&ex, &c_e0) == 1);
        assert(mad_mtl4_exec_query_end_hw(&ex, &c_e1) == 1);
        assert(mad_mtl4_exec_query_resolve_hw(&ex, &c_r_unaligned) == 0 && !g_eb.mtl4_rec.aborted);
    }
    assert(mad_m4_finish(&qa, &g_eb.mtl4_rec) == MAD_M4_POSTED);
    end_case();

    /* RP-CARRY-1: mad_rp_next respects PEGA cost model (no truncation for rejected list, 0 double-count!). */
    begin_case();
    dev.mtl4_host_features |= MAD_MTL4_FEAT_QUEUE_SIGNAL;
    dev.mtl4_ready_only = 0;
    dev.mtl4_pega_on = 1;
    dev.mtl4_pega_min_score = 128;
    spy.m4_rp_carry = 1;
    dev.mtl4_m3_gated_open = 1;
    {
        struct mad_list l0 = script("3", 0);
        struct mad_list l1 = script("RRRRRRRR", 0); /* 8 cmds >= 8, eligible */
        struct mad_list *lists[] = { &l0, &l1 };
        l1.m4_work_score = 64; /* < 128 -> PEGA will reject -> mad_rp_next MUST keep carrying (return &l1)! */
        assert(mad_rp_next(&qa, 2, lists, 0) == &l1);
        assert(dev.mtl4_precheck_rej_pega_cost == 0); /* peek MUST NOT increment rejection counter! */
        l1.m4_work_score = 128; /* >= 128 -> PEGA will admit -> mad_rp_next truncates M3 carry (returns NULL)! */
        assert(mad_rp_next(&qa, 2, lists, 0) == NULL);
        assert(dev.mtl4_precheck_rej_pega_cost == 0);
    }
    dev.mtl4_m3_gated_open = 0;
    end_case();

    /* RP-CARRY-2: exec_rp_tail_plain blocks carry on tail MC_DISCARD of active RT, allows unrelated RT discard! */
    begin_case();
    {
        struct mad_resource rt_active = { .texture = 1 }, rt_other = { .texture = 2 };
        struct mad_cmd cmds_active[2] = {
            { .kind = MC_DRAW },
            { .kind = MC_DISCARD, .u.discard = { .res = &rt_active, .whole = 1 } },
        };
        struct mad_cmd cmds_other[2] = {
            { .kind = MC_DRAW },
            { .kind = MC_DISCARD, .u.discard = { .res = &rt_other, .whole = 1 } },
        };
        struct mad_list la = { .closed = 1, .ncmds = 2, .cmds = cmds_active };
        struct mad_list lo = { .closed = 1, .ncmds = 2, .cmds = cmds_other };
        struct mad_exec e = { .q = &qa, .enc_nrt = 1, .enc_rt = { &rt_active } };
        e.l = &la;
        assert(exec_rp_tail_plain(&e) == 0); /* active attachment discarded -> end pass! */
        e.l = &lo;
        assert(exec_rp_tail_plain(&e) == 1); /* unrelated texture discarded -> safe to carry! */
    }
    end_case();

    /* RP-CARRY-3: End-to-end mad_ecl_run with m4_rp_carry=1 + multi=1 -> carry + handoff + M3 replay! */
    for (int accept = 0; accept <= 1; accept++) {
        begin_case();
        spy.m4_rp_carry = 1; spy.multi = 1; spy.accept = accept;
        struct mad_list a = script("R", 1), b = script("RBMCB", 1);
        struct mad_list *lists[] = { &a, &b };
        mad_ecl_run(&qa, 2, lists);
        mad_queue_flush(&qa);
        assert(!dev.device_lost && qa.executed == 2 && qa.rejected == 0);
        assert(!qa.rp_carry);
        end_case();
    }
    puts("PASS m3_n1_ts_and_rp_carry ts_rb_def=2 ts_xbatch=1 ts_cap64=1 ts_replay=2 ts_retire=1 ts_gt64=2 ts_coherence=1 ts_ooo_shift=1 ts_edge=3 rp_pega_guard=1 rp_discard_guard=1 rp_carry_e2e=2");
}

int main(void) {
    replay_cases();
    lifetime_cases();
    guard_cases();
    partial_op58_cases();
    op62_cancel_matrix_cases();
    publish_fail_cases();
    ring_cap_and_exhaustion_cases();
    stop_propagation_and_reentrancy_cases();
    temporal_scaler_transition_cases();
    benchmark_split_error_cases();
    pillar1a_waste_and_telemetry_cases();
    pega_nc_cases();
    m2_compat_perf_cases();
    m3_n1_timestamps_and_rp_carry_cases();
    return 0;
}
