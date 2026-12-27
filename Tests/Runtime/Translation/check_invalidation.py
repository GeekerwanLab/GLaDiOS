#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise cross-page invalidation on two arm64 macOS FEXCore builds."""
import argparse
import json
from pathlib import Path
import statistics
import subprocess
import tempfile

from check_scalar import build


def check_links(tools, folder, rounds, pair_count):
    columns = ['link_ns', 'invalidate_ns', 'peak_delta_bytes', 'retained_delta_bytes', 'code_bytes']
    samples = {}
    for count in (1, 6):
        pairs = []
        for pair in range(pair_count + 1):
            ab = [None, None]
            for i in (pair % 2, 1 - pair % 2):
                result = subprocess.check_output([tools[i], 'links', str(count), str(rounds)],
                                                 cwd=folder, timeout=30)
                ab[i] = list(map(float, result.split()))
                if len(ab[i]) != len(columns):
                    raise ValueError('Unexpected link test result')
            if pair or not pair_count:
                pairs.append(ab)
        samples[count] = pairs
        print(f'{count} guest context{"s" if count > 1 else ""}, {rounds * 1024} links')
        for name, a, b in zip(columns, zip(*(p[0] for p in pairs)), zip(*(p[1] for p in pairs))):
            print(f'{name:24} {statistics.median(a):12.2f} -> {statistics.median(b):12.2f}')
    return {'columns': columns, 'pair': ['before', 'after'], 'contexts': samples,
            'loops': rounds, 'links_per_round': 1024}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--pairs', type=int, default=0, help='Report paired CPU-time medians after one warm-up')
    parser.add_argument('--standard', action='store_true', help='Require unmodified FXCC output and two-way compatibility')
    parser.add_argument('--results', type=Path, help='Record every matched pair as JSON')
    parser.add_argument('--link-rounds', type=int, default=4, help='Number of 1024-link rewrite cycles per process')
    args = parser.parse_args()
    if not 1 <= args.link_rounds <= 4096:
        parser.error('--link-rounds requires 1 through 4096 rounds')
    if args.pairs < 0:
        parser.error('--pairs cannot be negative')
    if args.results and (not args.pairs or args.results.exists()):
        parser.error('--results requires --pairs > 0 and an unused output path')
    with tempfile.TemporaryDirectory(prefix='gladios-cache-') as folder:
        tools = [Path(folder).resolve() / name for name in ('before', 'after')]
        for directory, target in zip((args.baseline, args.candidate), tools):
            build(directory.resolve(), target, False, source=Path(__file__).with_suffix('.cpp').resolve())
            subprocess.run([target, 'decoder'], cwd=folder, check=True, timeout=15)
        links = check_links(tools, folder, args.link_rounds, args.pairs)
        archives = [exe.with_suffix('.fxcc') for exe in tools]
        for exe, archive in zip(tools, archives):
            subprocess.run([exe, 'write', archive], cwd=folder, check=True, timeout=30)
        a, b = (file.read_bytes() for file in archives)
        version = 2 if args.standard else 0x474C0201
        if (a[:4] != b'FXCC' or a[4:8] != (2).to_bytes(4, 'little') or b[:4] != a[:4]
                or b[4:8] != version.to_bytes(4, 'little') or a[8:] != b[8:]):
            raise ValueError('Unexpected FXCC metadata change')
        for exe in tools:
            for archive in archives:
                if not args.standard and exe == tools[1] and archive == archives[0]:
                    continue
                for action in ('read', 'partial'):
                    subprocess.run([exe, action, archive], cwd=folder, check=True, timeout=30)
        if not args.standard:
            # Only the experimental reader rejects old or truncated headers.
            invalid = Path(folder) / 'invalid.fxcc'
            for data in (a, b[:4] + b'????' + b[8:], b[:8]):
                invalid.write_bytes(data)
                subprocess.run([tools[1], 'reject', invalid], cwd=folder, check=True, timeout=30)
        print('Verified FXCC layout, partial/full rebasing and revision checks.')
        samples = {}
        for count in (1, 6):
            times = [[], []]
            for pair in range(args.pairs + 1):
                for i in (pair % 2, 1 - pair % 2):
                    result = subprocess.check_output([tools[i], str(count)], cwd=folder, timeout=30)
                    if pair:
                        times[i].append(list(map(float, result.split())))
            print(f'Passed with {count} guest context{"s" if count > 1 else ""}, 8192 blocks and 16384 link callbacks.')
            if args.pairs:
                samples[count] = list(zip(*times))
                for label, a, b in zip(('compile', 'empty page', 'invalidate', 'recompile'),
                                       zip(*times[0]), zip(*times[1])):
                    gain = statistics.median(100 * (1 - y / x) for x, y in zip(a, b))
                    print(f'{label:12s} {statistics.median(a):8.1f} -> {statistics.median(b):8.1f} ns ({gain:+.1f}% saved)')

        if args.results:
            args.results.write_text(json.dumps({
                'columns': ['compile_ns', 'empty_page_ns', 'invalidate_ns', 'recompile_ns'],
                'pair': ['before', 'after'], 'contexts': samples, 'links': links,
            }, allow_nan=False))


if __name__ == '__main__':
    main()
