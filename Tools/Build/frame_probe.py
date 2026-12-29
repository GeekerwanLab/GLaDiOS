# SPDX-License-Identifier: GPL-3.0-only
"""Install diagnostic-only timers in the temporary D3D12 build, fail on drift."""
from pathlib import Path
import re
import shutil


def instrument(source):
    def swap(needle, replacement, expected=1):
        nonlocal source
        if source.count(needle) != expected:
            raise ValueError('D3D12 timer anchor changed: ' + needle)
        source = source.replace(needle, replacement)

    def before(needle, line):
        swap(needle, line + '\n' + needle)

    def after(needle, line):
        swap(needle, needle + '\n' + line)

    has_daily_reset_wait = '#include "DeckResetWait.h"' in source
    if has_daily_reset_wait:
        before('#include "DeckResetWait.h"',
               '#include "FrameProbe.h"\n'
               '#define DECK_RESET_PARK_RECORD(start, end, status) '
               'deck_event(DECK_RESET_PARK, (start), (end), (status), 0)')
    else:
        before('static volatile LONG g_pso_lazy_built, g_pso_lazy_failed;',
               '#include "FrameProbe.h"\n#include "ResetWait.h"')
    swap('static volatile LONG g_sc_hit, g_sc_miss, g_sc_store;', 'static volatile LONG g_sc_store;')
    # Count requests at entry, including misses and unsupported calls. These
    # operations are distinct from the lower-level shader conversion cache.
    for method, metric in (
        ('device_CreatePipelineLibrary', 'CREATE_LIBRARY'), ('piplib_StorePipeline', 'STORE'),
        ('piplib_LoadGraphicsPipeline', 'LOAD_GRAPHICS'), ('piplib_LoadComputePipeline', 'LOAD_COMPUTE'),
        ('piplib_LoadPipeline', 'LOAD_STREAM'), ('piplib_Serialize', 'SERIALIZE'),
        ('pso_GetCachedBlob', 'CACHED_BLOB'),
    ):
        signatures = re.findall(r'static HRESULT STDMETHODCALLTYPE ' + method + r'\([^;{}]*?\)\s*\{', source)
        if len(signatures) != 1:
            raise ValueError('D3D12 pipeline entry changed: ' + method)
        after(signatures[0], f'\n    deck_count(DK_{metric});')
    before('                    p->lazy = 1; p->has_vd = has_vd;', '                    deck_count(DK_DEFER_GRAPHICS);')
    before('        p->lazy_cs = 1; p->device_handle = d->mtl_device;', '        deck_count(DK_DEFER_COMPUTE);')
    before('    n = InterlockedIncrement(&g_lzlib_dropped);', '    deck_count(DK_RELEASE_LIBRARIES);')
    before('    LONG first_used; LONG64 born_present;', '    LONG64 deck_ready; volatile LONG64 deck_bound;')
    qi = 'hr = pso_QI((ID3D12PipelineState *)p, riid, out);'
    swap(qi, 'p->deck_ready = mad_qpc(); ' + qi, 5)
    after('    if (c) c->u.pso = (struct mad_pso *)pso;', '''    if (c && c->u.pso) {
        struct mad_pso *p = c->u.pso;
        if ((p->is_compute ? (p->lazy_cs && !p->cps) : (p->lazy && !p->rps)) &&
            !__atomic_load_n(&p->deck_bound, __ATOMIC_RELAXED))
            InterlockedCompareExchange64(&p->deck_bound, mad_qpc(), 0);
    }''')
    # Bind-to-builder lead is a scheduling opportunity, not a delay to add.
    for test in ('!p->rps && p->lazy', '!p->cps && p->lazy_cs'):
        after('    if (' + test + ') {',
              '        deck_lead(p->deck_ready, __atomic_load_n(&p->deck_bound, __ATOMIC_ACQUIRE), p->is_compute);')
    # Measure the Metal entry points inside the lazy build. A stage reload can
    # dominate it even when Metal already has the finished pipeline.
    render = '            built = mad_new_render_pipeline(p->device_handle, &p->rp, p->has_vd ? &p->vd : NULL, &err, p->vs_name);'
    swap(render, '        {\n            LONG64 deck_metal = mad_qpc();\n' + render +
         '\n            deck_span(DECK_METAL_RENDER, deck_metal, built != 0);\n        }')
    if '#define MAD_PSO_HAVE_EXTRA 1' in source:
        extra = ('                built = ex ? mad_new_render_pipeline(p->device_handle, &ex->rp, '
                 'p->has_vd ? &ex->vd : NULL, &err, p->vs_name) : 0;')
        swap(extra, '                LONG64 deck_metal = mad_qpc();\n' + extra +
             '\n                deck_span(DECK_METAL_RENDER, deck_metal, built != 0);')
    compute = '            p->cps = MTLDevice_newComputePipelineState(p->device_handle, &ci, &err);'
    swap(compute, '            LONG64 deck_metal = mad_qpc();\n' + compute +
         '\n            deck_span(DECK_METAL_COMPUTE, deck_metal, p->cps != 0);')
    lock = '    AcquireSRWLockExclusive(&p->rlock);'
    swap(lock, '    LONG64 deck_w = mad_qpc();\n' + lock + '\n    deck_span(DECK_PSO_LOCK, deck_w, 0);', 2)
    before('        InterlockedExchangeAdd64(&g_pt_realize,',
           '        deck_span(DECK_GRAPHICS, t0, p->rps != 0);')
    after('    if (!p->cps && p->lazy_cs) {', '        LONG64 deck_compute = mad_qpc();')
    after('        if (err) mad_log_nserror("compute pipeline", err);',
          '        deck_span(DECK_COMPUTE, deck_compute, p->cps != 0);')
    for indent, call, kind, member in [
        (12, 'p->rps = mad_new_render_pipeline(d->mtl_device, &rp,', 'EAGER_GRAPHICS', 'rps'),
        (4, 'p->cps = MTLDevice_newComputePipelineState(d->mtl_device,', 'EAGER_COMPUTE', 'cps'),
    ]:
        pad = ' ' * indent
        original, = (line for line in source.splitlines() if line.startswith(pad + call))
        swap(original, pad + 'LONG64 deck_eager = mad_qpc();\n' + original + '\n' +
             pad + f'deck_span(DECK_{kind}, deck_eager, p->{member} != 0);')
    before('        static SRWLOCK serial = SRWLOCK_INIT;', '        LONG64 deck_batch = mad_qpc();')
    before('        InterlockedExchangeAdd(&g_prebuilt, n);', '        deck_span(DECK_PREBUILD, deck_batch, n);')
    before('\n    rps = MTLDevice_newRenderPipelineStateVD(p->device_handle,',
           '\n    LONG64 deck_stride = mad_qpc();')
    before('    if (!rps) {\n        if (said++ < 8) d3d12_log("[madeira-d3d12] stride variant failed',
           '    deck_span(DECK_STRIDE, deck_stride, rps != 0);')
    after('static int mad_lzlib_restore(struct mad_pso *p) {', '    LONG64 deck_lz = mad_qpc();')
    swap('\n    if (!mad_sc_read_file(key, &blob, &size)) return 0;', '''
    LONG64 deck_read = mad_qpc();
    int deck_loaded = mad_sc_read_file(key, &blob, &size);
    deck_span(DECK_READ, deck_read, deck_loaded);
    if (!deck_loaded) return 0;''')
    before('    dd = DispatchData_alloc_init((uint64_t)(uintptr_t)(blob + sizeof h),',
           '    LONG64 deck_newlib = mad_qpc();')
    after('    if (err) mad_log_nserror("library (pso-lazy-libs)", err);',
          '    deck_span(DECK_RELOAD, deck_newlib, lib != 0);')
    for counter, success, pad in [('failed', 0, '        '), ('restored', 1, '    ')]:
        before(pad + f'n = InterlockedIncrement(&g_lzlib_{counter});',
               pad + f'deck_span(DECK_RESTORE, deck_lz, {success});')
    after('    mad_ir_convert_cached_impl(a);', '    deck_span(DECK_CONVERT, t0, 1);')
    before('    InterlockedExchangeAdd64(&g_pt_lib,', '    deck_span(DECK_LIBRARY, lib_t0, 1);')
    before('    struct mad_queue *ml1021_q = (struct mad_queue *)This;', '    LONG64 deck_replay = mad_qpc();')
    before('    if (ml1021_q) EnterCriticalSection(&ml1021_q->submit_lock);',
           '    LONG64 deck_lock = mad_qpc();')
    before('    if (rs) mad_rs_step(RS_LOCK, &rs_t);', '    deck_span(DECK_LOCK, deck_lock, 0);')
    after('    if (ml1049_pool) NSObject_release(ml1049_pool);', '    deck_span(DECK_REPLAY, deck_replay, count);')
    # A context switch elsewhere in Wine is not evidence that command-list reuse blocked.
    # Keep the normal thresholds for the baseline and fallback. The optional
    # experiment parks only after the short spin and wakes on the last replay.
    if has_daily_reset_wait:
        for anchor in (
            '    volatile LONG deck_reset_waiters;',
            '    deck_prepare_reset();',
            '    if (__atomic_load_n(&l->inflight, __ATOMIC_ACQUIRE)) mad_list_wait_idle(l);',
            '    while (__atomic_load_n(&l->inflight, __ATOMIC_ACQUIRE)) {',
            '                deck_complete_reset(&jl->inflight, &jl->deck_reset_waiters);',
        ):
            if source.count(anchor) != 1:
                raise ValueError('D3D12 daily ResetWait anchor changed: ' + anchor)
        pauses = '''        if (++spins < 256) YieldProcessor();
        else if (spins == 256 && deck_try_park(&l->inflight, &l->deck_reset_waiters)) break;
        else if (spins < 4096) Sleep(0);
        else Sleep(1);'''
        swap(pauses, pauses.replace('Sleep(', 'deck_reset_pause('))
    else:
        before('    UINT64 sub_tick;          /* ml1437', '    volatile LONG deck_reset_waiters;')
        after('    mad_quiet_log_init();   /* madeira-bcd quiet-log */', '    deck_prepare_reset();')
        swap('    if (l->inflight) mad_list_wait_idle(l);',
             '    if (__atomic_load_n(&l->inflight, __ATOMIC_ACQUIRE)) mad_list_wait_idle(l);')
        swap('    while (l->inflight) {', '    while (__atomic_load_n(&l->inflight, __ATOMIC_ACQUIRE)) {')
        swap('                InterlockedDecrement(&jl->inflight);',
             '                deck_complete_reset(&jl->inflight, &jl->deck_reset_waiters);')
        pauses = '''        if (++spins < 256) YieldProcessor();
        else if (spins < 4096) Sleep(0);
        else Sleep(1);'''
        swap(pauses, pauses.replace('Sleep(', 'deck_reset_pause(').replace(
            '        else if (spins < 4096)',
            '        else if (spins == 256 && deck_try_park(&l->inflight, &l->deck_reset_waiters)) break;\n'
            '        else if (spins < 4096)'))
    after('    InterlockedExchangeAdd64(&g_perf_resetwait_ticks, t1.QuadPart - t0.QuadPart);',
          '    deck_event(DECK_RESET_WAIT, t0.QuadPart, t1.QuadPart, spins, 0);')
    after('struct mad_subjob {', '    LONG64 deck_queued;')
    after('static void mad_sub_enqueue(struct mad_queue *q, struct mad_subjob *j) {',
          '    j->deck_queued = mad_qpc();')
    before('        while (!q->sub_head && !q->sub_quit) SleepConditionVariableCS(',
           '        LONG64 deck_empty = q->sub_head ? 0 : mad_qpc();')
    before('        q->diag_since = mad_tick(); q->diag_step = 0; q->diag_job = j->kind;',
           '''        if (deck_empty) deck_event(DECK_STARVED, deck_empty, t0.QuadPart, j->kind, 0);
        if (j->kind == MAD_SUB_ECL || j->kind == MAD_SUB_PRESENT)
            deck_event(DECK_QUEUED, j->deck_queued, t0.QuadPart, j->kind, 0);''')
    after('            LONG64 tk = mad_qpc(), d = tk - t0.QuadPart;',
          '''            if (j->kind == MAD_SUB_WAIT || j->kind == MAD_SUB_SIGNAL)
                deck_event(DECK_FENCE, t0.QuadPart, tk, j->kind, 0);''')
    after('    InterlockedExchangeAdd64(&g_perf_ecl_ticks, t1.QuadPart - t0.QuadPart);',
          '    deck_event(DECK_EXECUTE, t0.QuadPart, t1.QuadPart, count, 0);')
    after('        if (e0 > s0) g_perf_gpu_union += e0 - s0;',
          '        if (e0 > s0 && e0 - s0 < 60.0) InterlockedExchangeAdd64(&deck_gpu_ns, (LONG64)((e0 - s0) * 1e9));')
    after('static void mad_present_run(struct mad_swapchain *s, UINT idx, const DeckHDRState *hdr) {',
          '    LONG64 deck_present = mad_qpc();')
    after('    mad_perf_present();   /* ml1108 */', '    deck_frame(deck_present, (UINT)s->presents);')
    after('    InterlockedExchangeAdd64(&g_perf_present_ticks, t1.QuadPart - t0.QuadPart);',
          '    if (!(flags & DXGI_PRESENT_TEST)) deck_event(DECK_GUEST, t0.QuadPart, t1.QuadPart, 0, 0);')
    for tally, kind, start in [('cap', 'CAP', 't0'), ('flush', 'FLUSH', 'tf'), ('lat', 'LATENCY', 'tl'),
                               ('draw', 'DRAWABLE', 'td'), ('cmt', 'COMMIT', 'tc')]:
        key = f'InterlockedExchangeAdd64(&g_xp.t_{tally}, mad_qpc() - {start});'
        swap(key, key + f' deck_span(DECK_{kind}, {start}, 0);', 2 if tally == 'lat' else 1)
    return source


def install(native):
    path = native / 'madeira-d3d12/src/pe/madeira_d3d12.c'
    text = instrument(path.read_text())
    shutil.copyfile(Path(__file__).with_name('FrameProbe.h'), path.with_name('FrameProbe.h'))
    shared = Path(__file__).resolve().parents[2] / 'Runtime/Graphics/DeckResetWait.h'
    if '#include "DeckResetWait.h"' in text:
        if not path.with_name('DeckResetWait.h').exists():
            shutil.copyfile(shared, path.with_name('DeckResetWait.h'))
    else:
        shutil.copyfile(shared, path.with_name('ResetWait.h'))
    path.write_text(text)
