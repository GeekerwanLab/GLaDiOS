#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the PE recording, retirement, fault-injection, and MT stress suites."""
from pathlib import Path
import argparse
import hashlib
import os
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def extract(src, out):
    pe = src / 'madeira-d3d12/src/pe'
    s = (pe / 'madeira_d3d12.c').read_text()

    def segment(start, end):
        if s.count(start) != 1:
            raise ValueError(f'expected a single marker {start}')
        i = s.index(start)
        return s[i:s.index(end, i)]

    def fn(name):
        matches = list(re.finditer(r'^static [^;{}\n]*?\b' + name + r'\([^;{}]*?\) \{', s, re.M))
        if len(matches) != 1:
            raise ValueError(f'expected one definition for {name}, found {len(matches)}')
        i = matches[0].start()
        return s[i:s.index('\n}', i) + 2] + '\n'

    def emit(name, data):
        (out / name).write_text(data)
        print(hashlib.sha256(data.encode()).hexdigest(), name, flush=True)

    emit('DeckM4Lifetime.h', (pe / 'DeckM4Lifetime.h').read_text())
    emit('requests.inc', segment('#define MAD_MTL4_VENC_TAG', 'static volatile LONG g_mtl4_any_active'))
    emit(
        'logic.inc',
        ''.join(
            fn(name)
            for name in [
                'mad_mtl4_rec_reset',
                'mad_mtl4_rec_free',
                'mad_mtl4_rec_alloc',
                'mad_mtl4_rec_open',
                'mad_mtl4_rec_push',
                'mad_mtl4_trip_fault',
                'mad_mtl4_query_feedback',
            ]
        )
        + '#include "DeckM4Lifetime.h"\n'
        + ''.join(
            fn(name)
            for name in [
                'mad_es_release_ex',
                'mad_mtl4_defer_free',
                'mad_mtl4_rec_retain_def',
                'mad_batch_cb',
                'mad_gpu_completed',
            ]
        )
        + segment('static LONG64 mad_mtl4_sync_open_mtl3(', 'static int mad_mtl4_ieq_len(')
        + segment('static int mad_m4_watch_m3(struct mad_queue *q, obj_handle_t cb) {', 'static void mad_exec_list(')
        + fn('mad_queue_flush'),
    )
    emit(
        'extra.inc',
        ''.join(
            fn(name)
            for name in [
                'mad_mtl4_fx_fill_key',
                'deck_exec_bcd_fx_mtl4',
                'deck_exec_bcd_fx',
                'ideck_benchmark_boundary',
                'mad_mtl4_list_eligible_ex',
                'mad_mtl4_list_eligible',
                'mad_mtl4_pega_cost_ok_ex',
                'mad_mtl4_pega_cost_ok',
                'mad_signal_run',
                'device_GetDeviceRemovedReason',
            ]
        ),
    )
    emit(
        'm2_real.inc',
        ''.join(
            fn(name)
            for name in [
                'mad_mtl4_wmt_op_ok',
                'mad_mtl4_pso_needs_mtl3',
                'mad_mtl4_fx_frame_supported',
                'mad_mtl4_cmd_needs_mtl3_state_d',
                'exec_rp_late_store_mtl4',
                'mad_mtl4_hw_ts_on',
                'mad_mtl4_exec_query_end_hw',
                'mad_mtl4_exec_query_resolve_hw',
                'mad_m4_replay_ts_fallback',
                'exec_rp_tail_plain',
                'mad_rp_next',
                'mad_list_add_m4_score',
            ]
        ),
    )
    emit(
        'list_push_switch.inc',
        segment(
            '    switch (kind) {\n    case MC_DRAW: case MC_DRAW_INDEXED:',
            '    return c;\n}',
        ),
    )
    emit('run.inc', fn('mad_ecl_run'))
    emit('handoff.inc', segment('        if (m4_mode && m4_eb) {', '        if (q->xess.motion) ideck_xess_writes('))
    emit(
        'bench_m4.inc',
        segment(
            '            if (m4_mode && !m4_in_mtl3 && m4_eb && q->vis && q->vis->has_timestamp) {',
            '            exec_draw(&e, c);',
        ),
    )
    assert 'mad_mtl4_release_deferred(' not in s
    assert 'mad_mtl4_replay_to_mtl3(' not in s
    assert s.count('mad_m4_finish(q,') == 5
    assert s.count('if (type == D3D12_QUERY_TYPE_TIMESTAMP && !mad_mtl4_ts_native_on()) l->flags |= MAD_LIST_HAS_M3_EDGE;') == 2
    list_push_sw = (out / 'list_push_switch.inc').read_text()
    assert 'MC_QUERY_END' not in list_push_sw and 'MC_QUERY_RESOLVE' not in list_push_sw


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('src', type=Path)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--mode', choices=('asan', 'tsan', 'fast'), default='asan')
    parser.add_argument('--suite', choices=('all', 'unit', 'mt'), default='all')
    parser.add_argument('--emit-only', action='store_true')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='metal4-pe-') as tmp:
        out = (args.out or Path(tmp)).resolve()
        out.mkdir(exist_ok=True, parents=True)
        extract(args.src.resolve(), out)
        if args.emit_only:
            return
        flags = {
            'asan': ['-O1', '-g', '-fsanitize=address,undefined', '-fno-sanitize-recover=all'],
            'tsan': ['-O1', '-g', '-fsanitize=thread'],
            'fast': ['-O2'],
        }[args.mode]
        env = dict(os.environ, TSAN_OPTIONS='halt_on_error=1:second_deadlock_stack=1')
        if args.suite in ('all', 'unit'):
            subprocess.run(
                [
                    'xcrun', '--sdk', 'macosx', 'clang', '-std=c11',
                    '-Wall', '-Wextra', '-Werror',
                    '-I', str(out), *flags, str(HERE / 'test.c'),
                    '-o', str(out / 'pe-test'),
                ],
                check=True,
            )
            subprocess.run([str(out / 'pe-test')], check=True, timeout=120, env=env)
        if args.suite in ('all', 'mt'):
            subprocess.run(
                [
                    'xcrun', '--sdk', 'macosx', 'clang', '-std=c11',
                    '-Wall', '-Wextra', '-Werror', '-pthread',
                    '-I', str(out), *flags, str(HERE / 'mt_stress.c'),
                    '-o', str(out / 'pe-mt-stress'),
                ],
                check=True,
            )
            subprocess.run([str(out / 'pe-mt-stress')], check=True, timeout=180, env=env)
            neg = subprocess.run(
                [str(out / 'pe-mt-stress'), '--neg-control'],
                capture_output=True,
                text=True,
                timeout=60,
                env=env,
            )
            if neg.returncode != 42 or 'NEG_CONTROL_CAUGHT' not in neg.stdout:
                raise RuntimeError(
                    f'mt_stress --neg-control failed: rc={neg.returncode} '
                    f'stdout={neg.stdout!r} stderr={neg.stderr!r}'
                )
            print('PASS mt_neg_control rc=42 detected=1', flush=True)


if __name__ == '__main__':
    run()
