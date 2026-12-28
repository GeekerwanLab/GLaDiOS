#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Differential test for two arm64 macOS FEXCore builds. No game files or device."""
import argparse
import json
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile


def fixtures(width, avx):
    other = 'sd' if width == 'ss' else 'ss'
    wide = 'vmovups ymm0' if avx else 'movups xmm0'
    store = 'vmovups' if avx else 'movups'
    reg = 'ymm' if avx else 'xmm'
    ops = ['1:', f'{wide},[rdi+32]', f'mov{width} xmm0,[rdi]', 'movups xmm3,[rdi+32]']
    ops += [f'{op}{width} xmm0,xmm3' for op in ('add', 'sub', 'mul', 'div') * 3]
    ops += [f'{store} [rsi],{reg}0']
    # A register merge keeps the old upper lanes. A narrow memory load
    # followed by a differently sized operation must not drop live bits.
    ops += ['movups xmm1,[rdi+32]', f'mov{width} xmm1,xmm0', f'add{width} xmm1,xmm0',
            'movups [rsi+32],xmm1', f'mov{other} xmm2,[rdi+64]', f'sub{width} xmm2,xmm0',
            'movups [rsi+64],xmm2']
    # The copy's source is rewritten after each copy, in opposite directions.
    ops += ['movaps xmm8,xmm1', 'pxor xmm1,xmm1', f'mul{width} xmm8,xmm1', 'movups [rsi+96],xmm8',
            'xorps xmm3,xmm3', 'movaps xmm15,xmm3', 'movups xmm3,[rdi+32]',
            f'add{width} xmm15,xmm3', 'movups [rsi+128],xmm15']
    # At the join only one predecessor guarantees zeros.
    ops += ['movups xmm0,[rdi+32]', 'test byte ptr [rdi+124],1', 'jnz 2f', f'mov{width} xmm0,[rdi]',
            '2:', f'div{width} xmm0,xmm3', 'movups [rsi+160],xmm0']
    if avx:
        # The destination aliases the RHS. Bits below 128 come from source 1.
        ops += ['vmovups ymm2,[rdi+32]', 'vxorps xmm1,xmm1,xmm1', f'vsub{width} xmm2,xmm1,xmm2',
                'vmovups [rsi+192],ymm2', f'vadd{width} xmm2,xmm3,xmm2', 'vmovups [rsi+224],ymm2']
    ops += ['add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    return ops


def lane_fixture(width, *, avx=False, wow64=False):
    # Both forward predecessors clear the upper lanes of XMM2. A legacy
    # write must preserve YMM2[255:128]. VEX writes must zero that half.
    src, dst, count = ('edi', 'esi', 'ecx') if wow64 else ('rdi', 'rsi', 'rcx')
    mov, reg = ('vmovups', 'ymm') if avx else ('movups', 'xmm')
    other = 'sd' if width == 'ss' else 'ss'
    code = [
        '1:', f'{mov} {reg}2,[{src}+32]', f'mov{width} xmm1,[{src}+8]',
        f'test byte ptr [{src}+124],1', 'jnz 2f', f'mov{width} xmm2,[{src}]',
        'jmp 3f', '2:', f'mov{width} xmm2,[{src}+16]', '3:',
        f'min{width} xmm2,xmm1', f'{mov} [{dst}],{reg}2',
        f'max{width} xmm2,xmm1', f'{mov} [{dst}+32],{reg}2',
        'mov eax,99', f'cvtsi2{width} xmm2,eax', f'{mov} [{dst}+64],{reg}2',
        f'cvt{width}2{other} xmm2,xmm2', f'{mov} [{dst}+96],{reg}2',
        f'mov{width} xmm2,[{src}]', f'cmplt{width} xmm2,xmm1', f'{mov} [{dst}+128],{reg}2',
        # Only one forward predecessor can prove zeros.
        f'movups xmm2,[{src}+32]', f'test byte ptr [{src}+124],1', 'jnz 4f',
        f'mov{width} xmm2,[{src}]', '4:', f'add{width} xmm2,xmm1', f'{mov} [{dst}+160],{reg}2',
        # The backedge feeds nonzero upper lanes on the second iteration.
        f'mov{width} xmm2,[{src}]', 'mov edx,2', '5:', f'mul{width} xmm2,xmm1',
        f'{mov} [{dst}+192],{reg}2', f'movups xmm2,[{src}+32]', 'dec edx', 'jnz 5b',
    ]
    if avx:
        code += ['vxorps xmm0,xmm0,xmm0', f'vmin{width} xmm2,xmm0,xmm2', 'vmovups [rsi+224],ymm2']
    else:
        # A 64-bit load leaves a live lane above a single-precision result.
        code += [f'movsd xmm2,[{src}+32]', 'sqrtss xmm2,xmm1', f'movups [{dst}+224],xmm2']
    return code + [f'add {src},128', f'add {dst},256', f'dec {count}', 'jnz 1b']


def check_lanes(x, y, width, avx):
    n = 4 if width == 'ss' else 8
    for pos in (0, 32, 64, 128):
        assert y[pos+n:pos+16] == bytes(16-n)
    assert y[64:64+n] == struct.pack('<f' if n == 4 else '<d', 99)
    other = struct.pack('<d' if n == 4 else '<f', 99)
    assert y[96:112] == other + y[64+len(other):80]
    preserved = x[32+n:48]
    assert y[160+n:176] == (preserved if x[124] & 1 else bytes(16-n))
    assert y[192+n:208] == preserved
    if avx:
        for pos in range(0, 224, 32):
            assert y[pos+16:pos+32] == x[48:64]
        assert y[224+n:256] == bytes(32-n)
    else:
        assert y[228:240] == x[36:40] + bytes(8)


def rip_load_fixture():
    # Two reads with an intervening write. Only the address may be
    # shared. Include unaligned and descending immediate displacements.
    ops = ['1:']
    for i, offset in enumerate((0, 512, 4, 129, 0, 16, 128, 1020)):
        op = ('movups', 'movss', 'movsd')[i % 3]
        for j in (0, 16):
            ops += [f'movups xmm0,[rdi+{8*i+j}]', f'movups [rip+cells+{offset}],xmm0',
                    f'{op} xmm1,[rip+cells+{offset}]', f'movups [rsi+{32*i+j}],xmm1']
    return ops + ['add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b',
                  'mov eax,60', 'syscall', '.org 16384', 'cells:', '.zero 1040']


def check_rip_loads(x, y):
    for i in range(8):
        width = (16, 4, 8)[i % 3]
        for j in (0, 16):
            assert y[32*i+j:32*i+j+16] == x[8*i+j:8*i+j+width].ljust(16, b'\0')


def vector_fixtures(avx):
    # The legacy copy/shuffle pair leaves the high half of YMM2 live.
    load, store, reg = ('vmovups', 'vmovups', 'ymm') if avx else ('movups', 'movups', 'xmm')
    ops = ['1:', f'{load} {reg}1,[rdi]', f'{load} {reg}2,[rdi+32]', 'movaps xmm2,xmm1',
           'shufps xmm2,xmm1,231', f'{store} [rsi],{reg}2']
    if avx:
        ops += ['vpshufd xmm2,xmm1,36', 'vmovups [rsi+32],ymm2',
                'vshufps ymm2,ymm1,ymm1,231', 'vmovups [rsi+64],ymm2']
    else:
        ops += ['pshufd xmm2,xmm1,36', 'movups [rsi+32],xmm2',
                'pshufd xmm2,xmm1,231', 'movups [rsi+64],xmm2']
    # The copy ceases to be equivalent as soon as its source changes.
    ops += ['movaps xmm4,xmm1', 'movups xmm1,[rdi+32]', 'shufps xmm4,xmm1,228', 'movups [rsi+96],xmm4',
            'movups xmm5,[rdi+64]', 'pcmpgtb xmm5,xmm1', 'pmovmskb eax,xmm5', 'mov [rsi+112],eax',
            'movups xmm5,[rdi+64]', 'pmovmskb eax,xmm5', 'mov [rsi+116],eax']
    # Neither the compare nor the copy holds on both paths to this join.
    ops += ['movups xmm6,[rdi]', 'movups xmm7,[rdi+64]', 'test byte ptr [rdi+124],1', 'jnz 2f',
            'pcmpgtb xmm6,xmm1', 'movaps xmm7,xmm1', '2:', 'pmovmskb eax,xmm6', 'mov [rsi+120],eax',
            'shufps xmm7,xmm1,228', 'movups [rsi+128],xmm7']
    if avx:
        ops += ['vmovups ymm8,[rdi]', 'vmovups ymm15,[rdi+32]',
                'vpcmpgtb xmm9,xmm8,xmm15', 'vpmovmskb eax,xmm9', 'mov [rsi+144],eax',
                'vpcmpgtb ymm15,ymm8,ymm15', 'vpmovmskb eax,ymm15', 'mov [rsi+148],eax']
    return ops + ['add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']


def check_vector(x, y, avx):
    def gt_mask(left, right):
        return sum(int((a ^ 128) > (b ^ 128)) << k for k, (a, b) in enumerate(zip(left, right)))

    shuffled = x[12:16] + x[4:16]
    assert y[:16] == y[64:80] == shuffled
    assert y[32:48] == x[:12] + x[:4]
    assert y[96:112] == x[:8] + x[40:48]
    assert int.from_bytes(y[112:116], 'little') == gt_mask(x[64:80], x[32:48])
    assert int.from_bytes(y[116:120], 'little') == sum((a >> 7) << k for k, a in enumerate(x[64:80]))
    mask = gt_mask(x[:16], x[32:48])
    other = sum((a >> 7) << k for k, a in enumerate(x[:16]))
    assert int.from_bytes(y[120:124], 'little') == (other if x[124] & 1 else mask)
    assert y[128:144] == (x[64:72] if x[124] & 1 else x[32:40]) + x[40:48]
    if avx:
        assert y[16:32] == x[48:64] and y[48:64] == bytes(16)
        assert y[80:96] == x[28:32] + x[20:32]
        assert int.from_bytes(y[144:148], 'little') == mask
        assert int.from_bytes(y[148:152], 'little') == gt_mask(x[:32], x[32:64])


def register_fixture(wow64):
    src, dst, count = ('edi', 'esi', 'ecx') if wow64 else ('rdi', 'rsi', 'rcx')
    push, word = ('pushfd', 'dword') if wow64 else ('pushfq', 'qword')
    ops = ['1:', f'mov eax,[{src}]', f'mov ebx,[{src}+124]', f'movdqu xmm0,[{src}]']
    # Keep six snapshots live across source overwrites. Both integer copies
    # compete for the same value, but only one survives each parity test.
    for i in range(6):
        ops += ['mov edx,eax', 'mov ebp,eax', 'add eax,ebx',
                f'movdqa xmm{i+2},xmm0', 'movdqa xmm1,xmm0', f'paddd xmm0,[{src}+{16*i+16}]',
                'pshufd xmm1,xmm1,0x39', 'pxor xmm0,xmm1', 'cmovp edx,ebx', 'cmovnp ebp,eax',
                f'mov [{dst}+{16*i}],edx', f'mov [{dst}+{16*i+4}],ebp', push, f'pop {word} ptr [{dst}+{16*i+8}]',
                'mov ebx,edx']
    ops += [f'mov [{dst}+96],eax', f'mov [{dst}+100],ebx']
    ops += [f'movdqu [{dst}+{128+16*i}],xmm{i}' for i in range(8)]
    return ops + [f'add {src},128', f'add {dst},256', f'dec {count}', 'jnz 1b']


def check_registers(x, y):
    a, b = struct.unpack_from('<I', x)[0], struct.unpack_from('<I', x, 124)[0]
    lanes = struct.unpack_from('<4I', x)
    for i in range(6):
        total = (a + b) & 0xffffffff
        parity = bin(total & 255).count('1') % 2 == 0
        pair = (b, a) if parity else (a, total)
        left, right, flags = struct.unpack_from('<III', y, 16*i)
        assert (left, right) == pair
        assert flags & 0x14 == (parity << 2) | ((a ^ b ^ total) & 16)  # PF and AF
        a, b = total, pair[0]
        assert struct.unpack_from('<4I', y, 160+16*i) == lanes
        rotated = lanes[1:] + lanes[:1]
        addends = struct.unpack_from('<4I', x, 16*i+16)
        lanes = tuple(((v + w) & 0xffffffff) ^ r for v, w, r in zip(lanes, addends, rotated))
    assert struct.unpack_from('<II', y, 96) == (a, b)
    assert struct.unpack_from('<8I', y, 128) == lanes + rotated


def assemble(folder, mingw, kernels, reference, *, variant=None):
    programs = {('avx-' if avx else 'sse-') + w: fixtures(w, avx)
                for w in ('ss', 'sd') for avx in (False, True)}
    if variant:
        for width in ('ss', 'sd'):
            for avx in (False, True):
                programs[('avx-' if avx else 'sse-') + 'lanes-' + width] = lane_fixture(width, avx=avx)
    programs['registers'] = register_fixture(False)
    programs['sse-vector'] = vector_fixtures(False)
    programs['avx-vector'] = vector_fixtures(True)
    # Positive SHL/SHR and negatives for a live sign, a sparse mask,
    # mismatched widths, prior carry, parity and nonzero high halves.
    programs['fields'] = ['1:', 'mov r9,[rdi]', '.rept 6', 'shr r9,2', 'and r9,0x1ffff', '.endr',
                          'mov [rsi+56],r9', 'mov rax,[rdi]', 'shr eax,5', 'and eax,511', 'mov [rsi],rax',
                          'mov rax,[rdi]', 'shl rax,7', 'and rax,0x3ff80', 'mov [rsi+8],rax',
                          'mov rax,[rdi]', 'sar eax,28', 'and eax,511', 'mov [rsi+16],rax',
                          'mov rax,[rdi]', 'shr rax,9', 'and rax,0x5505', 'mov [rsi+24],rax',
                          'mov rax,[rdi]', 'shr rax,29', 'and eax,255', 'mov [rsi+32],rax',
                          'mov rax,[rdi]', 'shr eax,3', 'setc [rsi+40]', 'and eax,31', 'setp [rsi+41]',
                          'pushfq', 'pop qword ptr [rsi+48]', 'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    # Forty branches join one block. Carry the result and parity
    # through the join after both worklist and predecessor storage grew.
    graph = ['1:', 'movzx edx,byte ptr [rdi+124]', 'xor eax,eax']
    for n in range(40):
        graph += [f'cmp edx,{n}', 'je 2f', f'add eax,{n+1}']
    graph += ['2:', 'test eax,eax', 'setp [rsi+4]', 'mov [rsi],eax',
              'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    programs['graph'] = graph
    # LEA r32 zero-extends the low 32 bits of the address. Check
    # signed extremes, aliasing, untouched flags and other operand widths.
    programs['lea'] = [
        '1:', 'mov r8,[rdi]', 'mov r9,[rdi+8]', 'cmp r8,r9', 'pushfq', 'pop qword ptr [rsi]',
        'lea r10d,[r8+8*r9-2147483648]', 'mov [rsi+8],r10',
        'lea r10d,[r8+4*r9+2147483647]', 'mov [rsi+16],r10',
        'lea r10d,[r8-129]', 'mov [rsi+24],r10', 'lea r10d,[4*r9]', 'mov [rsi+32],r10',
        'lea r10,[r8+2*r9]', 'mov [rsi+40],r10', 'lea r10w,[r9-1]', 'mov [rsi+48],r10',
        'lea r10,[r8d+2*r9d-1]', 'mov [rsi+56],r10',
        'lea r10d,fs:[r8+2*r9]', 'mov [rsi+64],r10',
        'lea r8d,[r8+2*r8]', 'mov [rsi+72],r8', 'lea r9d,[r8+2*r9]', 'mov [rsi+80],r9',
        'pushfq', 'pop qword ptr [rsi+88]',
        'lea r10d,[rip+2f]', 'lea r11,[rip+2f]', '2:', 'mov r11d,r11d', 'sub r10,r11',
        'mov [rsi+96],r10', 'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    # Same arithmetic in both cases. The 64-bit LEA seeds an AddShift
    # without itself folding. Only the second LEA may shrink, and only
    # when it does not overwrite the scaled index from a distinct base.
    for name, index in [('lea-index', 'r9'), ('lea-chain', 'r10')]:
        programs[name] = [
            '1:', 'mov r8,[rdi]', 'mov r9,[rdi+8]', 'cmp r8,r9', 'pushfq', 'pop qword ptr [rsi]',
            '.rept 8', f'lea {index},[r9+2*r9]', f'lea r9d,[r8+2*{index}]', '.endr',
            'mov [rsi+8],r9', 'pushfq', 'pop qword ptr [rsi+16]',
            'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    # Independent inputs with three distinct registers do not form a chain.
    programs['lea-plain'] = [
        '1:', 'mov r8,[rdi]', 'cmp r8,1', 'pushfq', 'pop qword ptr [rsi]', '.rept 8',
        'mov r10,[rdi+8]', 'lea r9d,[r8+2*r10]', 'mov [rsi+8],r9', '.endr',
        'pushfq', 'pop qword ptr [rsi+16]', 'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    # A second edge reaches the optional MOV directly. Memory sources
    # must retain the branch. SETcc may drop the merge only for a known-zero register.
    for case in ('move', 'pair', 'memory', 'copy', 'other', 'set', 'high', 'dirty'):
        ops = ['1:', 'mov rbx,[rdi]', 'mov r10,[rdi+24]']
        for j, cc in enumerate('o no b ae e ne be a s ns p np l ge le g'.split()):
            if case in ('copy', 'other'):
                # Only a W write to the same register can prove its upper half zero.
                dest = 'r9d' if case == 'copy' else 'r8d'
                ops += ['mov r9,[rdi+16]', f'mov {dest},ebx', f'cmp {dest},r10d', f'j{cc} 2f',
                        'mov r9d,r10d', '2:', f'mov [rsi+{16*j}],r9']
                continue
            if case in ('move', 'pair', 'memory'):
                src = '[rdi+24]' if case == 'memory' else 'r10d'
                ops += ['mov r9,[rdi+16]', 'test byte ptr [rdi+124],1', 'jnz 3f', 'cmp rbx,[rdi+8]']
                if case != 'move':
                    ops += ['setne r11b']
                ops += [f'j{cc} 2f', '3:', f'mov r9d,{src}', '2:', f'mov [rsi+{16*j}],r9']
            else:
                ops += ['xor eax,eax']
                if case == 'dirty':
                    ops += ['test byte ptr [rdi+124],1', 'jz 4f', 'mov rax,[rdi+16]', '4:']
                dst = 'ah' if case == 'high' else 'al'
                ops += ['cmp rbx,[rdi+8]', f'set{cc} {dst}', f'mov [rsi+{16*j}],rax']
            ops += ['pushfq', f'pop qword ptr [rsi+{16*j+8}]']
        programs['pred-' + case] = ops + ['add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    # Both parity branches require a second emission pass (TBZ range < 32 KiB).
    # Odd parity falls through to the first load, which must fault at guest +16.
    programs['retry'] = ['mov al,1', 'test al,al', 'jp 1f', 'jp 1f', '.rept 4500',
                         'mov eax,[r8]', '.endr', '1:']
    programs['guard'] = ['movups xmm3,[rdi+32]', 'movss xmm3,[rdi]', 'addss xmm3,[r8-4]', 'mulss xmm3,[r8]']
    if variant == 'vector':
        programs['sse-masks'] = mask_fixture()
        programs['avx-masks'] = mask_fixture(vex=True)
        programs['avx-movmskpd'] = ['1:', 'vmovups ymm0,[rdi]', 'vmovmskpd eax,ymm0', 'mov [rsi],eax',
                                    'add rdi,128', 'add rsi,256', 'dec rcx', 'jnz 1b']
    if variant == 'scalar-rip':
        programs['rip-loads'] = rip_load_fixture()
        # Each RIP-relative instruction has eight bytes. The fourth load,
        # at +24, faults at +65536 with [6,0,0,0] already in XMM3.
        programs['rip-guard'] = ['movss xmm3,[rip+two]', 'maxss xmm3,[rip+two]', 'addss xmm3,[rip+four]',
                                 'mulss xmm3,[rip+bad]', 'movups [rsi],xmm3', 'mov eax,60', 'syscall',
                                 '.org 65528', 'two:', '.float 2.0', 'four:', '.float 4.0', 'bad:', '.float 1.0']
    for name, body in programs.items():
        programs[name] = assemble_fixture(folder, mingw, body, wow64=False)
    write_cases(folder, {**programs, **kernels}, reference)


def assemble_fixture(folder, mingw, body, *, wow64):
    cpu, stop = ('i686', 'int 0x2e') if wow64 else ('x86_64', 'syscall')
    asm = '.intel_syntax noprefix\n.text\n' + '\n'.join(body) + f'\nmov eax,60\n{stop}\n'
    subprocess.run(['xcrun', 'clang', f'--target={cpu}-linux-gnu', '-x', 'assembler', '-c', '-', '-o', 'guest.o'],
                   cwd=folder, input=asm, text=True, check=True)
    subprocess.run([mingw / 'llvm-objcopy', '--only-section=.text', '-O', 'binary', 'guest.o', 'guest.bin'],
                   cwd=folder, check=True)
    return (folder / 'guest.bin').read_bytes()


def mask_fixture(*, wow64=False, vex=False):
    src, dst, count = ('edi', 'esi', 'ecx') if wow64 else ('rdi', 'rsi', 'rcx')
    mask = 'xmm9' if vex else 'xmm0'
    blend = 'vblendvps xmm2,xmm2,xmm3,xmm9' if vex else 'blendvps xmm2,xmm3,xmm0'
    body = ['1:', f'movups xmm1,[{src}+16]', f'movups xmm3,[{src}+48]']
    for n, case in enumerate(('full', 'byte', 'partial', 'replace', 'branch')):
        body += [f'movups {mask},[{src}]', f'movups xmm2,[{src}+32]']
        op = 'pcmpgtb' if case == 'byte' else 'pcmpgtd'
        body += [f'v{op} {mask},{mask},xmm1' if vex else f'{op} {mask},xmm1']
        if case == 'partial':
            body += [f'movss {mask},xmm1']
        elif case == 'replace':
            body += [f'movups {mask},[{src}+64]']
        elif case == 'branch':
            body += [f'test byte ptr [{src}+124],1', 'jz 2f', f'movups {mask},[{src}+64]', '2:']
        if vex:
            # Give XMM0 a full definition opposite to the actual XMM9 signs.
            body += ['vpxor xmm4,xmm4,xmm4', 'vpcmpgtd xmm0,xmm4,xmm9', 'vpcmpeqd xmm0,xmm0,xmm4']
        offset = 48 * n
        body += [f'{"v" if vex else ""}movmskps eax,{mask}', f'mov [{dst}+{offset}],eax',
                 blend, f'movups [{dst}+{offset+16}],xmm2', f'movups [{dst}+{offset+32}],{mask}']
    return body + [f'add {src},128', f'add {dst},256', f'dec {count}', 'jnz 1b']


def absolute_fixture():
    # The existing guest window puts the 1 MiB scratch buffer at 0x10000000.
    # Store, read adjacent dwords, then rewrite the second and read it again.
    scratch = 0x10023450
    body = ['1:', 'movups xmm1,[edi]', f'movups [{scratch}],xmm1']
    for offset in (0, 4, 8, 12):
        body += [f'mov edx,[{scratch + offset}]', f'mov [esi+{offset}],edx']
    return body + ['mov edx,[edi+32]', f'mov [{scratch + 4}],edx', f'mov ebx,[{scratch + 4}]',
                   'mov [esi+16],ebx', 'add edi,128', 'add esi,256', 'dec ecx', 'jnz 1b']


def check_masks(source, result):
    def compare(fmt, width):
        a, b = struct.unpack_from(fmt, source), struct.unpack_from(fmt, source, 16)
        return b''.join(bytes([255 if x > y else 0]) * width for x, y in zip(a, b))
    full = compare('<4i', 4)
    replaced = source[64:80]
    masks = [full, compare('<16b', 1), source[16:20] + full[4:], replaced, replaced if source[124] & 1 else full]
    for n, mask in enumerate(masks):
        offset = n * 48
        assert result[offset+32:offset+48] == mask
        signs = [mask[i] >> 7 for i in (3, 7, 11, 15)]
        assert struct.unpack_from('<I', result, offset)[0] == sum(sign << j for j, sign in enumerate(signs))
        for idx, sign in enumerate(signs):
            i, j = offset + 16 + 4 * idx, 32 + 16 * sign + 4 * idx
            assert result[i:i+4] == source[j:j+4]


def check_isolated(program, mode, tools, reference):
    # Fixed-size status and result after the complete normalized JIT and map.
    # Never infer an optimization from the total block size.
    trailer = struct.pack('<Q', reference[2]) + reference[3]
    def image(exe, option):
        raw = subprocess.check_output([exe, program, mode, option], cwd=exe.parent, timeout=15)
        assert raw.endswith(trailer), (program, mode, option, 'state changed')
        data = raw[:-len(trailer)]
        size, = struct.unpack_from('<Q', data)
        assert size and len(data) >= size + 24
        return data
    base = image(tools[0], 'none')
    assert image(tools[1], 'none') == base
    names = ['absolute'] if program == 'wow-absolute' else ['sign', 'blend', 'both']
    changed = [image(tools[1], name) for name in names]
    if mode in ('smc', 'map') or program == 'avx-movmskpd':
        assert all(data == base for data in changed), (program, mode, 'unexpected rewrite')
    else:
        assert len(set([base, *changed])) == len(names) + 1, (program, mode, 'missing isolated rewrite')


def wow_fixture(folder, mingw):
    # EBX + EDX wraps at 4 GiB before the window is applied.
    body = ['1:', 'lea ebx,[edi+0x20000000]', 'mov edx,0xe0000000', 'movups xmm1,[ebx+edx]',
            'movaps xmm2,xmm1', 'shufps xmm2,xmm1,231', 'movups [esi],xmm2',
            'movaps xmm3,xmm1', 'movups xmm1,[edi+16]', 'shufps xmm3,xmm1,228', 'movups [esi+16],xmm3',
            'mov eax,[edi]', '.rept 6', 'shr eax,2', 'and eax,0x1ffff', '.endr', 'mov [esi+32],eax',
            'movups xmm4,[edi+32]', 'pcmpgtb xmm4,xmm1', 'pmovmskb eax,xmm4', 'mov [esi+36],eax',
            'movss xmm5,[edi]', 'addss xmm5,[edi+16]', 'movups [esi+48],xmm5',
            'add edi,128', 'add esi,256', 'dec ecx', 'jnz 1b']
    return assemble_fixture(folder, mingw, body, wow64=True)


def write_cases(folder, programs, reference, text_sizes=None, iterations=1 << 20):
    header = ['struct Guest { const char *name; bool avx; unsigned width; const unsigned char *bytes; size_t size, textSize; };']
    header.append(f'static constexpr unsigned Iterations = {iterations};')
    entries = []
    for i, (name, program) in enumerate(programs.items()):
        data = ','.join(map(str, program))
        header.append(f'static const unsigned char guest{i}[] = {{{data}}};')
        width = len(reference[name]) // 16384 if name in reference else 0
        text = text_sizes[name] if text_sizes else 0
        entries.append(f'{{"{name}", {int(name.startswith("avx-"))}, {width}, guest{i}, sizeof guest{i}, {text}}}')
    header.append('static const Guest cases[] = {' + ','.join(entries) + '};')
    (folder / 'scalar_cases.h').write_text('\n'.join(header) + '\n')


def build(directory, target, candidate, *, rip_loads=False, vector=False, absolute=False,
          scalar_mask=False, integer=False, source=Path(__file__).with_suffix('.cpp').resolve()):
    # Take definitions and include paths from the actual build, including unity builds.
    commands = json.loads((directory / 'compile_commands.json').read_bytes())
    row = next(row for row in commands if 'FEXCore_object.dir/' in row['command'])
    flags = [flag for flag in shlex.split(row['command']) if flag.startswith(('-I', '-D'))]
    if candidate:
        flags.append('-DCHECK_SCALAR_FOLD=1')
        if rip_loads:
            flags.append('-DCHECK_RIP_LOADS=1')
        if vector:
            flags.append('-DCHECK_VECTOR_MASKS=1')
        if absolute:
            flags.append('-DCHECK_WOW_ABSOLUTE=1')
        if scalar_mask:
            flags.append('-DCHECK_SCALAR_MASK=1')
        if integer:
            flags.append('-DCHECK_INTEGER_FOLDS=1')
    archives = ['FEXCore', 'FEXCore_Base', 'JemallocLibs', 'fmt', 'cephes_128bit', 'softfloat_3e', 'xxhash']
    libs = [next(directory.rglob(f'lib{name}.a')) for name in archives]
    subprocess.run(['xcrun', 'clang++', '-std=gnu++20', '-O2', '-fno-exceptions', '-arch', 'arm64',
                    '-I', target.parent, *flags, source, *libs,
                    '-o', target], cwd=directory, check=True)


def check(program, mode, tools, sections):
    rows = []
    for exe in tools:
        raw = subprocess.check_output([exe, program, mode], cwd=exe.parent, timeout=15)
        if program == 'guard':
            assert raw == b'guard\n'
            continue
        header, data = raw.split(b'\n', 1)
        calls, size, status = map(int, header.split())
        assert len(data) == 256 * (128 + 256)
        rows.append((calls, size, status, data))
    if not rows:
        return
    a, b, *standard = rows
    assert a[2:] == b[2:], (program, mode, 'different output or FPSR')
    if standard:
        # Same lookup count, generated size, FP status and every output byte.
        assert standard == [a], (program, mode, 'standard output changed', a[:3], standard[0][:3])
    if sections:
        expected = a[0] if standard or mode in ('map', 'disk') else 0
        assert a[0] > 0 and b[0] == expected, (program, mode, a[:2], b[:2])
    if '-lanes-' in program:
        enabled_mode = 'noafp' if program.startswith('wow-') else 'on'
        if mode == enabled_mode and standard:
            assert b[1] < a[1], (program, mode, 'missing scalar rewrite', a[1], b[1])
        for i in range(256):
            check_lanes(b[3][128*i:128*(i+1)], b[3][32768+256*i:32768+256*(i+1)],
                        program[-2:], program.startswith('avx-'))
        return
    if program.endswith('-masks') or program in ('avx-movmskpd', 'wow-absolute'):
        if mode != 'off':
            check_isolated(program, mode, tools, a)
        for i in range(256):
            source = b[3][128*i:128*(i+1)]
            result = b[3][32768+256*i:32768+256*(i+1)]
            if program == 'wow-absolute':
                assert result[:20] == source[:16] + source[32:36]
            elif program == 'avx-movmskpd':
                expected = sum((value >> 63) << lane for lane, value in enumerate(struct.unpack_from('<4Q', source)))
                assert struct.unpack_from('<I', result)[0] == expected
            else:
                check_masks(source, result)
        return
    if program == 'rip-loads':
        if mode == 'on':
            assert b[1] < a[1], (program, mode, 'missing address reuse', a[1], b[1])
        else:
            assert b[1] == a[1], (program, mode, 'unexpected address reuse', a[1], b[1])
        for i in range(256):
            check_rip_loads(b[3][128*i:128*(i+1)], b[3][32768+256*i:32768+256*(i+1)])
        return
    if program == 'registers':
        for i in range(256):
            check_registers(b[3][128*i:128*(i+1)], b[3][32768+256*i:32768+256*(i+1)])
        return
    if program in ('lea-index', 'lea-chain', 'lea-plain'):
        if program == 'lea-chain' and mode == 'on':
            assert b[1] < a[1], (program, mode, 'missing fold', a[1], b[1])
        else:
            assert b[1] == a[1], (program, mode, 'unexpected fold', a[1], b[1])
        for i in range(256):
            x = b[3][128*i:128*i+16]
            y = b[3][32768+256*i:32768+256*i+24]
            base, value = int.from_bytes(x[:8], 'little'), int.from_bytes(x[8:], 'little')
            if program == 'lea-plain':
                value = (base + 2*value) & 0xffffffff
            else:
                for _ in range(8):
                    value = (base + 6*value) & 0xffffffff
            assert y[:8] == y[16:] and int.from_bytes(y[8:16], 'little') == value
        return
    if program.startswith('pred-'):
        # Keep the optional block available for its second incoming edge.
        if mode in ('on', 'off'):
            expected = {'pred-pair': 1, 'pred-copy': 1, 'pred-set': -1}.get(program, 0) if mode == 'on' else 0
            assert (b[1] > a[1]) - (b[1] < a[1]) == expected, (program, mode, a[1], b[1])
        for i in range(256):
            x = b[3][128*i:128*i+32]
            old, src = int.from_bytes(x[16:24], 'little'), int.from_bytes(x[24:28], 'little')
            narrow = program in ('pred-copy', 'pred-other')
            width = 32 if narrow else 64
            left = int.from_bytes(x[:width // 8], 'little')
            right = src if narrow else int.from_bytes(x[8:16], 'little')
            delta = (left - right) % (1 << width)
            cf, zf, sf = left < right, delta == 0, bool(delta >> (width-1))
            of = bool(((left ^ right) & (left ^ delta)) >> (width-1))
            pf = bin(delta & 255).count('1') % 2 == 0
            conditions = (of, cf, zf, cf or zf, sf, pf, sf != of, zf or sf != of)
            expected_flags = cf | (pf << 2) | ((left ^ right ^ delta) & 16) | (zf << 6) | (sf << 7) | (of << 11)
            direct = program in ('pred-move', 'pred-pair', 'pred-memory') and i & 1
            for j in range(16):
                p = 32768 + i*256 + 16*j
                value = int.from_bytes(b[3][p:p+8], 'little')
                if not narrow and not direct:
                    assert int.from_bytes(b[3][p+8:p+16], 'little') & 0x8d5 == expected_flags
                bit = conditions[j//2] ^ (j & 1)
                if narrow:
                    kept = left if program == 'pred-copy' else old
                    assert value == (kept if bit else src)
                elif program in ('pred-move', 'pred-pair', 'pred-memory'):
                    assert value == (old if bit and not direct else src)
                else:
                    upper = old & ~255 if program == 'pred-dirty' and i & 1 else 0
                    assert value == (upper | (bit << (8 if program == 'pred-high' else 0)))
        return
    if program == 'graph':
        assert a[1] == b[1]
        for i in range(256):
            row = b[3][32768+256*i:32768+256*i+5]
            n = min(i, 40)
            total = n * (n+1) // 2
            assert int.from_bytes(row[:4], 'little') == total and row[4] == (bin(total & 255).count('1') % 2 == 0)
        return
    if mode == 'on':
        assert b[1] < a[1], (program, 'no fold', a[1], b[1])
    if program == 'wow32':
        for i in range(256):
            x = b[3][128*i:128*i+128]
            y = b[3][32768+256*i:32768+256*i+256]
            assert y[:16] == x[12:16] + x[4:16] and y[16:32] == x[:8] + x[24:32]
            assert int.from_bytes(y[32:36], 'little') == (int.from_bytes(x[:4], 'little') >> 12 & 127)
            mask = sum(int((x[32+j] ^ 128) > (x[16+j] ^ 128)) << j for j in range(16))
            assert int.from_bytes(y[36:40], 'little') == mask and y[52:64] == bytes(12)
        return
    if program.endswith('-vector'):
        for i in range(256):
            check_vector(b[3][i*128:(i+1)*128], b[3][32768+i*256:32768+(i+1)*256], program.startswith('avx'))
        return
    if program == 'lea':
        m32, m64 = (1 << 32) - 1, (1 << 64) - 1
        for i in range(256):
            base = i * 128
            x = int.from_bytes(b[3][base:base+8], 'little')
            y = int.from_bytes(b[3][base+8:base+16], 'little')
            start = 32768 + i * 256
            row = [int.from_bytes(b[3][j:j+8], 'little') for j in range(start, start+104, 8)]
            full = (x + 2*y) & m64
            assert row[0] == row[11] and row[12] == 0
            assert row[1:11] == [(x + 8*y - 2**31) & m32, (x + 4*y + 2**31 - 1) & m32,
                                 (x - 129) & m32, (4*y) & m32, full, (full & ~65535) | ((y-1) & 65535),
                                 (full - 1) & m32, full & m32, (3*x) & m32, (3*x + 2*y) & m32]
        return
    if program == 'fields':
        for i in range(256):
            x = int.from_bytes(b[3][128*i:128*i+8], 'little')
            row = b[3][32768+256*i:32768+256*i+256]
            signed = (x & 0x7fffffff) - (x & 0x80000000)
            assert [int.from_bytes(row[j:j+8], 'little') for j in range(0, 40, 8)] == [
                x >> 5 & 511, x << 7 & 0x3ff80, signed >> 28 & 511, x >> 9 & 0x5505, x >> 29 & 255]
            assert int.from_bytes(row[56:64], 'little') == x >> 12 & 127
            parity = bin(x >> 3 & 31).count('1') % 2 == 0
            assert row[40] == x >> 2 & 1 and row[41] == parity
            flags = int.from_bytes(row[48:56], 'little')
            assert flags & 0x8c5 == (parity << 2) | ((x >> 3 & 31 == 0) << 6)
        return
    # Independent upper-lane checks keep baseline bugs from validating a broken merge.
    width = 4 if program.endswith('ss') else 8
    zeros = bytes(16 - width)
    for i in range(256):
        x = b[3][128*i:128*(i+1)]
        y = b[3][32768+256*i:32768+256*(i+1)]
        dirty = x[32+width:48]
        mixed = x[68:72] + bytes(8) if width == 4 else zeros
        expected = [zeros, dirty, mixed, dirty, zeros, dirty if i & 1 else zeros]
        if program.startswith('avx'):
            expected += [zeros, dirty]
            assert y[16:32] == x[48:64] and y[208:224] == y[240:256] == bytes(16)
        for slot, high in enumerate(expected):
            assert y[slot*32+width:slot*32+16] == high, (program, mode, i, slot)


def main():
    if not __debug__:
        raise SystemExit('Run without -O')
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('baseline', type=Path)
    p.add_argument('candidate', type=Path)
    p.add_argument('mingw_bin', type=Path)
    p.add_argument('--check-sections', action='store_true')
    p.add_argument('--standard', action='store_true', help='Time the stock instruction policy and also verify opt-in rewrites')
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'Tools/Build'))
    import translator
    p.add_argument('--variant', choices=translator.research_variants(), help='Run additional research regressions')
    modes = p.add_mutually_exclusive_group()
    modes.add_argument('--windows-bc', action='store_true', help='Run Windows x64 decoders with compiler-selected loop expansion')
    modes.add_argument('--windows-compression', action='store_true', help='Run Windows x64 texture compressors')
    p.add_argument('--wow64', action='store_true', help='Run i686 kernels on two guest-window builds')
    p.add_argument('--bcdec', type=Path, help='Also benchmark BC1–5 with the pinned Wine header in this directory')
    p.add_argument('--pairs', type=int, default=0, help='Also benchmark this many pairs of matched runs')
    p.add_argument('--results', type=Path, help='Record every matched pair as JSON')
    a = p.parse_args()
    if a.variant and not a.standard:
        p.error('--variant requires the standard cache and default policy')
    windows = a.windows_bc or a.windows_compression
    if windows and (a.wow64 or not a.bcdec):
        p.error('Windows BC tests require x86-64 and --bcdec')
    if a.pairs < 0:
        p.error('--pairs cannot be negative')
    if a.results and (not a.pairs or a.results.exists()):
        p.error('--results requires --pairs > 0 and an unused output path')
    with tempfile.TemporaryDirectory(prefix='gladios-scalar-') as temp:
        folder = Path(temp).resolve()
        kernels, reference = {}, {}
        if windows:
            import windows_bc
            kernels, text_sizes, reference, count = windows_bc.compile_windows(
                folder, a.mingw_bin.resolve(), a.bcdec, a.windows_compression)
        elif a.pairs or a.wow64:
            import benchmark
            kernels, reference = benchmark.compile_kernels(folder, a.mingw_bin.resolve(), a.bcdec, wow64=a.wow64)
        individual = not windows and a.variant in ('scalar-mask', 'integer')
        if individual:
            import check_later
            kernels.update(check_later.programs(assemble_fixture, folder, a.mingw_bin.resolve(), a.variant, a.wow64))
        if windows:
            write_cases(folder, kernels, reference, text_sizes, count)
        elif a.wow64:
            mingw = a.mingw_bin.resolve()
            registers = assemble_fixture(folder, mingw, register_fixture(True), wow64=True)
            lanes = {'wow-lanes-' + width: assemble_fixture(folder, mingw, lane_fixture(width, wow64=True), wow64=True)
                     for width in ('ss', 'sd')} if a.variant else {}
            extra = {}
            if a.variant == 'vector':
                extra['wow-masks'] = assemble_fixture(folder, mingw, mask_fixture(wow64=True), wow64=True)
            if a.variant == 'wow64-absolute':
                extra['wow-absolute'] = assemble_fixture(folder, mingw, absolute_fixture(), wow64=True)
            write_cases(folder, {**kernels, 'wow32': wow_fixture(folder, mingw), 'registers': registers, **lanes, **extra}, reference)
        else:
            assemble(folder, a.mingw_bin.resolve(), kernels, reference, variant=a.variant)
        tools = folder / 'before', folder / 'after'
        build(a.baseline.resolve(), tools[0], False)
        build(a.candidate.resolve(), tools[1], True, rip_loads=a.variant == 'scalar-rip' and not a.wow64,
              vector=a.variant == 'vector', absolute=a.variant == 'wow64-absolute' and a.wow64,
              scalar_mask=a.variant == 'scalar-mask', integer=a.variant == 'integer')
        if individual:
            check_later.verify(tools[1], a.variant, a.wow64)
        if a.standard:
            tools += (folder / 'standard',)
            build(a.candidate.resolve(), tools[2], False)
        timed = tools[0], tools[-1]
        if windows:
            if a.standard:
                windows_bc.run(kernels, reference, tools[:2], 1, None, count)
            windows_bc.run(kernels, reference, timed, a.pairs or 1, a.results, count)
            label = 'compression' if a.windows_compression else 'decoder'
            print(f'Passed Windows x64 {label} output and FPSR checks.')
            return
        for mode in ('on', 'off', 'tso', 'smc', 'map'):
            check('registers', mode, tools, a.check_sections)
        if a.wow64:
            check('registers', 'noafp', tools, a.check_sections)
            for program in extra:
                for mode in ('on', 'off', 'noafp', 'no-tso', 'gpr-tso', 'tso', 'smc', 'map'):
                    check(program, mode, tools, False)
            for mode in ('on', 'off', 'noafp', 'tso', 'smc'):
                check('wow32', mode, tools, False)
                if a.variant:
                    for width in ('ss', 'sd'):
                        check('wow-lanes-' + width, mode, tools, False)
            if a.standard:
                benchmark.run(reference, tools[:2], 1, None)
            benchmark.run(reference, timed, a.pairs or 1, a.results)
            print('Passed i686 register, nonzero guest-window output and FPSR checks.')
            return
        for prefix in ('sse', 'avx'):
            if a.variant:
                for width in ('ss', 'sd'):
                    for mode in ('on', 'off', 'tso', 'smc', 'map'):
                        check(f'{prefix}-lanes-{width}', mode, tools, a.check_sections)
            for width in ('ss', 'sd', 'vector'):
                for mode in ('on', 'off', 'tso', 'smc', 'map'):
                    check(f'{prefix}-{width}', mode, tools, a.check_sections)
        for mode in ('on', 'off', 'smc', 'map'):
            check('fields', mode, tools, a.check_sections)
            check('lea', mode, tools, a.check_sections)
        for mode in ('on', 'off'):
            check('lea-index', mode, tools, a.check_sections)
            check('lea-chain', mode, tools, a.check_sections)
            check('lea-plain', mode, tools, a.check_sections)
        for mode in ('on', 'off', 'smc', 'map'):
            for case in ('move', 'pair', 'memory', 'copy', 'other', 'set', 'high', 'dirty'):
                check('pred-' + case, mode, tools, a.check_sections)
        check('graph', 'on', tools, a.check_sections)
        check('guard', 'on', tools, a.check_sections)
        if a.variant == 'vector':
            for program in ('sse-masks', 'avx-masks', 'avx-movmskpd'):
                for mode in ('on', 'off', 'tso', 'smc', 'map'):
                    check(program, mode, tools, a.check_sections)
        if a.variant == 'scalar-rip':
            for mode in ('on', 'off', 'tso', 'smc', 'map'):
                check('rip-loads', mode, tools, a.check_sections)
                for exe in tools:
                    fault = subprocess.check_output([exe, 'rip-guard', mode], cwd=folder, timeout=15)
                    assert len(fault) == 8 and int.from_bytes(fault, 'little') == 24, (exe.name, mode, fault)
        (folder / 'disk').mkdir()
        check('sse-ss', 'disk', tools, a.check_sections)
        # Only the experimental metadata revision needs a distinct process key.
        dbs = [path for path in (folder / 'disk').glob('*/RWCacheDB_*.foz') if not path.name.endswith('_idx.foz')]
        assert len(dbs) == (1 if a.standard else 2) and len({p.parent for p in dbs}) == 1, dbs
        def retry(exe):
            fault = subprocess.check_output([exe, 'retry', 'on'], cwd=folder, timeout=15)
            assert len(fault) == 8
            return int.from_bytes(fault, 'little')
        if a.standard:
            # The original can retain offsets from the abandoned emission.
            print('Original JIT retry offset:', retry(tools[0]))
        for exe in tools[1:]:
            offset = retry(exe)
            assert offset == 16, (exe.name, 'wrong RIP after JIT retry', offset)
        print('Recovered the first load at guest +16 after JIT retry.')
        if a.pairs:
            if a.standard:
                benchmark.run(reference, tools[:2], 1, None)
            benchmark.run(reference, timed, a.pairs, a.results)
        print('Passed register, scalar lane, bitfields, LEA, shuffle, mask, FPSR, branch, SMC, TSO, code map and page fault checks.')


if __name__ == '__main__':
    main()
