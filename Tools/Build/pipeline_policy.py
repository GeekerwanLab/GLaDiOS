# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Compose GLaDiOS graphics policies in the compiler scratch directory only."""
from pathlib import Path
import argparse


def change(text, anchor, replacement, expected=1):
    if text.count(anchor) != expected:
        raise ValueError('Pipeline policy anchor changed: ' + anchor)
    return text.replace(anchor, replacement)


def upload_copies(text):
    # Keep the reviewed recorder input intact. Both layouts zero the command
    # and already retain cdata for an immutable, possibly detached recording.
    text = change(text, 'UINT64 doff, soff, len; } bb;',
                  'UINT64 doff, soff, len; unsigned upload; } bb;')
    anchor = 'static void exec_copy(struct mad_exec *e, const struct mad_cmd *c) {'
    text = change(text, anchor, '#include "DeckUploadCopy.h"\n' + anchor)
    anchor = '    mad_rbt_copy(d, dst_off, s, src_off, len);'
    text = change(text, anchor, '    deck_record_upload(l, c);\n' + anchor)
    anchor = '        k.copy_length = c->u.bb.len;'
    return change(text, anchor, anchor + '\n        if (c->u.bb.upload) deck_stage_upload(e, c, &k);')


def motion_tiles(text):
    anchor = 'static void mad_strict_drain(struct mad_device *d) {'
    text = change(text, anchor, """static int deck_motion_shader(const struct mad_pso *);
static UINT64 deck_motion_table(struct mad_exec *, const struct mad_rootsig *,
                                const struct madeira_ir_root_param *, UINT64);
""" + anchor)
    anchor = '    UINT64 sd_root[MAD_ROOT_PARAM_MAX];'
    text = change(text, anchor, '    const int motion_tiles = deck_motion_shader(pso);\n' + anchor)
    anchor = '                    UINT64 v = root[i];'
    text = change(text, anchor, anchor +
                  '\n                    if (motion_tiles) v = deck_motion_table(e, rs, &rs->params[i], v);')
    anchor = "/* A released resource's ids keep their slot"
    return change(text, anchor, '#include "DeckMotionTiles.h"\n' + anchor)


def static_video_planes(text):
    anchor = '#include "DeckUploadCopy.h"'
    text = change(text, anchor, anchor + '\n#include "DeckDXBCPlanes.h"')
    anchor = '''            p->ps_fn = mad_convert_stage_opts(d, rs, desc->PS.pShaderBytecode, desc->PS.BytecodeLength, NULL, &p->ps_lib, "PS",
                                              NULL, 0, NULL, NULL, locs, &nl, &op);'''
    return change(text, anchor, '''            static LONG deck_planes_enabled = -1;
            LONG enabled = InterlockedCompareExchange(&deck_planes_enabled, -1, -1);
            if (enabled < 0) {
                enabled = mad_cfg_int_pe("dxbc-static-planes", 0) == 1;
                InterlockedCompareExchange(&deck_planes_enabled, enabled, -1);
            }
            size_t ps_size = desc->PS.BytecodeLength;
            uint32_t *planes = enabled ? deck_dxbc_planes(desc->PS.pShaderBytecode, ps_size, &ps_size) : NULL;
            p->ps_fn = mad_convert_stage_opts(d, rs, planes ? (const void *)planes : desc->PS.pShaderBytecode,
                                              ps_size, NULL, &p->ps_lib, "PS", NULL, 0, NULL, NULL, locs, &nl, &op);
            if (planes) {
                static LONG deck_plane_reports;
                if (InterlockedIncrement(&deck_plane_reports) <= 8)
                    d3d12_log("[madeira-d3d12] static SM5.1 planes: %s (%u bytes)\\n",
                              p->ps_fn ? "converted" : "failed", (unsigned)desc->PS.BytecodeLength);
                free(planes);
            }''')


