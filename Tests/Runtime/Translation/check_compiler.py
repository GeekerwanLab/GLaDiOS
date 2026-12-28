#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
"""Compare cold translation and published entry maps. Never run the Windows inputs."""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import platform
import random
import re
from statistics import median
import struct
import subprocess
import sys
import tempfile

import check
import check_scalar
import fetch_inputs
import translator

TARGETS = {'x86_64': ('arm64ec', '-x64.exe', 0x8664), 'i686': ('i386', '-x86.exe', 0x14c)}
LIBRARIES = ('libc++.dll', 'libomp.dll', 'libwinpthread-1.dll', 'libunwind.dll')
SEED = 999427


def digest(data):
    return hashlib.sha256(data).hexdigest()


def corpus(files, reader, machine, output, libraries):
    """Preserve section-relative offsets. Deduplicate aliases within each PE."""
    records = {}
    assert 0 < len(files) <= 48
    with output.open('xb') as stream:
        stream.write(struct.pack('<I', len(files)))
        for file in files:
            raw = file.read_bytes()
            pe, = struct.unpack_from('<I', raw, 60)
            magic, cpu, count, opt_size = struct.unpack_from('<4sHH12xH', raw, pe)
            assert magic == b'PE\0\0' and machine == cpu and count > 0, file.name
            first = pe + 24 + opt_size
            name, length, rva, size, start = struct.unpack_from('<8sIIII', raw, first)
            assert name.rstrip(b'\0') == b'.text' and 0 < length <= size and start + size <= len(raw)
            text = raw[start:start + length]
            if libraries:
                report = subprocess.check_output([reader, '--coff-exports', file], text=True)
                symbols = (int(h, 16) for h in re.findall(r'^  RVA: (0[xX][0-9a-fA-F]+)$', report, re.M))
                selected = {address - rva for address in symbols if rva <= address < rva + length}
            else:
                entry, = struct.unpack_from('<I', raw, pe + 24 + 16)
                assert rva <= entry < rva + length
                selected = {entry - rva}
                report = subprocess.check_output([reader, '--symbols', file], text=True)
                for symbol in report.split('  Symbol {')[1:]:
                    if 'Section: .text (1)' in symbol and 'ComplexType: Function (0x2)' in symbol:
                        address = int(re.search(r'^    Value: (\d+)$', symbol, re.M)[1])
                        if 0 <= address < length:
                            selected.add(address)
            assert selected and file.name not in records
            index = struct.pack(f'<{len(selected)}I', *sorted(selected))
            records[file.name] = {'file': digest(raw), 'code': digest(text), 'offsets': digest(index),
                                  'count': len(selected), 'length': length}
            stream.write(struct.pack('<II', len(selected), length))
            stream.write(index)
            stream.write(text)
    return records


def prepare(root, args, kits):
    cache = args.cache.resolve()
    for item, expected in ((fetch_inputs.SOURCE, fetch_inputs.SOURCE_SHA256),
                           (fetch_inputs.MINGW, fetch_inputs.MINGW_SHA256)):
        fetch_inputs._verify(cache / item, expected)
        check.run('/usr/bin/tar', '-xJf', cache / item, '-C', root)
    tools = translator.host_tools(cache / 'KosmicKrisp', root / 'tools')
    stock = root / 'bcd-0.1.1023'
    mingw = root / fetch_inputs.MINGW_DIR
    reader = mingw / 'bin/llvm-readobj'
    inputs = {}
    for arch, (directory, suffix, machine) in TARGETS.items():
        inputs[arch + '-dll'] = corpus([mingw / (arch + '-w64-mingw32/bin') / name for name in LIBRARIES],
                                       reader, machine, root / (arch + '-dll'), True)
        folder = stock / 'app/Madeira' / (directory + '-windows')
        inputs[arch + '-exe'] = corpus(sorted(folder.glob('*' + suffix)), reader, machine, root / (arch + '-exe'), False)

        wow = arch == 'i686'
        kind = 'wow64' if wow else 'arm64ec'
        for version in ('original', *kits):
            prefix = arch + '-' + version
            source = root / (prefix + '-src')
            build = root / (prefix + '-build')
            check.run(sys.executable, '-B', translator.BASE / 'apply_source.py', stock, '--copy-to', source,
                      *(['--wow'] if wow else []), env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(root)))
            if version != 'original':
                kits[version].apply(source, kind)
            # Apply the same Darwin-only x18 reservation on both sides.
            check.build(source, build, tools, kits.get(version, next(iter(kits.values()))), wow64=wow)
            # Only the experimental modules enable instruction rewrites by default.
            check_scalar.build(build, root / prefix, version in ('previous', 'candidate'),
                               source=Path(__file__).with_suffix('.cpp').resolve())
            if isinstance(kits.get(version), translator.LinkLifetimeKit):
                lifetime = root / (prefix + '-teardown')
                check_scalar.build(build, lifetime, False, source=Path(__file__).with_name('check_links.cpp').resolve())
                check.run(lifetime)
    return inputs


def sample(root, group, version, mode, seed=0):
    program = root / (group.split('-')[0] + '-' + version)
    raw = subprocess.check_output([program, root / group, mode, str(seed)], cwd=root, timeout=45)
    if mode != 'compile':
        return raw
    row = list(map(int, raw.split()))
    assert len(row) == 6 and row[0] > 0 and row[1] > 0 and row[3] >= row[2] and row[4] > 0
    assert row[5] > 0 if version not in ('previous', 'candidate') else row[5] == 0
    return row


