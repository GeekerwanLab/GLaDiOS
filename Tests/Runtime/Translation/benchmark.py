# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Compare locally compiled kernels under both FEXCore builds and native arm64."""
import ctypes
import json
from pathlib import Path
import random
from statistics import median
import subprocess

KERNELS = 'step rotate clip curve curved control transform dotd sphere sample packed coverage weight alpha pitch'.split()
SEED = 0x243f6a8885a308d3
ITERATIONS = 1 << 20


def compile_kernels(folder, mingw, bcdec=None, *, wow64=False):
    """Return linked guest functions and a native result for each input."""
    if wow64:
        # Match the nonzero guest window in check_scalar.cpp, with the entry
        # point at a fixed 32-bit guest address and no ELF runtime.
        target = ['--target=i686-linux-gnu', '-fno-pic', '-mfpmath=sse']
        link = ['-m', 'elf_i386', '--image-base=0x10000000', '-Ttext=0x10000000']
    else:
        target = ['--target=x86_64-linux-gnu', '-fPIC']
        link = ['-m', 'elf_x86_64', '--image-base=0', '-Ttext=0']
    cases = {}
    reference = {}
    kernels = KERNELS + (['bc1', 'bc2', 'bc3', 'bc4', 'bc5'] if bcdec else [])
    for i, kernel in enumerate(kernels):
        flags = ['-O3', '-ffp-contract=off', '-fno-fast-math', '-fno-unroll-loops',
                 f'-DBENCH={i}', Path(__file__).with_name('Kernels.c').resolve()]
        if kernel.startswith('bc'):
            flags += ['-fno-strict-aliasing', '-I', bcdec.resolve(), '-DDECODE=bcdec_' + kernel]
        lib = folder / (kernel + '.dylib')
        subprocess.run(['xcrun', 'clang', '-dynamiclib', '-DHOST', *flags, '-o', lib], check=True)
        native = ctypes.CDLL(str(lib)).reference
        native.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64]
        native.restype = None
        element = ctypes.c_double if kernel in ('dotd', 'curved') else ctypes.c_float
        values = (element * 16384)(*((i * 14971 % 65536 - 32768) / 32768 for i in range(16384)))
        expected = (element * len(values))()
        native(values, expected, SEED, ITERATIONS)
        for isa, cpu in [('sse', '-msse4.2'), ('avx', '-mavx2')]:
            program = f'{isa}-{kernel}'
            subprocess.run([mingw / 'clang', *target, cpu, '-ffreestanding',
                            '-fno-stack-protector', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables',
                            *flags, '-c', '-o', 'kernel.o'], check=True, cwd=folder)
            subprocess.run([mingw / 'ld.lld', *link, '-e', 'guest',
                            '--oformat=binary', '-o', 'kernel.bin', 'kernel.o'], check=True, cwd=folder)
            cases[program] = (folder / 'kernel.bin').read_bytes()
            reference[program] = bytes(expected)
    return cases, reference


def measure(program, executable, expected):
    out = subprocess.check_output([executable, program, 'benchmark'], cwd=executable.parent, timeout=30)
    header, actual = out.split(b'\n', 1)
    if expected != actual:
        raise ValueError(f'{program} under {executable.name} differs from native arm64')
    cold, size, fpsr, *hot = header.split()
    timings = list(map(float, hot))
    if len(timings) != 5 or min(timings) <= 0 or float(cold) <= 0:
        raise ValueError(f'{program} had invalid timing data')
    return float(cold), median(timings), int(size), int(fpsr), timings


def paired(programs, binaries, pairs):
    # Counterbalance A/B order within each workload, shuffle workload order.
    rng = random.Random(2204)
    rows = {name: [] for name in programs}
    for pair in range(pairs):
        order = list(programs)
        rng.shuffle(order)
        for name in order:
            reverse = (pair + list(programs).index(name)) % 2
            measured = [measure(name, binary, programs[name]) for binary in (binaries[::-1] if reverse else binaries)]
            a, b = measured[::-1] if reverse else measured
            if a[3] != b[3]:
                raise ValueError(f'{name} changed FPSR')
            rows[name].append((a, b))
    return rows


def run(programs, binaries, pairs, results=None):
    rows = paired(programs, binaries, pairs)
    if results:
        results.write_text(json.dumps({
            'columns': ['cold_ns_per_copy', 'hot_ns_per_iteration', 'bytes_per_copy', 'fpsr', 'hot_samples'],
            'pair': ['before', 'after'], 'iterations': ITERATIONS, 'cases': rows,
        }, allow_nan=False))
    print('Case                cold ns/block A -> B     warm ns/element A -> B      JIT bytes A -> B')
    for name, observations in rows.items():
        def summary(i):
            x, y = zip(*((a[i], b[i]) for a, b in observations))
            delta = median(100 * (b/a - 1) for a, b in zip(x, y))
            return f'{median(x):.2f} -> {median(y):.2f} ({delta:+.1f}%)'
        print(f'{name:18}  {summary(0):29}  {summary(1):25}  {summary(2)}')