def deferred_compute(text):
    # The caller thread must be free to submit the corresponding direct
    # signal. Limit deferral to synchronous compute queues explicitly opted in.
    anchor = 'struct mad_queue {'
    text = change(text, anchor, '#include "DeckComputeWait.h"\n' + anchor)
    # Preserve the layout of the leading COM fields.
    anchor = '    int wbi_flush;   /* madeira-bcd: a replayed list wrote a WriteBufferImmediate value; mad_ecl_run commits the batch */'
    text = change(text, anchor, anchor + '\n    struct deck_compute_waits deck_waits;')
    anchor = '    {   /* ml1021: a pure locking change has no other runtime signature, so it'
    text = change(text, anchor, r'''    else if (q->type == D3D12_COMMAND_LIST_TYPE_COMPUTE &&
             mad_cfg_int_pe("d3d12-defer-compute-wait", 0) == 1) {
        /* mad_wait_committed also works without a worker. Publish the
         * condition variable only after both objects have been initialized. */
        if (InterlockedCompareExchange(&g_commit_ready, 2, 0) == 0) {
            InitializeCriticalSection(&g_commit_lock);
            InitializeConditionVariable(&g_commit_cv);
            InterlockedExchange(&g_commit_ready, 1);
        }
        while (InterlockedCompareExchange(&g_commit_ready, 1, 1) != 1) Sleep(1);
        deck_wait_init(&q->deck_waits);
        d3d12_log("[madeira-d3d12] deferred compute waits enabled\n");
    }
''' + anchor)
    anchor = '        DeleteCriticalSection(&q->submit_lock);   /* ml1021 */'
    text = change(text, anchor, '        deck_wait_destroy(&q->deck_waits);\n' + anchor)
    anchor = '    while (waited < 5000) {\n        UINT64 v;'
    text = change(text, anchor, '''    if (deck_wait_defer(&((struct mad_queue *)This)->deck_waits, f, value)) return S_OK;
''' + anchor)
    anchor = '    InterlockedIncrement(&g_perf_ecl);   /* ml1109 */'
    text = change(text, anchor, anchor + '\n    if (q) deck_wait_consume(&q->deck_waits, q);')
    anchor = '    if (g_sd_state > 0 && g_qtrace) mad_qtrace("Signal", q, (const struct mad_fence *)fence, value, 0);'
    return change(text, anchor, '    deck_wait_consume(&q->deck_waits, q);\n' + anchor)


def terrain_grid(text):
    # A single draw-local slot override. The normal pass never observes the
    # extra vertex data and the instance buffer stays in GPU memory.
    anchor = '    unsigned nbuf_sub_ret, buf_sub_ret_cap;'
    text = change(text, anchor, anchor + '''
    int deck_grid;
    SRWLOCK deck_grid_lock;
    unsigned deck_grid_serial;
    float deck_grid_data[12];''')
    anchor = '    g_last_device = d;'
    text = change(text, anchor, '''    d->deck_grid = mad_cfg_int_pe("dxil-terrain-grid", 0) == 1;
    d->deck_grid_lock = (SRWLOCK)SRWLOCK_INIT;
''' + anchor)
    anchor = 'struct mad_exec {'
    text = change(text, anchor, anchor + '\n    UINT64 deck_grid_table;')
    anchor = '        if (c->u.bb.upload) deck_stage_upload(e, c, &k);'
    text = change(text, anchor, anchor + '\n        deck_terrain_record(e->q->device, c);')
    anchor = '                    if (motion_tiles) v = deck_motion_table(e, rs, &rs->params[i], v);'
    text = change(text, anchor, anchor + '''
                    if (i == 27 && e->deck_grid_table && rs == e->rs && pso == e->pso)
                        v = e->deck_grid_table;''')
    anchor = '    int gs_emu;                                     /* ml927:'
    text = change(text, anchor, '    int deck_terrain;\n' + anchor)
    anchor = 'static void exec_draw(struct mad_exec *e, const struct mad_cmd *c) {'
    text = change(text, anchor, '''#include "DeckTerrainGrid.h"
static void deck_draw_pass(struct mad_exec *e, const struct mad_cmd *c, UINT64 grid_va, UINT grid_bytes) {''')
    anchor = '        p->gs_emu = 2;'
    text = change(text, anchor, anchor + '\n        p->deck_terrain = d->deck_grid ? deck_terrain_pipeline(desc, L) : 0;')
    anchor = '            memcpy(cpu + MAD_ARG_VBTABLE_OFF, vbt, sizeof vbt);'
    return change(text, anchor, '''            if (grid_va) {
                vbt[0].addr = grid_va;
                vbt[0].length = grid_bytes;
                vbt[0].stride = 2 * sizeof(float);
            }
''' + anchor)


