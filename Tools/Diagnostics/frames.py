#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Measure Present-to-Present intervals from an GLaDiOS --frame-probe build."""
import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
import csv
import json
import math
from pathlib import Path
from statistics import mean, median
import struct

ROW = struct.Struct('<qqIIII')
NAMES = (' INVALID CLOCK PRESENT GUEST REPLAY PREBUILD GRAPHICS COMPUTE STRIDE RESTORE CONVERT'
         ' LIBRARY FLUSH LATENCY DRAWABLE COMMIT GPU_RETIRED WRITE LOST LOCK CAP PSO_LOCK'
         ' EAGER_GRAPHICS EAGER_COMPUTE STARVED QUEUED FENCE EXECUTE LEAD READ RELOAD'
         ' METAL_RENDER METAL_COMPUTE CACHE RESET_WAIT RESET_YIELD RESET_SLEEP RESET_PARK PIPELINE_CALLS').split()
PIPELINE_METRICS = ('create_library store load_graphics load_compute load_stream serialize cached_blob'
                    ' defer_graphics defer_compute release_libraries').split()
RESET = ('RESET_WAIT', 'RESET_YIELD', 'RESET_SLEEP')
PARK = ('RESET_PARK',)
FIRST = {'GRAPHICS', 'COMPUTE', 'STRIDE', 'RESTORE', 'PREBUILD', 'PSO_LOCK'}
CREATE = {'LIBRARY', 'CONVERT', 'EAGER_GRAPHICS', 'EAGER_COMPUTE'}
PIPELINE = FIRST | CREATE | {'METAL_RENDER', 'METAL_COMPUTE', 'READ', 'RELOAD'}
SUBMIT = {'PRESENT', 'REPLAY', 'LOCK', 'FLUSH', 'DRAWABLE', 'COMMIT', 'LATENCY', 'STARVED', 'FENCE'} | FIRST
STAGES = ('PRESENT GUEST REPLAY LOCK PREBUILD GRAPHICS COMPUTE STRIDE RESTORE PSO_LOCK'
          ' CONVERT LIBRARY EAGER_GRAPHICS EAGER_COMPUTE FLUSH LATENCY DRAWABLE COMMIT WRITE CAP'
          ' STARVED QUEUED FENCE EXECUTE READ RELOAD METAL_RENDER METAL_COMPUTE').split()


def union(intervals):
    """Elapsed ticks covered by at least one span. Do not add parallel worker time."""
    end = total = 0
    for a, b in sorted(intervals):
        total += max(0, b - max(end, a))
        end = max(end, b)
    return total


def overlap_ticks(left, right):
    """Intersection of two unions, including overlapping calls within a group."""
    if not left or not right:
        return 0
    return union(left) + union(right) - union(left + right)


