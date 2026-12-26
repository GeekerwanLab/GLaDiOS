#!/usr/bin/env python3
"""Lossless repack for local, signed, non-ZIP64 BCD IPAs. Keeps every resource."""
import zlib
import argparse, concurrent.futures, ctypes as c, hashlib, os, struct, subprocess, tempfile, zipfile
from collections import deque
from pathlib import Path

DEFAULT_LIB=Path('/opt/homebrew/lib/libdeflate.dylib')
CHUNK=1024*1024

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
            return buf[:n] if n else None
        finally:
            free(h)
    return smaller

def signature(new):
    with tempfile.TemporaryDirectory(dir=new.parent) as t:
        subprocess.run(['ditto','-x','-k',new,t],check=True)
        subprocess.run(['codesign','--verify','--strict','--deep',Path(t)/'Payload/Madeira.app'],check=True)

def compare(a,b,name):
    while True:
        block=a.read(CHUNK)
        check(block==b.read(CHUNK),name)
        if not block:
            return

def verify(old,new):
    with zipfile.ZipFile(old) as a,zipfile.ZipFile(new) as b:
        check(a.namelist()==b.namelist() and len(set(a.namelist()))==len(a.namelist()),'Member list changed')
        for x,y in zip(a.infolist(),b.infolist()):
            check(x.filename.startswith('Payload/Madeira.app/') or x.filename=='Payload/', 'Unexpected content')
            check('..' not in x.filename.split('/') and '\\' not in x.filename,'Invalid path')
            for k in ('external_attr','extra','date_time','CRC','file_size','compress_type','comment'):
                check(getattr(x,k)==getattr(y,k),x.filename)
            with a.open(x) as left,b.open(y) as right:
                compare(left,right,x.filename)
    signature(new)
    print(len(b.infolist()),'entries identical, deep signature OK')

def ordered(pool,fn,items,limit):
    # Python 3.9's Executor.map submits everything, even behind a slow first member.
    pending=deque()
    for item in items:
        pending.append(pool.submit(fn,item))
        if len(pending)==limit:
            yield pending.popleft().result()
    while pending:
        yield pending.popleft().result()

def copy_original(src,out,offset,remaining):
    # Unchanged members need no body in the worker queue, even for a large stored file.
    src.seek(offset)
    while remaining:
        block=src.read(min(CHUNK,remaining))
        check(block,'Truncated member')
        out.write(block)
        remaining-=len(block)

def pack(src,dest,lib,workers):
    check(not dest.exists() and not dest.is_symlink(),'Choose a fresh destination')
    smaller=compression(lib)
    with src.open('rb') as raw, tempfile.TemporaryDirectory(dir=dest.parent) as t:
        size=raw.seek(0,os.SEEK_END)
        check(size<2**32,'Unsupported ZIP layout')
        raw.seek(max(0,size-22))
        footer=bytearray(raw.read(22))
        check(footer[:8]==b'PK\x05\x06\0\0\0\0' and footer[-2:]==b'\0\0','Need a plain single-volume ZIP')
        with zipfile.ZipFile(raw) as z:
            items=z.infolist()
            check(0<len(items)<65535 and items[0].header_offset==0,'Unsupported ZIP layout')
            start_dir=z.start_dir
        raw.seek(start_dir)
        central=bytearray(raw.read(size-22-start_dir))
        def read_header(m):
            raw.seek(m.header_offset)
            header=bytearray(raw.read(30))
            check(len(header)==30 and header[:4]==b'PK\x03\x04' and m.flag_bits in (0,2,4,6)
                  and m.compress_type in (0,8),'Unsupported member')
            extra=sum(struct.unpack_from('<HH',header,26))
            header.extend(raw.read(extra))
            check(len(header)==30+extra,'Truncated member header')
            return header
        def reencode(m):
            return m.compress_type==8 and m.compress_size>32
        def candidates():
            # Read small bodies alongside their headers. Larger members wait for
            # a worker so a blocked queue never holds all their input buffers.
            for m in items:
                if reencode(m):
                    header=read_header(m)
                    data=raw.read(m.compress_size) if m.compress_size<=64*1024 else None
                    yield m,header,data
        def member(job):
            m,header,data=job
            if data is None:
                # Never share a file cursor across threads.
                with src.open('rb') as stream:
                    stream.seek(m.header_offset+len(header))
                    data=stream.read(m.compress_size)
            check(len(data)==m.compress_size,'Truncated member')
            payload=zlib.decompress(data,-15)
            del data
            check(len(payload)==m.file_size and zlib.crc32(payload)==m.CRC,'Invalid input stream')
            return header,smaller(payload,m.compress_size-1)
        output=Path(t)/'release.ipa'
        o=0
        total=0
        with output.open('xb') as f, concurrent.futures.ThreadPoolExecutor(workers) as pool:
            # Keep workers busy across runs of small members behind a large one.
            compressed=ordered(pool,member,candidates(),4*workers)
            for m in items:
                # Stored and tiny entries are copied inline without worker or cursor setup.
                header,body=next(compressed) if reencode(m) else (read_header(m),None)
                check(m.header_offset==total and central[o:o+4]==b'PK\x01\x02','Unexpected padding or file order')
                check(struct.unpack_from('<I',central,o+42)[0]==total,'Bad header offset')
                total+=len(header)+m.compress_size
                if body is not None:
                    struct.pack_into('<H',header,6,2)
                    struct.pack_into('<H',central,o+8,2)
                    struct.pack_into('<I',header,18,len(body))
                    struct.pack_into('<I',central,o+20,len(body))
                struct.pack_into('<I',central,o+42,f.tell())
                o+=46+sum(struct.unpack_from('<HHH',central,o+28))
                f.write(header)
                if body is not None:
                    f.write(body)
                else:
                    copy_original(raw,f,m.header_offset+len(header),m.compress_size)
            check(o==len(central) and total==start_dir,'Bad central directory')
            struct.pack_into('<I',footer,16,f.tell())
            f.write(central)
            f.write(footer)
            f.flush()
            os.fsync(f.fileno())
        verify(src,output)
        check(output.stat().st_size<=size,'Size increased')
        digest=hashlib.sha256()
        with output.open('rb') as f:
            for block in iter(lambda:f.read(CHUNK),b''):
                digest.update(block)
        os.link(output,dest)
    print('Bytes',size,'->',dest.stat().st_size,digest.hexdigest())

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
                        with p.open('rb') as left,z.open(item) as right:
                            compare(left,right,item.filename)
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