def depth_bounds_pe(text):
    """Keep stream PSO state distinct from the command list's dynamic range."""
    anchor = '#include "winemetal.h"'
    text = change(text, anchor, anchor + '\n#include "DeckDepthBounds.h"')
    anchor = '    case WMTRenderCommandSetRasterizerState: return'
    text = change(text, anchor, '    case DeckSetDepthBounds: return sizeof(struct deck_depth_command);\n' + anchor)
    # Cache a never-pass, no-write state for inverted ranges. Its lifetime
    # also makes it a stable per-device capability bit for stream creation.
    anchor = '    obj_handle_t dsso;          /* depth: less-equal, writes enabled */'
    text = change(text, anchor, anchor + '\n    obj_handle_t deck_depth_never;')
    anchor = '        if (d->dsso) NSObject_release(d->dsso);'
    text = change(text, anchor, anchor + '\n        if (d->deck_depth_never) NSObject_release(d->deck_depth_never);')
    anchor = '    deck_prepare_reset();'
    text = change(text, anchor, anchor + """
    if (MTLDevice_supportsFamily(d->mtl_device, MAD_MTL_FAMILY_APPLE10_FV)) {
        struct madeira_ctl_args probe = {0};
        probe.op = DeckProbeDepthBounds;
        MadeiraCtl(&probe);
        if (probe.ret == 1) {
            struct WMTDepthStencilInfo reject = {0};
            reject.depth_compare_function = WMTCompareFunctionNever;
            d->deck_depth_never = MTLDevice_newDepthStencilState(d->mtl_device, &reject);
        }
    }""")
    anchor = '        c_dss.dsso = e->pso->dsso ? e->pso->dsso : dev->dsso;'
    text = change(text, anchor, anchor + """
        if (e->pso->deck_depth_enabled && deck_depth_reject(e->bounds))
            c_dss.dsso = dev->deck_depth_never;""")
    text = change(text, '    case D3D12_FEATURE_D3D12_OPTIONS2:', """    case D3D12_FEATURE_D3D12_OPTIONS2: {
        D3D12_FEATURE_DATA_D3D12_OPTIONS2 *o = data;
        if (size < sizeof *o) return E_INVALIDARG;
        memset(o, 0, sizeof *o);
        o->DepthBoundsTestSupported = ((struct mad_device *)This)->deck_depth_never != 0;
        return S_OK;
    }""")
    anchor = '    struct wmtcmd_render_setrasterizerstate raster;'
    text = change(text, anchor, '    unsigned char deck_depth_enabled;\n' + anchor)
    # The legacy descriptor has no enable bit. Pass it separately all the
    # way to PSO creation, before publication to the asynchronous compiler.
    args = 'const D3D12_GRAPHICS_PIPELINE_STATE_DESC *desc, REFIID riid, void **out)'
    ext = args[:-1] + ', BOOL depth_bounds)'
    text = change(text, args, ext, 3)
    name = 'static HRESULT STDMETHODCALLTYPE device_CreateGraphicsPipelineState(ID3D12Device *This,'
    text = change(text, name, 'static HRESULT deck_graphics_pso(ID3D12Device *This,')
    text = change(text, 'device_CreateGraphicsPipelineState_impl(This, desc, riid, out);',
                  'device_CreateGraphicsPipelineState_impl(This, desc, riid, out, depth_bounds);')
    anchor = 'static HRESULT device_CreateGraphicsPipelineState_impl(ID3D12Device *This,\n        ' + ext + ' {'
    text = change(text, anchor, name + '\n        ' + args + """ {
    return deck_graphics_pso(This, desc, riid, out, FALSE);
}
""" + anchor)
    anchor = '    p->raster.type = WMTRenderCommandSetRasterizerState;'
    text = change(text, anchor, '    p->deck_depth_enabled = !!depth_bounds;\n' + anchor)
    anchor = '    int have_cs = 0, have_gfx = 0;'
    text = change(text, anchor, anchor + '\n    BOOL depth_bounds = FALSE;')
    anchor = '            memcpy(&g.DepthStencilState, pl, sizeof g.DepthStencilState);'
    text = change(text, anchor, '            depth_bounds = ((const D3D12_DEPTH_STENCIL_DESC1 *)pl)->DepthBoundsTestEnable;\n' + anchor)
    text = change(text, '    if (have_gfx) return device_CreateGraphicsPipelineState((ID3D12Device *)This, &g, riid, out);',
                  """    if (have_gfx) {
        if (depth_bounds && !((struct mad_device *)This)->deck_depth_never) return E_INVALIDARG;
        return deck_graphics_pso((ID3D12Device *)This, &g, riid, out, depth_bounds);
    }""")

    text = change(text, '    MC_BCD_FX,\n};', '    MC_BCD_FX, MC_DEPTH_BOUNDS,\n};')
    text = change(text, '        UINT stencil_ref;', '        UINT stencil_ref;\n        struct deck_depth_range bounds;')
    text = change(text, '\n    UINT stencil_ref;', '\n    UINT stencil_ref;\n    struct deck_depth_range bounds;')
    text = change(text, 'case MC_ROOT_CONST: case MC_STENCIL_REF:',
                  'case MC_ROOT_CONST: case MC_DEPTH_BOUNDS: case MC_STENCIL_REF:', 3)
    anchor = '    e.croot_ver = 1; e.rroot_ver = 1;'
    text = change(text, anchor, anchor + '\n    e.bounds.hi = 1.0f;')
    anchor = '        case MC_STENCIL_REF: e.stencil_ref = c->u.stencil_ref; break;'
    text = change(text, anchor, anchor + '\n        case MC_DEPTH_BOUNDS: e.bounds = c->u.bounds; break;')
    anchor = 'static void STDMETHODCALLTYPE list_OMSetStencilRef(ID3D12GraphicsCommandList *This, UINT ref);'
    text = change(text, anchor, """static void STDMETHODCALLTYPE deck_set_depth_bounds(ID3D12GraphicsCommandList7 *This, FLOAT lo, FLOAT hi) {
    struct mad_cmd *c = mad_list_push((struct mad_list *)This, MC_DEPTH_BOUNDS);
    if (c) c->u.bounds = deck_depth_range(lo, hi);
}
""" + anchor)
    anchor = '    g_list_vtbl.OMSetStencilRef         = (void *)list_OMSetStencilRef;'
    text = change(text, anchor, anchor + '\n    g_list_vtbl.OMSetDepthBounds = deck_set_depth_bounds;')

    # Use the same segmented handoff as unsupported Metal 4 mesh paths.
    # The ordinary encoder and its packet queue implement this operation.
    anchor = 'static int mad_mtl4_pso_needs_mtl3(const struct mad_device *d, const struct mad_pso *p) {'
    text = change(text, anchor, anchor + '\n    if (p && p->deck_depth_enabled) return 1;')
    text = change(text, 'if (p->gs_emu || p->has_tess || p->tess || p->tess_strip) l->flags',
                  'if (p->deck_depth_enabled || p->gs_emu || p->has_tess || p->tess || p->tess_strip) l->flags')
    # Bracket only non-default draws, so carried render passes, internal
    # clears, and the next PSO cannot inherit a test from this command list.
    anchor = '    if (!dd || mad_dd_ras(dd, &c_ras)) MAD_APPEND(&c_ras);'
    text = change(text, anchor, anchor + """
    struct deck_depth_command set_bounds, reset_bounds;
    int bounded = e->enc_depth && e->pso->deck_depth_enabled && deck_depth_active(e->bounds);
    if (bounded) {
        set_bounds = deck_depth_packet(e->bounds);
        MAD_APPEND(&set_bounds);
    }""")
    anchor = '        MAD_APPEND(&c_draw);\n    }\n    if (ml1302_hold)'
    return change(text, anchor, """        MAD_APPEND(&c_draw);
    }
    if (bounded) {
        reset_bounds = deck_depth_packet(deck_depth_range(0, 1));
        MAD_APPEND(&reset_bounds);
    }
    if (ml1302_hold)""")


