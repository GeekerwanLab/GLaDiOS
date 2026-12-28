# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
"""Check individual rewrites using the same candidate before, during and after each request."""
import struct
import subprocess

OPTIONS = {'scalar-mask': ('mask',), 'integer': ('compare', 'extract', 'shift', 'product')}
COUNTS = (0, 1, 2, 4, 7, 8, 9, 15, 16, 17, 23, 31, 32, 33, 63, 255)
SHIFTS = (1, 2, 3, 5, 7, 11, 13, 17, 22, 27, 31, 32, 33, 45, 63, 127)
TRAILER = 8 + 256 * (128 + 256)  # FPSR, input and output from check_scalar.cpp.


def cases(variant, wow):
    for key in OPTIONS[variant]:
        for reject in (False, True):
            yield f'hit-{32 if wow else 64}-{key}' + ('-fallback' if reject else ''), key, reject


def fixture(key, reject, wow):
    src, dst, count, reg = ('edi', 'esi', 'ecx', 'ebx') if wow else ('rdi', 'rsi', 'rcx', 'rbx')
    code = ['1:']
    if key == 'mask':
        code += [f'movups xmm1,[{src}+16]', f'movups xmm2,[{src}+32]', f'movups xmm3,[{src}+64]',
                 f'movss xmm0,[{src}]', 'cmpss xmm0,xmm1,1']
        if reject:
            code += ['pslld xmm0,31']  # Same sign, no longer a complete mask.
        code += ['blendvps xmm2,xmm3,xmm0', f'movups [{dst}],xmm0', f'movups [{dst}+32],xmm2',
                 'movmskps eax,xmm0', f'mov [{dst}+64],eax', 'pmovmskb edx,xmm0',
                 f'mov [{dst}+68],edx', f'movups [{dst}+96],xmm3']
    elif key == 'compare':
        code += [f'mov eax,[{src}]', f'cmp ax,{256 if reject else 1}', f'setb byte ptr [{dst}]',
                 f'sete byte ptr [{dst}+1]', f'seto byte ptr [{dst}+2]', f'sets byte ptr [{dst}+3]', 'xor eax,eax']
    elif key == 'extract':
        load = f'word ptr [{src}+60]' if reject else f'byte ptr [{src}+124]'
        for i, n in enumerate(COUNTS):
            code += ['cmp ecx,121', f'movzx ebx,{load}', f'shr bl,{n}', f'mov [{dst}+{16*i}],{reg}',
                     'pushfd' if wow else 'pushfq', f'pop {"dword" if wow else "qword"} ptr [{dst}+{16*i+8}]']
    else:
        for i, n in enumerate(SHIFTS):
            code += [f'mov ebx,[{src}+{8*i}]', f'mov eax,[{src}+{(8*i+8)%128}]', f'mov edx,[{src}+{(8*i+16)%128}]',
                     f'shl ebx,{n}' if key == 'shift' else 'imul ebx,edx',
                     'add eax,ebx' if reject else 'add ebx,eax', f'mov [{dst}+{16*i}],{reg}']
            if reject:
                code += [f'mov [{dst}+{16*i+8}],eax']  # Both the intermediate and the sum stay live.
            code += ['xor eax,eax']
    return code + [f'add {src},128', f'add {dst},256', f'dec {count}', 'jnz 1b']


def oracle(key, reject, wow, data):
    for row in range(256):
        x = data[128*row:128*(row+1)]
        y = data[32768+256*row:32768+256*(row+1)]
        if key == 'mask':
            selected = struct.unpack_from('<f', x)[0] < struct.unpack_from('<f', x, 16)[0]
            low = (0x80000000 if reject else 0xffffffff) if selected else 0
            assert y[:16] == struct.pack('<I', low) + bytes(12)
            assert y[32:48] == (x[64:68] if selected else x[32:36]) + x[36:48]
            assert struct.unpack_from('<II', y, 64) == (int(selected), low >> 28)
            assert y[96:112] == x[64:80]
        elif key == 'compare':
            a, b = int.from_bytes(x[:2], 'little'), 256 if reject else 1
            r = (a - b) & 0xffff
            assert y[:4] == bytes((a < b, a == b, bool((a ^ b) & (a ^ r) & 0x8000), r >> 15))
        elif key == 'extract':
            a = int.from_bytes(x[60:62], 'little') if reject else x[124]
            for i, n in enumerate(COUNTS):
                shift = n & 31
                result = (a & ~255) | ((a & 255) >> shift)
                assert struct.unpack_from('<I' if wow else '<Q', y, 16*i)[0] == result
                if 0 < shift < 8:
                    flags = y[16*i+8]
                    assert flags & 1 == (a >> (shift-1)) & 1
                    assert bool(flags & 64) == (result & 255 == 0)
        else:
            for i, n in enumerate(SHIFTS):
                a, b, c = (struct.unpack_from('<I', x, (8*i+j)%128)[0] for j in (0, 8, 16))
                first = (a << (n & 31) if key == 'shift' else a * c) & 0xffffffff
                result = (first + b) & 0xffffffff
                assert struct.unpack_from('<I' if wow else '<Q', y, 16*i)[0] == (first if reject else result)
                if reject:
                    assert struct.unpack_from('<I', y, 16*i+8)[0] == result


