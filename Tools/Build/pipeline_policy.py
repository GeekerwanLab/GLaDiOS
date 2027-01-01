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


def pe(text):
    text = motion_tiles(upload_copies(text))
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
    anchor = 'static NTSTATUS _madeira_ctl(void *args) {'
    text = change(text, anchor, '#include "DeckPipelineHost.h"\n\n' + anchor)
    anchor = '  case 43:    /* archive runtime status & stats */'
    return change(text, anchor, '''  case DeckPSOCanPrepare:
    a->ret = deck_pso_sample().prepare;
    break;
''' + anchor)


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
