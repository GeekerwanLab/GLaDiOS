#!/usr/bin/env python3
"""Lossless repack for local, signed, non-ZIP64 BCD IPAs. Keeps every resource."""
import zlib
import argparse, concurrent.futures, ctypes as c, hashlib, os, struct, subprocess, tempfile, zipfile
from pathlib import Path

DEFAULT_LIB=Path('/opt/homebrew/lib/libdeflate.dylib')

def check(ok, message):
    if not ok:
        raise ValueError(message)

def compression(path):
    lib=c.CDLL(str(path.resolve(strict=True)))
    ptr,size=c.c_void_p,c.c_size_t
    alloc=lib.libdeflate_alloc_compressor
    alloc.argtypes,alloc.restype=[c.c_int],ptr
    encode=lib.libdeflate_deflate_compress
    encode.argtypes,encode.restype=[ptr,ptr,size,ptr,size],size
    free=lib.libdeflate_free_compressor
    free.argtypes,free.restype=[ptr],None
    def smaller(raw,limit):
        h=alloc(12)
        if not h:
            raise MemoryError()
        try:
            buf=c.create_string_buffer(limit)
            n=encode(h,raw,len(raw),buf,limit)
            return buf.raw[:n] if n else None
        finally:
            free(h)
    return smaller

def signature(new):
    with tempfile.TemporaryDirectory(dir=new.parent) as t:
        subprocess.run(['ditto','-x','-k',new,t],check=True)
        subprocess.run(['codesign','--verify','--strict','--deep',Path(t)/'Payload/Madeira.app'],check=True)

def verify(old,new):
    with zipfile.ZipFile(old) as a,zipfile.ZipFile(new) as b:
        check(a.namelist()==b.namelist() and len(set(a.namelist()))==len(a.namelist()),'Member list changed')
        for x,y in zip(a.infolist(),b.infolist()):
            check(x.filename.startswith('Payload/Madeira.app/') or x.filename=='Payload/', 'Unexpected content')
            check('..' not in x.filename.split('/') and '\\' not in x.filename,'Invalid path')
            for k in ('external_attr','extra','date_time','CRC','file_size','compress_type','comment'):
                check(getattr(x,k)==getattr(y,k),x.filename)
            check(a.read(x)==b.read(y),x.filename)
    signature(new)
    print(len(b.infolist()),'entries identical, deep signature OK')

def pack(src,dest,lib,workers):
    check(not dest.exists() and not dest.is_symlink(),'Choose a fresh destination')
    smaller=compression(lib)
    raw=src.read_bytes()
    footer=bytearray(raw[-22:])
    check(footer[:8]==b'PK\x05\x06\0\0\0\0' and footer[-2:]==b'\0\0','Need a plain single-volume ZIP')
    with zipfile.ZipFile(src) as z, tempfile.TemporaryDirectory(dir=dest.parent) as t:
        items=z.infolist()
        check(0<len(items)<65535 and items[0].header_offset==0 and len(raw)<2**32,'Unsupported ZIP layout')
        central=bytearray(raw[z.start_dir:-22])
        def member(m):
            p=m.header_offset
            check(raw[p:p+4]==b'PK\x03\x04' and m.flag_bits in (0,2,4,6) and m.compress_type in (0,8),'Unsupported member')
            start=p+30+sum(struct.unpack_from('<HH',raw,p+26))
            header=bytearray(raw[p:start])
            body=raw[start:start+m.compress_size]
            if m.compress_type==8 and len(body)>32:
                # No shared ZipFile cursor. Python 3.9 can return a different
                # member's bytes to an overlapping read from the same archive.
                payload=zlib.decompress(body,-15)
                check(len(payload)==m.file_size and zlib.crc32(payload)==m.CRC,'Invalid input stream')
                body=smaller(payload,len(body)-1) or body
            return header,body
        output=Path(t)/'release.ipa'
        o=0
        total=0
        with output.open('xb') as f, concurrent.futures.ThreadPoolExecutor(workers) as pool:
            for m,(header,body) in zip(items,pool.map(member,items)):
                check(m.header_offset==total and central[o:o+4]==b'PK\x01\x02','Unexpected padding or file order')
                check(struct.unpack_from('<I',central,o+42)[0]==total,'Bad header offset')
                total+=len(header)+m.compress_size
                if len(body)<m.compress_size:
                    struct.pack_into('<H',header,6,2)
                    struct.pack_into('<H',central,o+8,2)
                    struct.pack_into('<I',header,18,len(body))
                    struct.pack_into('<I',central,o+20,len(body))
                struct.pack_into('<I',central,o+42,f.tell())
                o+=46+sum(struct.unpack_from('<HHH',central,o+28))
                f.write(header)
                f.write(body)
            check(o==len(central) and total==z.start_dir,'Bad central directory')
            struct.pack_into('<I',footer,16,f.tell())
            f.write(central)
            f.write(footer)
            f.flush()
            os.fsync(f.fileno())
        verify(src,output)
        check(output.stat().st_size<=len(raw),'Size increased')
        os.link(output,dest)
    print('Bytes',len(raw),'->',dest.stat().st_size,hashlib.sha256(dest.read_bytes()).hexdigest())

def from_build(staging,dest,lib=DEFAULT_LIB,workers=6):
    """Keep intermediate packaging outside the signed payload."""
    staging=staging.resolve(strict=True)
    dest=dest.absolute()
    check(not dest.exists() and not dest.is_symlink(),'Choose a fresh destination')
    payload=staging/'Payload'
    check(payload.resolve()==payload and not dest.resolve().is_relative_to(payload),'Unsafe path')
    app=payload/'Madeira.app'
    check(app.is_dir() and not app.is_symlink() and list(payload.iterdir())==[app],'Expected one BCD app')
    subprocess.run(['codesign','--verify','--deep','--strict',app],check=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as directory:
        raw=Path(directory)/'input.ipa'
        fast=lib.is_file()
        subprocess.run(['/usr/bin/zip','-qry1' if fast else '-qry9',raw,'Payload'],cwd=staging,check=True)
        if fast:
            pack(raw,dest,lib,workers)
        else:
            with zipfile.ZipFile(raw) as z:
                check(z.testzip() is None,'Damaged fallback package')
                for item in z.infolist():
                    p=staging/item.filename
                    if p.is_file() and not p.is_symlink():
                        check(p.read_bytes()==z.read(item),item.filename)
            signature(raw)
            os.link(raw,dest)

if __name__=='__main__':
    os.umask(0o077)
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('source',type=Path)
    p.add_argument('destination',type=Path)
    p.add_argument('--library',type=Path,default=DEFAULT_LIB)
    p.add_argument('--workers',type=int,choices=range(1,13),default=6)
    args=p.parse_args()
    action=from_build if args.source.is_dir() else pack
    action(args.source.resolve(strict=True),args.destination.absolute(),args.library,args.workers)