def verify(root, inputs, versions):
    proof = {}
    for group, files in inputs.items():
        original = sample(root, group, 'original', 'decode')
        for version in versions[1:]:
            if sample(root, group, version, 'decode') != original:
                raise ValueError(f'{group} decoder output changed in {version}')
        totals = list(map(int, original.splitlines()[-1].split()[1:]))
        assert totals[0] == sum(item['count'] for item in files.values()) and totals[3] == 0
        images = {}
        for seed in (0, 37882, 127, 59984, 12036, 73639):
            # Compare stock to a default-off kit, or the two experimental revisions.
            before = sample(root, group, versions[-2], 'image', seed)
            after = sample(root, group, versions[-1], 'image', seed)
            if before != after:
                raise ValueError(f'{group} JIT output or maps changed at seed {seed}')
            size, = struct.unpack_from('<Q', after)
            code = after[8:size + 8]
            maps = after[size + 8:]
            assert len(code) == size and len(maps) >= 16
            images[seed] = {'bytes': size, 'jit': digest(code), 'maps': digest(maps)}
        proof[group] = {'totals': totals, 'decoded': digest(original), 'images': images}
        print(group, totals[0], 'entries,', totals[2], 'instructions, JIT bytes and maps match', flush=True)
    return proof


def measure(root, inputs, versions, rounds):
    rng = random.Random(SEED)
    orders = list(itertools.permutations(versions))
    jobs = list(itertools.product(inputs, ('sorted', 'shuffled')))
    result = {group + '-' + order: [] for group, order in jobs}
    for i in range(rounds):
        if i % len(orders) == 0:
            # Each version occupies each position equally often.
            plan = {job: rng.sample(orders, len(orders)) for job in jobs}
        for group, order in rng.sample(jobs, len(jobs)):
            seed = rng.randrange(1, 1 << 31) if order == 'shuffled' else 0
            row = {v: sample(root, group, v, 'compile', seed) for v in plan[group, order][i % len(orders)]}
            assert row['original'][2:4] == row[versions[-1]][2:4]
            assert row[versions[-2]][2:] == row[versions[-1]][2:]
            result[group + '-' + order].append([seed, row])
        if (i + 1) % len(orders) == 0:
            print(i + 1, 'of', rounds, flush=True)
    if rounds:
        for name, rows in result.items():
            for before in versions[:-1]:
                saved = median(100 * (1 - obs[versions[-1]][0] / obs[before][0]) for _, obs in rows)
                print(f'{name} CPU time saved vs {before} {saved:+.2f}%')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    fex = parser.add_mutually_exclusive_group(required=True)
    fex.add_argument('--standard-fex', type=Path, metavar='CHECKOUT', help='Compare iv and the standard candidate')
    fex.add_argument('--source-fex', type=Path, metavar='CHECKOUT', help='Compare iv and both experimental versions')
    fex.add_argument('--fex-link-lifetime', type=Path, metavar='CHECKOUT',
                     help='Verify the isolated block link lifetime kit and check its final page releases')
    translator.add_research_options(parser, fex)
    parser.add_argument('--previous-fex', type=Path, help='Earlier experimental kit, required with --source-fex')
    parser.add_argument('--cache', type=Path, default=fetch_inputs.CACHE)
    parser.add_argument('--rounds', type=int, default=0, help='Even count (multiple of six for experiments). Omit for correctness only.')
    parser.add_argument('--results', type=Path, help='Unused JSON path. Only timings and metadata are saved.')
    args = parser.parse_args()
    if not __debug__ or (platform.system(), platform.machine()) != ('Darwin', 'arm64'):
        parser.error('Requires native Python on an Apple silicon Mac, without -O')
    research = translator.research_kit(parser, args)
    if bool(args.source_fex) != bool(args.previous_fex):
        parser.error('--previous-fex must be used together with --source-fex')
    panel = 6 if args.source_fex else 2
    if args.rounds < 0 or args.rounds % panel:
        parser.error(f'--rounds must be a nonnegative multiple of {panel}')
    if args.results and (args.results.exists() or args.results.is_symlink() or not args.results.parent.is_dir()):
        parser.error('Use a new file in an existing directory')
    if args.source_fex:
        kits = {'previous': translator.SourceKit(args.previous_fex), 'candidate': translator.SourceKit(args.source_fex)}
        if (kits['previous'].series_sha256 != translator.PREVIOUS_SERIES_SHA256 or
                kits['candidate'].series_sha256 != translator.SERIES_SHA256):
            parser.error('Provide the previous and candidate source kits in their respective roles')
    elif args.fex_link_lifetime:
        kit = translator.LinkLifetimeKit(args.fex_link_lifetime)
        kits = {kit.profile: kit}
    elif research is not None:
        kits = {research.profile: research}
    else:
        kits = {'standard': translator.SourceKit(args.standard_fex, standard=True)}
    versions = ('original', *kits)
    data = {'rounds': args.rounds, 'seed': SEED, 'inputs': {k: v.series_sha256 for k, v in kits.items()},
            'columns': ['cold_cpu_ns', 'repeat_lookup_cpu_ns', 'entries', 'block_map_size', 'jit_bytes', 'section_lookups']}
    with tempfile.TemporaryDirectory(prefix='gladios-compile-') as folder:
        root = Path(folder).resolve()
        data['files'] = prepare(root, args, kits)
        data['verified'] = verify(root, data['files'], versions)
        data['samples'] = measure(root, data['files'], versions, args.rounds)
    if args.results:
        with args.results.open('x') as stream:
            json.dump(data, stream, allow_nan=False)
            stream.write('\n')


if __name__ == '__main__':
    main()
