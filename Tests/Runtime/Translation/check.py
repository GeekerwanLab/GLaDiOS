#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Build and compare the pinned and downstream translators on an Apple silicon Mac."""
import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / 'Tools/Build'))
import fetch_inputs
import translator


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def build(native, out, tools, kit, *, wow64=False):
    # Reserve x18 for Darwin in the x86-64 host harness. i686 has its own
    # register table, including a pair reserved for the nonzero guest window.
    revision = ('dc6d88ab154a41ac37dfad4a7a88b7e1f85f2d9c' if wow64 else 'e39dea312586b320c04b28f11499e5f9b9cfecb7')
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(native.parent),
               PATH=f'{tools}:/usr/bin:/bin:/usr/sbin:/sbin', PYTHONNOUSERSITE='1', PYTHONDONTWRITEBYTECODE='1')
    kit.apply(native, 'wow64' if wow64 else 'arm64ec', darwin=True)
    run('cmake', '-S', native / 'FEX', '-B', out, '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release',
        '-DCMAKE_OSX_ARCHITECTURES=arm64', '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON',
        '-DCMAKE_C_COMPILER=/usr/bin/clang', '-DCMAKE_CXX_COMPILER=/usr/bin/clang++',
        '-DBUILD_TESTING=OFF', '-DBUILD_THUNKS=OFF', '-DBUILD_FEXCONFIG=OFF', '-DENABLE_FEX_ALLOCATOR=OFF',
        '-DENABLE_CCACHE=OFF', '-DENABLE_ASSERTIONS=OFF', '-DTUNE_CPU=cortex-a78', '-DENABLE_LTO=OFF',
        '-DOVERRIDE_VERSION=', f'-DOVERRIDE_HASH={revision}', f'-DENABLE_GUEST_WINDOW={int(wow64)}', env=env)
    run('cmake', '--build', out, '--target', 'FEXCore', 'FEXCore_Base', 'JemallocLibs', '-j', '8', env=env)