def rows(data):
    if not data or len(data) > ROW.size * 524288 or len(data) % ROW.size:
        raise ValueError('empty, truncated or oversized trace')
    it = ROW.iter_unpack(data)
    hz, origin, *header = next(it)
    if (header[:2] != [1, 0] or header[2] not in (1, 2, 3, 4, 5) or header[3] != ROW.size or
            not 1000 <= hz <= 10**12 or origin < 0):
        raise ValueError('unsupported clock or format')
    tracks_reset = header[2] >= 2
    parking = header[2] in (3, 5)
    tracks_pipeline = header[2] >= 4
    calls = defaultdict(dict)
    points, spans = [], []
    retired = Counter()
    lost = Counter()
    cache = {}
    lead = []
    for a, b, kind, thread, value, extra in it:
        if a < 0 or a > b or not 2 <= kind < len(NAMES):
            raise ValueError('invalid event')
        key = NAMES[kind]
        if key == 'PIPELINE_CALLS':
            if not tracks_pipeline or thread or a != b or not value or extra >= len(PIPELINE_METRICS):
                raise ValueError('invalid pipeline counter')
            metric = PIPELINE_METRICS[extra]
            if metric in calls[b]:
                raise ValueError('duplicate pipeline counter')
            calls[b][metric] = value
            continue
        if key in RESET and (not tracks_reset or b == a):
            raise ValueError('invalid reset timing event')
        if key in PARK and (not parking or b == a or value > 3):
            raise ValueError('invalid reset wait outcome')
        if extra and key not in {'LEAD', 'CACHE'}:
            raise ValueError('unexpected event payload')
        if key == 'CACHE':
            if a != b or b in cache:
                raise ValueError('ambiguous conversion cache sample')
            cache[b] = (value, extra)
        elif key == 'LOST':
            lost[b] += value
        elif key == 'GPU_RETIRED':
            retired[b] += value
        elif key == 'LEAD':
            lead.append((b, b - a, extra))
        else:
            if key == 'PRESENT':
                points.append((b, thread, value))
            if b > a:
                spans.append((a, b, key, thread, value))
    points.sort()
    if len(points) < 2:
        raise ValueError('need two Present boundaries')
    ends = [p[0] for p in points]
    if calls and not calls.keys() <= set(ends):
        raise ValueError('pipeline counter without a matching Present')
    if cache and not cache.keys() <= set(ends[1:]):
        raise ValueError('conversion cache sample without a matching Present')
    # Events can arrive out of order. Bin by QPC, never by file order.
    spans.sort()
    lead.sort()
    cursor = 0
    pos, active = 0, []
    ms = 1000 / hz
    for i in range(1, len(points)):
        start = ends[i - 1]
        finish, worker, number = points[i]
        if finish <= start or start < origin:
            raise ValueError('ambiguous Present order')
        active = [s for s in active if s[1] > start]
        while pos < len(spans) and spans[pos][0] < finish:
            if spans[pos][1] > start:
                active.append(spans[pos])
            pos += 1
        groups = defaultdict(list)
        counts = Counter()
        times, ages = [], []
        while cursor < len(lead) and lead[cursor][0] <= finish:
            if lead[cursor][0] > start:
                times.append(lead[cursor][1] * ms)
                if lead[cursor][2]:
                    ages.append((lead[cursor][2] - 1) / 1000)
            cursor += 1
        for a, b, key, thread, value in active:
            if key in {'STARVED', 'QUEUED', 'FENCE'} and thread != worker:
                continue
            clip = (max(a, start), min(b, finish))
            groups[key].append(clip)
            if key == 'REPLAY':
                # Games may use a separate D3D12 queue for presentation.
                # Classify each slice against the current Present thread.
                groups['replay_present' if thread == worker else 'replay_other'].append(clip)
            if key in FIRST:
                groups['first_wall'].append(clip)
                if thread == worker:
                    groups['first_submit'].append(clip)
            if key in CREATE:
                groups['creation_wall'].append(clip)
            if key in PIPELINE:
                groups['pipeline_wall'].append(clip)
            if key in {'METAL_RENDER', 'METAL_COMPUTE'}:
                groups['metal_wall'].append(clip)
                if thread == worker:
                    groups['metal_submit'].append(clip)
            if key in SUBMIT and thread == worker:
                groups['observed_submit'].append(clip)
            if b <= finish:
                counts[key] += 1
                if key == 'RESET_PARK':
                    counts['timeout'] += bool(value & 1)
                    counts['fallback'] += bool(value & 2)
        hits, misses = cache.get(finish, (0, 0)) if cache else (None, None)
        out = {'frame': number, 'end_s': (finish - origin) / hz, 'ms': (finish - start) * ms,
               'lost': lost[finish], 'discontinuity': int(number != points[i - 1][2] + 1),
               'gpu_retired_ms': retired[finish] / 1000 if finish in retired else None,
               'lead_samples': len(times), 'lead_median_ms': median(times) if times else None,
               'prebind_samples': len(ages), 'prebind_median_ms': median(ages) if ages else None,
               'prebind_ge_10ms': sum(t >= 10 for t in ages), 'prebind_ge_100ms': sum(t >= 100 for t in ages),
               'shader_hits': hits, 'shader_misses': misses,
               'pipeline_calls': calls.get(finish, {}) if tracks_pipeline else None,
               'before_first_present': calls.get(start, {}) if tracks_pipeline and i == 1 else None,
               'new_psos': sum(counts[k] for k in ('GRAPHICS', 'COMPUTE', 'STRIDE'))}
        for stage in ('GRAPHICS', 'COMPUTE', 'STRIDE', 'RESTORE'):
            out[stage.lower() + '_count'] = counts[stage]
        for key in STAGES + ['first_wall', 'first_submit', 'creation_wall', 'observed_submit',
                             'metal_wall', 'metal_submit', 'pipeline_wall', 'replay_present', 'replay_other']:
            out[key.lower() + '_ms'] = union(groups[key]) * ms
        out['starved_other_replay_ms'] = overlap_ticks(groups['STARVED'], groups['replay_other']) * ms
        out['reset_wait_replay_ms'] = (overlap_ticks(groups['RESET_WAIT'], groups['REPLAY']) * ms
                                       if tracks_reset else None)
        out['reset_wait_other_replay_ms'] = (overlap_ticks(groups['RESET_WAIT'], groups['replay_other']) * ms
                                             if tracks_reset else None)
        # The calling thread may be asleep while the submission worker is busy.
        # Report only their measured overlap with an empty worker queue.
        idle = union(groups['STARVED']) if tracks_reset else 0
        for key in RESET + PARK:
            field = key.lower()
            tracked = parking if key in PARK else tracks_reset
            duration = union(groups[key])
            overlap = duration + idle - union(groups[key] + groups['STARVED']) if idle and duration else 0
            out[field + '_ms'] = duration * ms if tracked else None
            out[field + '_starved_ms'] = overlap * ms if tracked else None
        # Attribute a wait's outcome once, to the interval in which it ended.
        for name in ('timeout', 'fallback'):
            out['reset_park_' + name] = counts[name] if parking else None
        out['unobserved_submit_ms'] = max(0., out['ms'] - out['observed_submit_ms'])
        yield out