def depth_bounds_host(text):
    anchor = '#include "DeckMetal4Backend.h"'
    text = change(text, anchor, anchor + '\n#include "DeckDepthBounds.h"')
    anchor = '    switch ((enum WMTRenderCommandType)next->type) {'
    text = change(text, anchor, """    if (next->type == DeckSetDepthBounds) {
      deck_encode_depth(encoder, (const struct deck_depth_command *)next);
    } else switch ((enum WMTRenderCommandType)next->type) {""")
    anchor = '  case DeckPSOCanPrepare:'
    return change(text, anchor, """  case DeckProbeDepthBounds:
    a->ret = deck_depth_api() && !wmtr_enabled();
    break;
""" + anchor)


def pe(text):
    text = depth_bounds_pe(text)
    text = deferred_compute(static_video_planes(motion_tiles(upload_copies(text))))
    text = terrain_grid(text)
    anchor = '    UINT64 presents, enq_presents;'
    text = change(text, anchor, anchor + '''
    UINT deck_window_width, deck_window_height;
    LONG deck_client_checked;''')
    anchor = '''    s->hwnd = hwnd;
    s->desc = *desc;'''
    text = change(text, anchor, anchor + '''
    s->deck_window_width = desc->Width;
    s->deck_window_height = desc->Height;''')
    anchor = 'static HRESULT swap_Present_inner(IDXGISwapChain4 *T, UINT sync, UINT flags) {'
    text = change(text, anchor, '#include "DeckRefreshClient.h"\n' + anchor)
    anchor = '''    if (flags & DXGI_PRESENT_TEST) return S_OK;
    if (!s->nbuf) return DXGI_ERROR_INVALID_CALL;'''
    text = change(text, anchor, anchor + '\n    deck_refresh_client(s);')
    # The 32-bit ticket fits the alignment gap before rlock. Do not enqueue
    # until the lazy library drop and QueryInterface have both completed.
    text = change(text, '    SRWLOCK rlock;                 /* madeira-bcd:',
                  '    volatile LONG deck_ticket;\n    SRWLOCK rlock;                 /* madeira-bcd:')
    anchor = 'static volatile LONG g_pso_lazy_built, g_pso_lazy_failed;'
    text = change(text, anchor, anchor + '\n#include "DeckFirstUse.h"')
    # Measure time still blocking the synchronous caller, including any
    # wait for the per-PSO lock. Background builds cannot refresh this gate.
    anchor = '    if (p->rps || !p->lazy) return p->rps;'
    text = change(text, anchor, anchor + '\n    DWORD deck_start = !ahead && deck_selective_enabled() ? mad_tick_ms() : 0;')
    text = change(text, '    return p->rps;', '''    obj_handle_t result = p->rps;
    if (deck_start && result) deck_note_stall(deck_start);
    return result;''')
    text = change(text, 'static int mad_pso_async_queue(struct mad_pso *p) {',
                  '''static int deck_try_queue(struct mad_pso *p, int speculative, const struct mad_list *recording) {
    static uintptr_t last_bind; /* guarded by g_pa_lock */''')
    anchor = '    if (g_pa_tail - g_pa_head >= (ahead ? 32 : MAD_PA_MAX)) {'
    text = change(text, anchor, '''    /* No backlog and no active compiler. While holding the queue lock,
     * head counts dequeues, built + failed counts completed builds. */
    if (speculative && (g_pa_tail != g_pa_head ||
            (ULONG)g_pa_head != (ULONG)__atomic_load_n(&g_pa_built, __ATOMIC_ACQUIRE) +
                                (ULONG)__atomic_load_n(&g_pa_failed, __ATOMIC_ACQUIRE))) {
        ReleaseSRWLockExclusive(&g_pa_lock);
        InterlockedExchange(&p->async_q, 0);
        return 0;
    }
    ULONG tail = ((ULONG)g_pa_tail - 1) % MAD_PA_MAX;
    int replace = recording && g_pa_tail != g_pa_head &&
                  deck_overwrites_tail(recording, last_bind, g_pa_q[tail]);
    if (!replace && g_pa_tail - g_pa_head >= (ahead ? 32 : MAD_PA_MAX)) {''')
    anchor = '    g_pa_q[(ULONG)g_pa_tail % MAD_PA_MAX] = p; g_pa_tail++;'
    text = change(text, anchor, '''    last_bind = recording ? (uintptr_t)&recording->cmds[recording->ncmds - 1] : 0;
    if (replace) {
        /* Reuse the slot and its semaphore signal. Nothing that has
         * started compiling can be replaced. Release outside the lock. */
        struct mad_pso *old = g_pa_q[tail];
        obj_handle_t dev = old->device_handle;
        g_pa_q[tail] = p;
        InterlockedExchange(&old->async_q, 0);
        ReleaseSRWLockExclusive(&g_pa_lock);
        InterlockedIncrement(&deck_replaced);
        pso_Release((ID3D12PipelineState *)old);
        NSObject_release(dev);
        return 1;
    }
''' + anchor)
    anchor = '/* madeira-bcd: PARALLEL FIRST USE.'
    text = change(text, anchor, '''static int mad_pso_async_queue(struct mad_pso *p) {
    return deck_try_queue(p, 0, NULL);
}

''' + anchor)
    anchor = '        if (p->rps) NSObject_release(p->rps);\n        if (p->bcd_field)'
    text = change(text, anchor, '        deck_first_use_end(p, 0);\n' + anchor)
    anchor = '    if (lz_on && p->lazy && !p->rps && mad_lzlib_can_drop(p, &lzv, &lzp)) mad_lzlib_drop(p, &lzv, &lzp);'
    start = text.index(anchor)
    qi = 'hr = pso_QI((ID3D12PipelineState *)p, riid, out);'
    end = text.index('\n}', start)
    text = text[:start] + change(text[start:end], qi, qi + '\n    if (SUCCEEDED(hr)) deck_first_use_created(p);') + text[end:]
    anchor = '        int is_lazy = p->is_compute ? (!p->cps && p->lazy_cs) : (!p->rps && p->lazy);'
    text = change(text, anchor, '        deck_first_use_end(p, 1);\n' + anchor)
    text = change(text, '            mad_pso_async_queue(p);',
                  '            deck_try_queue(p, 0, !p->is_compute && deck_selective_enabled() ? l : NULL);')
    anchor = '                    MadeiraCtl(&a43);'
    text = change(text, anchor, anchor + '\n                    deck_first_use_report();')
    anchor = '    for (i = 0; i < count && n < 256; i++) {'
    text = change(text, anchor, '    int selective = deck_selective_enabled();\n' + anchor +
                  '\n        struct mad_pso *pending[2] = {NULL, NULL};')
    return change(text, '            struct mad_pso *p = l->cmds[k].kind == MC_PSO ? l->cmds[k].u.pso : NULL;',
                  '''            struct mad_pso *p = selective ? deck_consumed_pso(pending, &l->cmds[k]) :
                                l->cmds[k].kind == MC_PSO ? l->cmds[k].u.pso : NULL;''')


