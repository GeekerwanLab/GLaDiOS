# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Hot-loop checks for locally compiled freestanding Windows x64 texture compression and decoding."""
import ctypes
import json
from pathlib import Path
import struct
import subprocess
from statistics import median

import benchmark

DECODE_COUNT = 1 << 19
ENCODE_COUNT = 1 << 16


def sections(path):
    """Preserve the relative positions of code and constants in our two-section test image."""
    image = path.read_bytes()
    start, = struct.unpack_from('<I', image, 60)
    magic, cpu, n, size = struct.unpack_from('<4sHH12xH', image, start)
    if magic != b'PE\0\0' or cpu != 0x8664 or n not in (1, 2):
        raise ValueError('Unexpected Windows test image')
    opt = start + 24
    entry, = struct.unpack_from('<I', image, opt + 16)
    for index in (1, 5):  # import table and base relocations
        if struct.unpack_from('<II', image, opt + 112 + 8 * index) != (0, 0):
            raise ValueError('Windows kernel needs a loader')
    data = bytearray()
    for i in range(n):
        name, length, addr, raw, offset = struct.unpack_from('<8sIIII', image, opt + size + 40*i)
        if (name.rstrip(b'\0') != (b'.text', b'.rdata')[i] or addr < entry + len(data)
                or addr + length > entry + 16384 or length > raw or offset + raw > len(image)):
            raise ValueError('Unexpected kernel layout')
        if i == 0:
            if addr != entry:
                raise ValueError('Function does not start at entry')
            text_size = length
        data.extend(bytes(addr - entry - len(data)))
        data.extend(image[offset:offset + length])
    return bytes(data), text_size


def compile_windows(folder, mingw, include, encode):
    cases, text_sizes, reference = {}, {}, {}
    values = (ctypes.c_uint32 * 16384)()
    seed = 0xd74d2ace
    for i in range(len(values)):
        seed ^= (seed << 13) & 0xffffffff
        seed ^= seed >> 17
        seed ^= (seed << 5) & 0xffffffff
        values[i] = seed
    if encode:
        kernels = ('alpha', 'bc4', 'bc5', 'color1', 'color3', 'color1H', 'color3H')
        build, levels, count = '-ffunction-sections', ('O2', 'Os'), ENCODE_COUNT
        # Put the caller first, ahead of any helpers outlined by Clang.
        (folder / 'order.txt').write_text('guest\n')
        order = ['/opt:ref', '/order:@order.txt']
    else:
        kernels = ('bc1', 'bc2', 'bc3', 'bc4', 'bc5')
        build, levels, count = '-ffreestanding', ('O2', 'O3', 'Os'), DECODE_COUNT
        order = []
    for index, kernel in enumerate(kernels):
        mode = f'-DENCODE={index}' if encode else '-DDECODE=bcdec_' + kernel
        flags = ['-ffp-contract=off', '-fno-strict-aliasing', mode,
                 '-I', include.resolve(), Path(__file__).with_name('WindowsBC.c').resolve()]
        lib = folder / (kernel + '.dylib')
        subprocess.run(['xcrun', 'clang', '-O2', '-dynamiclib', '-DHOST', *flags, '-o', lib], check=True)
        native = ctypes.CDLL(str(lib)).reference
        native.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64]
        native.restype = None
        expected = (ctypes.c_uint32 * len(values))()
        native(values, expected, benchmark.SEED, count)
        for isa, cpu in [('sse', '-msse4.2'), ('avx', '-mavx2')]:
            for opt in levels:
                key = f'{isa}-{opt}-{kernel}'
                subprocess.run([mingw / 'clang', '--target=x86_64-w64-windows-gnu', cpu, '-' + opt,
                                build, '-fno-stack-protector', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables',
                                *flags, '-c', '-o', 'guest.obj'], cwd=folder, check=True)
                subprocess.run([mingw / 'lld-link', '/machine:x64', '/entry:guest', '/subsystem:console',
                                '/nodefaultlib', '/fixed', *order, '/out:guest.exe', 'guest.obj'], cwd=folder, check=True)
                cases[key], text_sizes[key] = sections(folder / 'guest.exe')
                reference[key] = bytes(expected)
    return cases, text_sizes, reference, count


def run(cases, reference, tools, pairs, results, count):
    # Only the exercised call sites need to be linked. Report hot timing
    # separately from cold compilation and track identical emitted inputs.
    observations = benchmark.paired(reference, tools, pairs)
    duplicate_of = {}
    seen = {}
    samples = {}
    for name, rows in observations.items():
        other = seen.setdefault(cases[name], name)
        if other != name:
            duplicate_of[name] = other
        samples[name] = [[(a[1], a[3], a[4]), (b[1], b[3], b[4])] for a, b in rows]
        change = median(100 * (b[1] / a[1] - 1) for a, b in rows)
        print(f'Windows {name:14} warm time {change:+.2f}%')
    if results:
        results.write_text(json.dumps({'columns': ['hot_ns_per_iteration', 'fpsr', 'hot_samples'],
                                        'iterations': count, 'pair': ['before', 'after'],
                                        'duplicate_of': duplicate_of, 'cases': samples}, allow_nan=False))