def summarize(frames, top=12):
    if not frames:
        raise ValueError('no complete intervals selected')
    times = sorted(x['ms'] for x in frames)
    threshold = max(50., 2 * median(times))
    slow = [x for x in frames if x['ms'] >= threshold]
    valid = [x for x in slow if not (x['discontinuity'] or x['lost'])]

    def stats(name):
        values = sorted(x[name] for x in frames)
        return {'median': median(values), 'p95': values[math.ceil(.95 * len(values)) - 1],
                'p99': values[math.ceil(.99 * len(values)) - 1], 'max': values[-1]}

    def total(group, key):
        return sum(x[key] for x in group)

    def overlap(group):
        # A shader read can nest in a library restore and workers run in
        # parallel. Count the union once, without inferring a dependency.
        complete = [x for x in group if not (x['lost'] or x['discontinuity'])]
        clear = [x['ms'] for x in complete if x['pipeline_wall_ms'] == 0]
        return {'complete': len(complete), 'excluded': len(group) - len(complete),
                'interval_ms': total(complete, 'ms'),
                'work_ms': total(complete, 'pipeline_wall_ms'),
                'without_work': len(clear), 'max_without_work_ms': max(clear, default=None)}

    def metrics(field):
        selected = [x[field] for x in frames if x.get(field) is not None]
        if not selected or (field == 'pipeline_calls' and len(selected) != len(frames)):
            return None
        return {k: sum(sample.get(k, 0) for sample in selected) for k in PIPELINE_METRICS}

    measured = frames[0]['shader_hits'] is not None
    reset = all(x.get('reset_wait_ms') is not None for x in frames)
    parking = all(x.get('reset_park_ms') is not None for x in frames)
    waits = RESET + PARK if parking else RESET

    def replay(group):
        complete = [x for x in group if not (x['lost'] or x['discontinuity'])]
        fields = ('ms', 'replay_ms', 'replay_present_ms', 'replay_other_ms',
                  'starved_ms', 'starved_other_replay_ms')
        reset_fields = ('reset_wait_ms', 'reset_wait_replay_ms', 'reset_wait_other_replay_ms')
        return {'complete': len(complete), 'excluded': len(group) - len(complete),
                **{k: total(complete, k) for k in fields},
                **{k: total(complete, k) if reset else None for k in reset_fields}}

    groups = {'all': frames, 'slow': slow,
              **{f'over_{t}ms': [x for x in frames if x['ms'] > t] for t in (50, 100)}}
    return {'intervals': len(frames), 'fps_present': 1000 * len(frames) / sum(times),
            'dropped_events': total(frames, 'lost'), 'discontinuities': total(frames, 'discontinuity'),
            'frame_ms': stats('ms'), 'probe_write_ms': stats('write_ms'),
            'slowest_percent_mean_ms': mean(times[-math.ceil(len(times) / 100):]),
            'replay_overlap': {name: replay(group) for name, group in groups.items()},
            'pipeline_overlap': {name: overlap(group) for name, group in groups.items()},
            'over_ms': {str(t): len(times) - bisect_right(times, t) for t in (50, 100, 250, 500)},
            'slow_threshold_ms': threshold, 'slow_count': len(slow), 'slow_complete': len(valid),
            'pipeline_calls': metrics('pipeline_calls'),
            'before_first_present': metrics('before_first_present'),
            'pipeline_events': {k: total(frames, k + '_count') for k in ('graphics', 'compute', 'stride', 'restore')},
            'conversion_cache': ({'hits': total(frames, 'shader_hits'), 'misses': total(frames, 'shader_misses'),
                                  'slow_with_miss': sum(x['shader_misses'] > 0 for x in valid)}
                                 if measured else None),
            'before_first_bind': {k: total(frames, k)
                                  for k in ('prebind_samples', 'prebind_ge_10ms', 'prebind_ge_100ms')},
            'slow_first_submit_majority': sum(x['first_submit_ms'] >= .5 * x['ms'] for x in valid),
            'reset_park': ({key: total(frames, 'reset_park_' + key) for key in ('timeout', 'fallback')}
                           if parking else None),
            'slow_reset_ms': ({name: total(valid, name + '_ms') for key in waits
                               for name in (key.lower(), key.lower() + '_starved')} if reset else None),
            'slow_complete_ms': {key: total(valid, key) for key in
                                 ('ms', 'first_submit_ms', 'first_wall_ms', 'creation_wall_ms',
                                  'restore_ms', 'read_ms', 'reload_ms', 'metal_render_ms', 'metal_compute_ms',
                                  'metal_wall_ms', 'metal_submit_ms', 'latency_ms', 'drawable_ms',
                                  'starved_ms', 'fence_ms', 'guest_ms',
                                  'write_ms', 'unobserved_submit_ms')},
            'longest': sorted(frames, key=lambda x: -x['ms'])[:top]}


