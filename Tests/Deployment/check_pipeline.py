#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Race multiple real PSO recorders against replay with deterministic Metal stubs."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('native', type=Path)
parser.add_argument('--tsan', action='store_true')
parser.add_argument('--trial', action='store_true')
parser.add_argument('--metal', action='store_true',
                    help='Also exercise experimental library reuse on a physical Mac GPU.')
args = parser.parse_args()
if args.metal and not args.trial:
    parser.error('--metal requires --trial')
root = Path(__file__).resolve().parents[2]
target = Path('madeira-d3d12/src/pe/madeira_d3d12.c')
source = (args.native / target).read_text()
sys.path.insert(0, str(root / 'Tools/Build'))
import frame_probe
if args.trial and 'deck_record_ahead' not in source:
    import device
    with tempfile.TemporaryDirectory(prefix='ideck-trial-') as folder:
        sample = Path(folder) / target
        sample.parent.mkdir(parents=True)
        sample.write_text(source)
        device.install_pipeline_trial(folder)
        source = sample.read_text()
# Measure normal and experimental builds at identical boundaries.
measured = frame_probe.instrument(source)
assert measured.count('deck_reset_pause(0);') == measured.count('deck_reset_pause(1);') == 1
assert measured.count('deck_event(DECK_RESET_WAIT,') == 1
assert 'deck_reset_pause' not in source
if '#include "DeckResetWait.h"' in source:
    assert source.count('deck_reset_waiters') == 3
    assert measured.count('deck_event(DECK_RESET_PARK,') == 1
else:
    assert 'deck_reset_waiters' not in source
assert measured.count('deck_try_park(&l->inflight, &l->deck_reset_waiters)') == 1
completion = 'deck_complete_reset(&jl->inflight, &jl->deck_reset_waiters);'
assert measured.count(completion) == 1
assert measured.index(completion) < measured.index('list_Release((ID3D12GraphicsCommandList *)jl);')
assert measured.count('deck_lead(p->deck_ready,') == 2
assert measured.count('deck_span(DECK_METAL_') == 2
assert measured.count('p->deck_ready = mad_qpc()') == 5
fields = source.split('struct mad_pso {', 1)[1].split('\n};', 1)[0]
atomic = re.findall(r'^    _Atomic (?:obj_handle_t|int) (?:rps|cps|lazy|lazy_cs);', fields, re.M)
assert len(atomic) == 4, 'Fast-path reads need synchronized PSO publication'
begin = source.index('static volatile LONG g_pso_lazy_built,')
end = source.index('/* ml878: pipeline variant for the strides', begin)
bind = source.rindex('static void STDMETHODCALLTYPE list_SetPipelineState(')
body = source[begin:end] + source[bind:source.index('\n}', bind) + 2]
has_ahead = 'deck_record_ahead' in body
if args.trial:
    assert has_ahead