def archive(text):
    # The iOS simulator defines the OS availability macros without the
    # Metal 4 types. Compile the same Metal 3 fallback used on older OSes.
    text = change(text, '#define DECK_ARCH_HAS_MTL4_SDK 1',
                  '#define DECK_ARCH_HAS_MTL4_SDK (!TARGET_OS_SIMULATOR)')
    anchor = 'struct deck_pipeline_archive {'
    text = change(text, anchor, '#include "DeckPipelineBudget.h"\n' + anchor +
                  '\n  int m4_adaptive;\n  _Atomic uint64_t m4_retry_ns;')
    # DXMT may already have activated the shared archive when D3D12
    # supplies a directory. Both sources must see the current game setting.
    anchor = '    if (bytes < inst->max_bytes && inst->chunk_limit > 0) {'
    text = change(text, anchor, '    inst->m4_adaptive = madeira_cfg_int("pso-archive-adaptive", 0) == 1;\n' + anchor)
    start = text.index('static API_AVAILABLE(ios(26.0), macos(26.0))\nvoid deck_arch_m4_flush_ex(')
    end = text.index('void deck_arch_m4_flush(', start)
    flush = change(text[start:end], 'pressure = deck_arch_pressure_level(NULL);',
                   'pressure = deck_capture_budget(inst).tier;', 2)
    anchor = '          inst->m4_cap_slot = NULL;'
    flush = change(flush, anchor, anchor + '''
          if (pressure >= 3 && inst->m4_adaptive && !cap_hit)
            atomic_store(&inst->m4_retry_ns, deck_arch_now_ns() + 1000000000ull);''')
    text = text[:start] + '#include "DeckArchiveCapture.h"\n\n' + flush + text[end:]
    anchor = '  uint32_t pressure = deck_arch_pressure_level(NULL);\n  if (captured &&'
    text = change(text, anchor, '''  struct deck_pso_budget budget = deck_capture_budget(inst);
  uint32_t pressure = budget.tier;
  if (!captured && budget.resume) deck_capture_retry(inst);
  if (captured &&''')
    # A concurrent rotation may have allocated a fallback before recovery.
    anchor = '    old_slot = inst->m4_comp_slot;'
    text = change(text, anchor, '''    if (inst->m4_cap_slot || atomic_load(&inst->closing)) {
      pthread_rwlock_unlock(&inst->capture_lock);
      deck_arch_m4_comp_slot_destroy_now(fresh_slot);
      return;
    }
''' + anchor)
    return change(text, '        !inst->m4_comp_slot && fresh_slot) {',
                  '        !inst->m4_cap_slot && !inst->m4_comp_slot && fresh_slot) {')