def select_window(data, start=0., end=math.inf):
    """Select complete intervals only. Never silently shorten a bounded experiment."""
    if not 0 <= start < end:
        raise ValueError('invalid interval')
    selected = []
    last = None
    for interval in rows(data):
        last = interval['end_s']
        if last - interval['ms'] / 1000 >= start - 1e-9 and last <= end:
            selected.append(interval)
    if last is not None and math.isfinite(end) and end > last + 1e-9:
        raise ValueError(f'requested end {end:g}s exceeds last Present at {last:.6f}s')
    if not selected:
        raise ValueError('no complete intervals selected')
    return selected, {'start_s': selected[0]['end_s'] - selected[0]['ms'] / 1000,
                      'end_s': selected[-1]['end_s'], 'last_present_s': last}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('capture', type=Path)
    p.add_argument('--from-s', type=float, default=0)
    p.add_argument('--to-s', type=float, default=math.inf, help='Require the capture to reach this time')
    p.add_argument('--csv', type=Path, help='Create a new per-interval CSV file')
    p.add_argument('--top', type=int, default=12)
    args = p.parse_args()
    try:
        if not 0 <= args.from_s < args.to_s or not 0 <= args.top <= 100:
            p.error('invalid interval or --top')
        if args.capture.stat().st_size > 524288 * ROW.size:
            p.error('capture exceeds 16 MiB')
        frames, coverage = select_window(args.capture.read_bytes(), args.from_s, args.to_s)
        summary = summarize(frames, args.top)
        summary['coverage'] = coverage
        if args.csv:
            with args.csv.open('x', encoding='utf-8', newline='') as f:
                writer = csv.DictWriter(f, fieldnames=list(frames[0]))
                writer.writeheader()
                for frame in frames:
                    writer.writerow({k: json.dumps(v, separators=(',', ':')) if isinstance(v, dict) else v
                                     for k, v in frame.items()})
        print(json.dumps(summary, indent=2, allow_nan=False))
    except (ValueError, OSError) as exc:
        p.error(str(exc))


if __name__ == '__main__':
    main()
