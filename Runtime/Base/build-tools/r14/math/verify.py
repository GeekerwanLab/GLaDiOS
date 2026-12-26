#!/usr/bin/env python3
"""Check the six x64 UCRT wrappers and all existing ARM64EC redirections."""
import os,sys,struct,hashlib
from collections import Counter
from pathlib import Path
from pe import PE,check
names=('_finite','_finitef','_isnan','_isnanf','_fpclass','_fpclassf')

def signature(pe, name):
    """Canonicalize relative targets and verify each generated thunk."""
    rva = pe.exports[name]
    sect = pe.section(rva)
    if sect == '.hexpthk':
        insn = pe.code(rva, 14)
        check(insn[:10] == bytes.fromhex('488bc448895820555de9'), 'unknown EC export thunk '+name)
        target = rva + 14 + struct.unpack_from('<i',insn,10)[0]
        check(target == pe.native[name], 'EC redirect disagrees with branch '+name)
        return ('native',target)
    if sect == '.text':
        if pe.code(rva,4)==bytes.fromhex('4883ec28'):
            return ('stub',rva,pe.code(rva,24))
        code = pe.code(rva,6)
        check(code[:2] == b'\xff\x25', 'unknown x64 import stub '+name)
        return ('import', rva + 6 + struct.unpack_from('<i',code,2)[0])
    if sect == '.rdata':
        start = pe.off(rva)
        return ('forward', pe.d[start:pe.d.index(b'\0',start)])
    if sect == '.data' and name == '_wctype':
        return ('data', rva, pe.code(rva,512))
    raise ValueError('unexpected export '+name)


def object_bodies(path):
    d=path.read_bytes()
    arch,nsects=struct.unpack_from('<HH',d)
    check(arch==0x8664,'wrong COFF architecture')
    result=[]
    for i in range(nsects):
        s=20+i*40
        name,_,_,length,offset=struct.unpack_from('<8s4I',d,s)
        if name.rstrip(b'\0')==b'.text' and length:
            check(struct.unpack_from('<H',d,s+32)[0]==0,'unexpected relocations')
            result.append(d[offset:offset+length])
    check(len(result)==len(names),'wrong body count')
    return dict(zip(names,result))

def verify(dll,obj,dest):
    control=PE('out/retained.dll')
    previous=PE(Path(os.environ['SHIP'])/'ucrtbase.dll')
    v=PE(dll)
    bodies=object_bodies(obj)
    check(v.machine==previous.machine==control.machine,'PE machine')
    check(v.soi==previous.soi==control.soi,'SizeOfImage')
    check(v.ordinals==previous.ordinals==control.ordinals and v.nexport==2487,'ordinal/name')
    check(v.imports==previous.imports==control.imports,'imports')
    check(v.native==previous.native==control.native,'native targets')
    check(sorted(v.redirs.values())==sorted(previous.redirs.values())==sorted(control.redirs.values()),'CHPE redirect targets')
    check(len(v.redirs)==2216 and list(v.redirs)==sorted(v.redirs),'CHPE redirect list')
    print(f'exports={v.nexport} CHPE redirections={len(v.redirs)} names={len(v.native)} imports and native targets match BCD 1023')
    checks=Counter()
    for name in v.ordinals:
        if name in names: continue
        sig=signature(v,name)
        check(sig==signature(previous,name)==signature(control,name),'changed '+name)
        checks[sig[0]]+=1
    print('other exports',sum(checks.values()),dict(checks))
    ranges=lambda pe:[(a,b) for a,b,k in pe.cm if k==1]
    check(ranges(v)==ranges(previous),'ARM64EC code map')
    delta=v.exports['setjmp']-previous.exports['setjmp']
    shifts=[]
    for start,size in ranges(v):
        for rva in range(start,start+size,4):
            left,right=previous.u(previous.off(rva)),v.u(v.off(rva))
            if left==right: continue
            check(left & 0xffc003ff == 0x9100016b and right-left==delta<<10,'changed native code '+hex(rva))
            shifts.append(rva)
    check(shifts==[0x8f294,0x8f2e4,0x8f30c,0x8f84c,0x8f874],'changed relocation set')
    print(f'whole ARM64EC range matches except 5 ADD x11,x11,#imm relocations (+{delta})')
    assembly=['.text']
    for name,body in bodies.items():
        r=v.exports[name]
        check(v.section(r)=='.text' and v.kind(r)==2 and v.kind(r+len(body)-1)==2,'x64 section '+name)
        check(v.kind(v.native[name])==1,'native CHPE '+name)
        linked=v.code(r,len(body))
        check(linked==body and linked[-1]==0xc3,'COFF mismatch '+name)
        print(f'{name:12s} ordinal={v.ordinals[name]} x64=0x{r:x} ARM64EC=0x{v.native[name]:x} bytes={len(body)}')
        dest.joinpath(name+'.bin').write_bytes(linked)
        assembly+=['.p2align 5','.globl _candidate'+name,'_candidate'+name+':', '.byte '+','.join(str(b) for b in linked)]
    (dest/'linked.s').write_text('\n'.join(assembly)+'\n')
    check(len(v.d)==len(previous.d) and len(v.d)>=v.soi+65536, 'unexpected padded size')
    check(checks['stub']==262,'Wine 12 stub count')
    print('size',dll.stat().st_size,'sha256',hashlib.sha256(dll.read_bytes()).hexdigest())

if __name__=='__main__': verify(*map(Path,sys.argv[1:]))