def main():
    if not __debug__ or (platform.system(), platform.machine()) != ('Darwin', 'arm64'):
        raise SystemExit('Requires native Python on Apple silicon, without -O')
    parser = argparse.ArgumentParser(description=__doc__)
    fex = parser.add_mutually_exclusive_group(required=True)
    fex.add_argument('--standard-fex', type=Path, metavar='CHECKOUT', help='Check the standard candidate against iv')
    fex.add_argument('--source-fex', type=Path, metavar='CHECKOUT', help='Check a pinned experimental checkout')
    translator.add_research_options(parser, fex)
    parser.add_argument('--cache', type=Path, default=fetch_inputs.CACHE)
    parser.add_argument('--pairs', type=int, default=0, help='Benchmark paired runs after correctness checks')
    parser.add_argument('--windows-bc', action='store_true', help='Also test Windows x64 BC1–5 in three code generation modes')
    parser.add_argument('--windows-compression', action='store_true', help='Also test Windows x64 texture compressors with two optimization levels')
    parser.add_argument('--wow64', action='store_true', help='Also compile both WoW64 cores and run i686 kernels')
    parser.add_argument('--sanitize', action='store_true', help='Also check the extracted cache methods under ASan and UBSan')
    parser.add_argument('--link-rounds', type=int, default=4, help='Number of 1024-link rewrite cycles per process')
    parser.add_argument('--results', type=Path, help='Write both sets of paired raw results to a new JSON file')
    args = parser.parse_args()
    # Always cover the 32-bit module for experiments with WoW64-specific or shared controls.
    include_wow = args.wow64 or args.variant in ('vector', 'wow64-absolute', 'scalar-mask', 'integer')
    if not 1 <= args.link_rounds <= 4096:
        parser.error('--link-rounds requires 1 through 4096 rounds')
    if args.pairs < 0:
        parser.error('--pairs cannot be negative')
    if args.results and (not args.pairs or args.results.exists() or not args.results.parent.is_dir()):
        parser.error('--results requires --pairs > 0 and an unused path in an existing directory')
    kit = translator.research_kit(parser, args)
    if kit is None:
        kit = translator.SourceKit(args.standard_fex or args.source_fex, standard=args.standard_fex is not None)
    profile = [] if args.source_fex else ['--standard']
    scalar = profile + (['--variant', args.variant] if args.variant else [])
    cache = args.cache.resolve()
    archive = cache / fetch_inputs.SOURCE
    mingw = cache / fetch_inputs.MINGW
    fetch_inputs._verify(archive, fetch_inputs.SOURCE_SHA256)
    fetch_inputs._verify(mingw, fetch_inputs.MINGW_SHA256)
    python = [sys.executable, '-B']
    with tempfile.TemporaryDirectory(prefix='gladios-translation-') as tmp:
        root = Path(tmp).resolve()
        tools = translator.host_tools(cache / 'KosmicKrisp', root / 'tools')
        for path in (archive, mingw):
            run('/usr/bin/tar', '-xJf', path, '-C', root)
        stock, base, after = root / 'bcd-0.1.1023', root / 'base', root / 'after'
        for kind in ('wow64', 'arm64ec'):
            original = base if kind == 'arm64ec' else root / 'wow-base'
            candidate = after if kind == 'arm64ec' else root / 'wow-after'
            run(*python, translator.BASE / 'apply_source.py', stock, '--copy-to', original,
                *(['--wow'] if kind == 'wow64' else []), env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(root)))
            translator.source_tree(base, stock, candidate, kind)
            kit.apply(candidate, kind)
            check = [*python, HERE / 'check_fex_cache.py', original, candidate, *profile]
            run(*check)
            if args.sanitize:
                run(*check, '--sanitize')

        before_build, after_build = root / 'original-build', root / 'downstream-build'
        build(base, before_build, tools, kit)
        build(after, after_build, tools, kit)
        compare = [before_build, after_build]
        pairs = ['--pairs', str(args.pairs)]
        kernels, cache_ops = root / 'kernels.json', root / 'invalidation.json'
        run(*python, HERE / 'check_scalar.py', *compare, root / fetch_inputs.MINGW_DIR / 'bin', '--check-sections', *scalar,
            '--bcdec', stock / 'wine/dlls/d3dx9_36', *pairs, *(['--results', kernels] if args.results else []))
        run(*python, HERE / 'check_invalidation.py', *compare, '--link-rounds', str(args.link_rounds), *pairs, *profile,
            *(['--results', cache_ops] if args.results else []))
        windows = {}
        for enabled, flag, key in ((args.windows_bc, '--windows-bc', 'windows'),
                                   (args.windows_compression, '--windows-compression', 'compression')):
            if enabled:
                windows[key] = root / (key + '.json')
                run(*python, HERE / 'check_scalar.py', *compare, root / fetch_inputs.MINGW_DIR / 'bin', flag, *scalar,
                    '--bcdec', stock / 'wine/dlls/d3dx9_36', *pairs, *(['--results', windows[key]] if args.results else []))
        wow = root / 'wow64.json'
        if include_wow:
            before32, after32 = root / 'wow-original-build', root / 'wow-downstream-build'
            build(root / 'wow-base', before32, tools, kit, wow64=True)
            build(root / 'wow-after', after32, tools, kit, wow64=True)
            run(*python, HERE / 'check_scalar.py', before32, after32, root / fetch_inputs.MINGW_DIR / 'bin', '--wow64', *scalar,
                '--bcdec', stock / 'wine/dlls/d3dx9_36', *pairs, *(['--results', wow] if args.results else []))
        if args.results:
            data = {
                'pairs': args.pairs, 'profile': kit.profile,
                'inputs': {'kit_sha256': kit.series_sha256, 'bcd_sha256': fetch_inputs.SOURCE_SHA256,
                           'mingw_sha256': fetch_inputs.MINGW_SHA256},
                'kernels': json.loads(kernels.read_bytes()),
                'invalidation': json.loads(cache_ops.read_bytes()),
            }
            for key, path in windows.items():
                data[key] = json.loads(path.read_bytes())
            if include_wow:
                data['wow64'] = json.loads(wow.read_bytes())
            with args.results.open('x') as f:
                json.dump(data, f, allow_nan=False)
                f.write('\n')


if __name__ == '__main__':
    main()