def host(text):
    anchor = 'static NTSTATUS\n_MTLDevice_newRenderPipelineStateVD(void *obj) {'
    text = change(text, anchor, '#include "DeckVertexInput.h"\n\n' + anchor)
    anchor = '    MTLVertexDescriptor *vdesc = [[MTLVertexDescriptor alloc] init];'
    text = change(text, anchor, anchor + '\n    uint32_t unsignedScalars = 0;')
    anchor = '        vdesc.attributes[i].format = (MTLVertexFormat)vdi->attributes[i].format;'
    text = change(text, anchor, anchor + """
        if (vdi->attributes[i].format == MTLVertexFormatUInt)
          unsignedScalars |= 1u << i;""")
    anchor = '    descriptor.vertexDescriptor = vdesc;'
    text = change(text, anchor, """    if (deck_vertex_input_bits((id<MTLFunction>)info->vertex_function, vdesc, unsignedScalars)) {
      static unsigned detected;
      if (__atomic_fetch_add(&detected, 1, __ATOMIC_RELAXED) == 0)
        fprintf(stderr, "[wmt] R32_UINT input for float3 uses a four-byte bitwise fetch\\n");
    }
""" + anchor)
    anchor = 'static NTSTATUS _madeira_ctl(void *args) {'
    text = change(text, anchor, '#include "DeckPipelineHost.h"\n\n' + anchor)
    anchor = '  case 43:    /* archive runtime status & stats */'
    text = change(text, anchor, '''  case DeckPSOCanPrepare:
    a->ret = deck_pso_sample().prepare;
    break;
''' + anchor)
    return depth_bounds_host(text)


def stage(kind, src, out):
    files = {'pe': {'madeira_d3d12.c': pe},
             'metal': {'DeckPipelineArchive.h': archive, 'winemetal_unix.c': host}}
    for name, compose in files[kind].items():
        path = src / name
        if path.is_symlink() or not path.is_file():
            raise ValueError('Expected a restored source: ' + name)
        data = compose(path.read_text())
        with (out / name).open('x') as f:
            f.write(data)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kind', choices=('pe', 'metal'))
    parser.add_argument('src', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args()
    stage(args.kind, args.src, args.out)
