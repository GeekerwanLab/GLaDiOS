#!/usr/bin/env python3
"""Check x64 function bytes, ABI and ARM64EC redirections of a BCD Wine UCRT build."""
import hashlib, os, re, struct, subprocess, sys
from pathlib import Path


class PE:
    def __init__(self, path):
        self.path = Path(path)
        self.d = self.path.read_bytes()
        u = self.u
        pe = u(0x3C)
        opt = pe + 24
        if self.d[pe:pe+4] != b'PE\0\0' or self.h(opt) != 0x20b:
            raise ValueError('expected a PE32+ binary')
        self.machine = self.h(pe + 4)
        if self.machine not in (0x8664, 0xa641):
            raise ValueError('unexpected image machine')
        ibase = struct.unpack_from('<Q', self.d, opt + 24)[0]
        self.soi = u(opt + 56)
        self.sects = {}
        for i in range(self.h(pe + 6)):
            loc = opt + self.h(pe + 20) + i * 40
            name, _, rva, size, start = struct.unpack_from('<8sIIII', self.d, loc)
            self.sects[name.rstrip(b'\0').decode()] = (rva, size, start)
        exp = self.off(u(opt + 112))
        self.ord_base = u(exp + 16)
        self.nexport = u(exp + 20)
        idx, names, ords = (self.off(u(exp + i)) for i in (28, 32, 36))
        self.exports = {}
        self.ordinals = {}
        for i in range(u(exp + 24)):
            start = self.off(u(names+i*4))
            name = self.d[start:self.d.index(b'\0', start)].decode()
            ordinal = self.h(ords+i*2)
            self.ordinals[name] = self.ord_base + ordinal
            self.exports[name] = u(idx+ordinal*4)
        cfg = self.off(u(opt + 112 + 80))
        m = self.off(struct.unpack_from('<Q', self.d, cfg + 200)[0] - ibase)
        if u(m) not in (1, 2):
            raise ValueError('unexpected CHPE metadata version')
        cm = self.off(u(m+4))
        self.cm = [(u(cm+i*8) & ~3, u(cm+i*8+4), u(cm+i*8) & 3) for i in range(u(m+8))]
        rd = self.off(u(m+16))
        self.redirs = {u(rd+8*i):u(rd+8*i+4) for i in range(u(m+52))}
        self.native = {n:self.redirs[rva] for n,rva in self.exports.items() if rva in self.redirs}
        imports = subprocess.check_output(['llvm-readobj','--coff-imports',str(path)],text=True)
        self.imports = [s.rstrip() for s in imports.splitlines() if 'Name:' in s or 'Symbol:' in s]

    def u(self, idx):
        return struct.unpack_from('<I', self.d, idx)[0]

    def h(self, idx):
        return struct.unpack_from('<H', self.d, idx)[0]

    def off(self, rva):
        for start, size, loc in self.sects.values():
            if start <= rva < start+size:
                return loc + (rva-start)
        raise ValueError('invalid RVA %#x' % rva)

    def code(self, rva, length):
        start = self.off(rva)
        return self.d[start:start+length]

    def kind(self, addr):
        kinds = [k for start,size,k in self.cm if start <= addr < start+size]
        if len(kinds) != 1:
            raise ValueError('invalid code range count')
        return kinds[0]

    def section(self, addr):
        return next(name for name,(start,size,_) in self.sects.items() if start <= addr < start+size)



def check(ok, why):
    if not ok:
        raise ValueError(why)
