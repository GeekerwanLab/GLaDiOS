# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Compile and compare the baseline and downstream FEX cache on Apple silicon."""
import argparse
from pathlib import Path
import subprocess
import tempfile


def fex_tree(path):
    root = Path(path).resolve(strict=True)
    return root if (root / 'FEXCore').is_dir() else root / 'FEX'


def extract(root, label, standard):
    text = (root / 'FEXCore/Source/Interface/Core/LookupCache.h').read_text()
    allocator = (root / 'FEXCore/include/FEXCore/Utils/AllocatorHooks.h').read_text()
    wow = 'defined(FEX_GUEST_WINDOW)' in text[:text.index('struct LookupCacheBaseLockToken')]

    def section(begin, end):
        start = text.index(begin)
        return text[start:text.index(end, start)]

    def method(signature):
        return section('  ' + signature, '\n  }\n') + '\n  }\n'

    # Only the experimental build replaces the link allocator. Use the
    # same default-resource stand-in on both sides of the standard test.
    links = ('  std::pmr::map<BlockLinkTag, FEXCore::Context::BlockDelinkerFunc> Links;\n'
             '  decltype(Links)* BlockLinks = &Links;')
    definitions = ''
    if label == 'After' and not standard:
        source = (root / 'FEXCore/Source/Interface/Core/LookupCache.cpp').read_text()
        start = source.index('GuestToHostMap::GuestToHostMap()')
        clear = source.index('void GuestToHostMap::ClearCache(')
        links = (section('  class BlockLinkResource ', '  BlockLinksMapType* BlockLinks;')
                 + '  BlockLinksMapType* BlockLinks;\n  GuestToHostMap();\n'
                 + '  void ClearCache(const LookupCacheWriteLockToken&);')
        definitions = (source[start:source.index('\n\n', start)] + '\n'
                       + source[clear:source.index('\n}', clear) + 2])

    start = allocator.index('inline size_t ZeroScrub(')
    pieces = [
        'namespace ' + label + ' {', 'bool BcdFold = true;',
        allocator[start:allocator.index('\n}', start) + 2],
        section('static inline uint64_t BcdLookupIndex(', 'struct LookupCacheBaseLockToken'),
        section('struct alignas(64) BcdSecondary', 'static_assert(offsetof(BcdSecondary'),
        section('struct alignas(64) BcdMembership', 'static_assert(sizeof(BcdMembership)'),
        'struct GuestToHostMap : TestLock {',
        section('  struct BlockLinkTag {', '  // Use a monotonic'),
        links,
        section('  BlockLinksMapType* BlockLinks;', '  GuestToHostMap();').split(';', 1)[1],
        method('const BlockEntry& AddBlockMapping('), method('bool Erase('),
        method('void InvalidateRange('), method('void AddBlockLink('),
        method('bool AddBlockExecutableRange('),
        '};', definitions,
        'struct Local : Tables<GuestToHostMap, BcdMembership, BcdSecondary> {',
        '  using Tables::Tables;',
        method('void InvalidateCache('), method('bool InvalidateCacheRange('),
        method('void AddL1Entry('), '};', '}'
    ]
    if label == 'After':
        flags = (root / 'FEXCore/Source/Interface/IR/Passes/RedundantFlagCalculationElimination.cpp').read_text()
        # LookupCache selects the decoder path by exact type. Keep the older
        # set-based runtime usable as a downstream comparison, too.
        frontend = (root / 'FEXCore/Source/Interface/Core/Frontend.h').read_text()
        if 'DecodedAddresses EntryPoints;' in frontend:
            start = frontend.index('class DecodedAddresses {')
            pieces[:0] = ['namespace FEXCore::Frontend {', frontend[start:frontend.index('\n};', start) + 3],
                          '}', 'using DecoderEntries = FEXCore::Frontend::DecodedAddresses;']
        else:
            pieces.insert(0, 'using DecoderEntries = fextl::set<uint64_t>;')
        pieces += ['namespace Graph {', 'using Ref = void*;',
                   flags[flags.index('struct BlockInfo {'):flags.index('struct ControlFlowGraph {')], '}']
    return wow, '\n'.join(pieces)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('baseline', type=fex_tree, help='Unmodified target-specific FEX tree')
parser.add_argument('downstream', type=fex_tree, help='Matching FEX tree with GLaDiOS patches applied')
parser.add_argument('--sanitize', action='store_true', help='Run with ASan and UBSan')
parser.add_argument('--standard', action='store_true', help='Expect the original cache types and page registration')
args = parser.parse_args()
wow, before = extract(args.baseline, 'Before', args.standard)
kind, after = extract(args.downstream, 'After', args.standard)
if kind != wow:
    parser.error('Compare two trees for the same guest architecture')
flags = ['-O1', '-g', '-fsanitize=address,undefined', '-fno-sanitize-recover=all'] if args.sanitize else ['-O3']
arch = 'FEX_GUEST_WINDOW' if wow else 'ARCHITECTURE_arm64ec'
if args.standard:
    flags.append('-DCHECK_STANDARD=1')
    for file in ('LookupCache.h', 'LookupCache.cpp', 'CodeCache.cpp', 'DiskCache.h', 'DiskCache.cpp'):
        path = Path('FEXCore/Source/Interface/Core') / file
        if (args.baseline / path).read_bytes() != (args.downstream / path).read_bytes():
            raise ValueError('Standard build modified cache source: ' + file)
with tempfile.TemporaryDirectory() as directory:
    out = Path(directory)
    (out / 'cache_methods.h').write_text('#define ' + arch + ' 1\n' + before + '\n' + after + '\n')
    includes = [args.baseline / path for path in ('FEXCore/include', 'External/unordered_dense/include', 'External/fmt/include')]
    binary = out / 'cache'
    subprocess.run(['xcrun', 'clang++', '-std=c++20', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
                    *flags, *(f'-I{path}' for path in includes), '-I', out, Path(__file__).with_name('FEXCache.cpp'),
                    '-o', binary], check=True)
    subprocess.run([binary], check=True)