def instructions(image):
    # The 1023 FEXImage stream has a size word, JIT blocks, then entry and page tables.
    # Ignore linker literals and exit records only when counting instructions.
    size, = struct.unpack_from('<Q', image)
    assert size and len(image) >= size + 24
    code = memoryview(image)[8:8+size]
    pos = 0
    while pos < size:
        tail = pos + struct.unpack_from('<I', code, pos)[0]
        length, = struct.unpack_from('<Q', code, tail)
        assert pos + 12 <= tail and tail + 40 <= pos + length <= size and not (tail % 4 or length % 16)
        # The linker is zeroed by writeFEXImage. Never guess between two possible positions.
        links = [p for p in (tail-8, tail-12) if p >= pos+4 and code[p:p+8] == bytes(8)]
        assert len(links) == 1, 'missing or ambiguous exit linker'
        end = links[0]
        while end >= pos + 44:
            branch, jump, _, call, host, _, delta = struct.unpack_from('<4IQQq', code, end-40)
            if (branch != 0x14000002 or jump & ~0x3e0 != 0xd61f0000 or call & ~0x3e0 != 0xd63f0000
                    or host or delta >= 0 or delta % 4):
                break
            end -= 40
        for word, in struct.iter_unpack('<I', code[pos+4:end]):
            yield word
        pos += length


# Ignore physical register choices. For the last two forms, exclude plain ADD and the MUL alias.
OPCODES = {
    'mask': ('SSHR.4S #31', lambda w: w & 0xfffffc00 == 0x4f210400),
    'compare': ('CMP #65536', lambda w: w & 0xfffffc1f == 0x7140401f),
    'extract': ('UXTB', lambda w: w & 0xfffffc00 == 0x53001c00),
    'shift': ('shifted ADD', lambda w: w & 0xffe08000 == 0x0b000000 and w & 0x7c00 != 0),
    'product': ('MADD', lambda w: w & 0xffe08000 == 0x1b000000 and w & 0x7c00 != 0x7c00),
}


def count(key, image):
    return sum(OPCODES[key][1](word) for word in instructions(image))


def pages(image, wow):
    # Host offsets can move. Require the fixed guest entry and both directions
    # of page registration, without dropping any bytes from a fallback comparison.
    size, = struct.unpack_from('<Q', image)
    table = iter(value for value, in struct.iter_unpack('<Q', image[8+size:]))
    entries, pages = {}, {}
    for _ in range(next(table)):
        guest, offset, count = next(table), next(table), next(table)
        assert offset < size and guest not in entries
        entries[guest] = [next(table) for _ in range(count)]
    for _ in range(next(table)):
        page, count = next(table), next(table)
        assert page not in pages
        pages[page] = [next(table) for _ in range(count)]
    assert next(table, None) is None and (0x10000000 if wow else 0x200000000000) in entries
    assert pages and all(entries.values())
    assert all(pc in pages[page >> 12] for pc, addresses in entries.items() for page in addresses)
    assert all(page << 12 in entries[pc] for page, pcs in pages.items() for pc in pcs)
    return entries, pages


def programs(assemble, folder, mingw, variant, wow):
    return {name: assemble(folder, mingw, fixture(key, reject, wow), wow64=wow)
            for name, key, reject in cases(variant, wow)}


def verify(exe, variant, wow):
    if not __debug__:
        raise ValueError('Run without -O')
    for name, key, reject in cases(variant, wow):
        def sample(option):
            raw = subprocess.check_output([exe, name, 'noafp', option], cwd=exe.parent, timeout=15)
            assert len(raw) > TRAILER + 24, (name, option, 'short image')
            return raw[:-TRAILER], raw[-TRAILER:]

        off = 'scalar' if key == 'mask' else 'none'
        before, data = sample(off)
        after, tested = sample(key)
        assert (before, data) == sample(off), (name, 'unstable control or rollback')
        assert data == tested, (name, 'different FPSR, input or result')
        oracle(key, reject, wow, data[8:])
        assert pages(before, wow) == pages(after, wow), (name, 'different guest entries or pages')
        if reject:
            assert before == after, (name, 'fallback changed JIT or maps')
            continue
        a, b = count(key, before), count(key, after)
        assert (a > b if key in ('mask', 'extract') else a < b), (name, 'missing rewrite', a, b)
        if key == 'mask':
            plain = sample('none')
            assert plain[1] == data and plain == sample('mask-only'), (name, 'mask used without scalar')
        print(f'{name} {OPCODES[key][0]} count {a} -> {b}')
    print(f'PASS {variant} {"WoW64" if wow else "x64"} single-option rewrites and fallbacks')


if __name__ == '__main__':
    import argparse
    from pathlib import Path
    import tempfile
    import check_scalar

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('candidate', type=Path, help='Existing verified Darwin FEX build for this variant')
    parser.add_argument('mingw_bin', type=Path, help='Verified LLVM-MinGW bin directory')
    parser.add_argument('--variant', required=True, choices=OPTIONS)
    parser.add_argument('--wow64', action='store_true', help='Use i686 fixtures with the guest-window build')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Run without -O')
    with tempfile.TemporaryDirectory(prefix='gladios-folds-') as tmp:
        root = Path(tmp).resolve()
        items = programs(check_scalar.assemble_fixture, root, args.mingw_bin.resolve(), args.variant, args.wow64)
        check_scalar.write_cases(root, items, {})
        exe = root / 'candidate'
        check_scalar.build(args.candidate.resolve(), exe, True, scalar_mask=args.variant == 'scalar-mask',
                           integer=args.variant == 'integer')
        verify(exe, args.variant, args.wow64)