assert body.index('AcquireSRWLockExclusive(&serial);') < body.index('mad_prebuild_start();')
with tempfile.TemporaryDirectory(prefix='ideck-pso-') as scratch:
    temp = Path(scratch)
    (temp / 'state.h').write_text('\n'.join(atomic) + '\n')
    (temp / 'builders.h').write_text(body + '\n')
    exe = temp / 'check'
    sanitizer = 'thread' if args.tsan else 'address,undefined'
    # Exercise the exact worker, Reset and Release storage code in this build.
    def section(start, stop):
        index = source.index(start)
        return source[index:source.index(stop, index)]

    snapshot = section('struct mad_list {', '\n};') + '\n};\n'
    snapshot += section('static void mad_list_recycle_snap(struct mad_list *s);', 'static void mad_list_wait_idle(')
    snapshot += section('static HRESULT STDMETHODCALLTYPE list_Reset(', 'static D3D12_COMMAND_LIST_TYPE STDMETHODCALLTYPE list_GetType(')
    snapshot += section('static SRWLOCK g_snap_lock = ', 'static void mad_sub_enqueue(')
    (temp / 'Snapshot.h').write_text(snapshot)
    pe = (args.native / target).parent
    flags = ['-DDECK_COMPACT'] if 'struct ideck_cmd_pool extra;' in snapshot else []
    subprocess.run(['xcrun', 'clang', '-std=gnu11', '-Wall', '-Werror', '-pthread', '-O1', '-g',
                    '-fsanitize=' + sanitizer, '-fno-sanitize-recover=all', '-I', temp, '-I', pe, *flags,
                    root / 'Tests/Graphics/Snapshot.c', '-o', temp / 'snapshot'], check=True)
    subprocess.run([temp / 'snapshot'], check=True, timeout=30)
    gate = temp / 'reset-wait'
    subprocess.run(['xcrun', 'clang', '-std=c11', '-Wall', '-Wextra', '-Werror', '-pthread', '-O1', '-g',
                    '-fsanitize=' + sanitizer, '-fno-sanitize-recover=all',
                    root / 'Tests/Runtime/ResetWait.c', '-o', gate], check=True)
    subprocess.run([gate], check=True, timeout=30)
    subprocess.run(['xcrun', 'clang', '-std=c11', '-fblocks', '-pthread', '-O1', '-g',
                    '-fsanitize=' + sanitizer, '-fno-sanitize-recover=all', '-I', temp,
                    root / 'Tests/Runtime/Pipeline.c', '-o', exe], check=True)
    for n in ([0, 1, 2] if has_ahead else [0]):
        for absent in [0, 1]:
            subprocess.run([exe, str(n), str(absent)], check=True, timeout=45)

    if 'mad_should_skip_view_lists' in source:
        def fn_body(sig):
            pos = 0
            while True:
                start = source.index(sig, pos)
                eol = source.index('\n', start)
                if not source[start:eol].rstrip().endswith(';'):
                    return source[start:source.index('\n}', start) + 2]
                pos = eol + 1

        f6_core = 'enum { F6_RENDER, F6_BLIT, F6_COMPUTE };\n' + section('union f6_op {', '/* ml1137: what a STATE-AWARE rule')
        extracted = '\n\n'.join([
            fn_body('static int mad_should_skip_view_lists('),
            fn_body('static void exec_note_write('),
            f6_core,
            fn_body('static int f6_rar_only('),
            fn_body('static void exec_copy_f6_touch('),
            fn_body('static void deck_exec_bcd_fx('),
            fn_body('static int mad_rt_single_layout_policy('),
        ]) + '\n'
        (temp / 'opt_extracted.h').write_text(extracted)
        if 'mad_ring_release_victims(' in source and 'IDECK_RT_SLOT' in source:
            wave3 = '\n\n'.join([
                fn_body('static unsigned mad_ring_pool_limit_for_pressure('),
                fn_body('static void mad_ring_release_victims('),
                fn_body('static int mad_ring_reclaim_retired('),
                fn_body('static unsigned mad_ring_pool_trim('),
                fn_body('static void mad_ring_pool_put_chunks('),
                fn_body('static void mad_ring_release_all('),
                fn_body('static int mad_ring_chunk_get('),
                fn_body('static void mad_ring_retire('),
                fn_body('static void mad_ring_park('),
                fn_body('static void mad_ring_unpark('),
                fn_body('static void mad_ring_pool_put('),
                fn_body('static int mad_pending_cb_ready('),
                fn_body('static unsigned mad_queue_retire_pending('),
                fn_body('static int mad_cmdsig_indirect_fast_ok('),
                fn_body('static int mad_indirect_args_bounds_ok('),
                fn_body('static int exec_indirect_fast_why('),
                fn_body('static int mad_cmd_names('),
                fn_body('static UINT mad_discard_whole('),
                fn_body('static int mad_rts_has_res('),
                fn_body('static int mad_rts_matches_targets('),
                fn_body('static int mad_rp_tbdr_load_dontcare('),
                fn_body('static int mad_rp_tbdr_store_dead('),
                fn_body('static void exec_rp_tbdr_apply_stores('),
            ]) + '\n'
            (temp / 'opt_extracted_wave3.h').write_text(wave3)
        opt_exe = temp / 'd3d12-opt'
        subprocess.run(['xcrun', 'clang', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-pthread', '-O1', '-g',
                        '-fsanitize=' + sanitizer, '-fno-sanitize-recover=all', '-DDECK_OPT_EXTRACTED',
                        '-I', temp, root / 'Tests/Graphics/DeckD3D12OptTest.c', '-o', opt_exe], check=True)
        subprocess.run([opt_exe], check=True, timeout=45)

    if args.metal:
        shared = source[source.index('struct mad_libshare {'):
                        source.index('/* madeira-bcd pso-lazy-libs (bcd.cfg or')]
        stage = source[source.index('static int deck_live_libraries('):
                       source.index('\n}', source.index('static int mad_lzlib_stage(')) + 3]
        (temp / 'libraries.h').write_text(shared + stage)
        (temp / 'stage.metal').write_text("""#include <metal_stdlib>
using namespace metal;
kernel void calc(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i * 3; }
""")
        for command in (['metal', '-c', 'stage.metal', '-o', 'stage.air'],
                        ['metallib', 'stage.air', '-o', 'stage.metallib'],
                        ['clang', '-std=gnu11', '-fno-objc-arc', '-O1', '-g', '-fsanitize=' + sanitizer,
                         '-fno-sanitize-recover=all', '-I', temp, '-framework', 'Foundation',
                         '-framework', 'Metal', root / 'Tests/Runtime/LibraryReuse.m', '-o', 'reuse']):
            subprocess.run(['xcrun', '--sdk', 'macosx', *command], cwd=temp, check=True)
        for mode in range(3):
            subprocess.run([temp / 'reuse', str(mode)], cwd=temp, check=True, timeout=45)
