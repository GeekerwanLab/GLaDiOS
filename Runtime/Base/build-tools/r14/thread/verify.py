"""Verify loader routing and execute the exact x64 bytes in a synthetic per-thread TEB."""
from compare import *
from unicorn import Uc, UC_ARCH_X86, UC_MODE_64, UC_PROT_READ, UC_PROT_EXEC
from unicorn.x86_const import *
import random,struct
def address(pe,j):
 op=pe.u(pe.off(j-4))
 add=pe.u(pe.off(j))
 assert op&0x9f000000==0x90000000 and add&0xffc00000==0x91000000
 assert op&31 == add&31 == (add>>5)&31
 delta=(((op>>5)&0x7ffff)<<2)|((op>>29)&3)
 if delta&0x100000:delta-=0x200000
 return ((j-4)&~4095)+(delta<<12)+((add>>10)&4095)
def integrity(k):
 p,q=files(k)
 orig=Path(os.environ['SHIP'])/(k+('-usd.dll' if k=='kernel32' else '.dll'))
 assert norm(p.path)==norm(orig)
 assert len(p.d)==len(q.d) and q.machine==p.machine and q.soi==p.soi
 assert p.ordinals==q.ordinals and p.nexport==q.nexport
 assert p.imports==q.imports and p.native==q.native and len(p.redirs)==len(q.redirs)
 assert set(p.native.values())==set(p.redirs.values()) or sorted(q.redirs.values())==sorted(p.redirs.values())
 assert sorted(q.redirs.values())==sorted(p.redirs.values())
 assert [r for r in p.cm if r[2]==1]==[r for r in q.cm if r[2]==1]
 for name in p.exports:
  if name in functions[k]:continue
  assert vx['signature'](p,name)==vx['signature'](q,name),name
 rel={};diff=[]
 for a,b,t in p.cm:
  if t!=1:continue
  for j in range(a,a+b,4):
   x=p.u(p.off(j));y=q.u(q.off(j))
   if x==y:continue
   if x&0x9f000000==0x90000000:
    assert y&0x9f00001f==x&0x9f00001f
    assert p.u(p.off(j+4))!=q.u(q.off(j+4))
    continue
   assert x&0xffc003ff==y&0xffc003ff
   l=address(p,j);r=address(q,j)
   rel[l]=r;diff.append((j,l,r))
   assert p.section(l)==q.section(r)=='.text' and r-l==(16 if k=='kernel32' else 80)
   assert p.kind(l)==q.kind(r)==2
   if p.code(l,2)==b'\xff\x25':
    def slot(v,t):return t+6+struct.unpack_from('<i',v.code(t,6),2)[0]
    assert q.code(r,2)==b'\xff\x25' and slot(p,l)==slot(q,r)
   else:
    assert p.code(l,8)==q.code(r,8)
 assert len(diff)==(146 if k=='kernel32' else 8)
 n=next(iter(functions[k]))
 obj=Path(os.environ['B'])/'dlls'/k/'arm64ec-windows/x64thread.o'
 vx['object_bodies'].__globals__['names']=(n,)
 body=vx['object_bodies'](obj)[n]
 slot=q.exports[n]
 assert q.kind(slot)==2 and q.kind(q.native[n])==1
 assert q.code(slot,len(body))==body and body[-1]==0xc3
 assert q.kind(q.native[n])==p.kind(p.native[n])==1
 print(k,n,q.nexport,'exports',len(q.redirs),'native redirects',len(diff),'relocations',len(body),'bytes',digest(q.d))
 return body
if __name__=='__main__':
 bodies={k:integrity(k)for k in functions}

def simulate(bodies):
 rng=random.Random(0xBC01223);u=Uc(UC_ARCH_X86,UC_MODE_64)
 code=0x11000000;ret=code+0xff0;sp=0x12100808
 u.mem_map(code,0x1000);u.mem_map(sp&~4095,4096)
 u.mem_write(code,bodies['kernelbase']);u.mem_write(code+0x400,bodies['kernel32'])
 u.mem_protect(code,4096,UC_PROT_EXEC|UC_PROT_READ)
 u.mem_write(sp,struct.pack('<Q',ret))
 keep=[UC_X86_REG_RBX,UC_X86_REG_RBP,UC_X86_REG_RDI,UC_X86_REG_RSI,UC_X86_REG_R12,UC_X86_REG_R13,UC_X86_REG_R14,UC_X86_REG_R15]
 vals=[rng.getrandbits(64)for _ in keep]
 for reg,val in zip(keep,vals):u.reg_write(reg,val)
 n=0
 def call(entry,idx):
  u.reg_write(UC_X86_REG_RAX,0xfefefefefefefefe)
  u.reg_write(UC_X86_REG_RSP,sp)
  u.reg_write(UC_X86_REG_RCX,idx)
  u.emu_start(entry,ret,count=18)
  assert u.reg_read(UC_X86_REG_RIP)==ret and u.reg_read(UC_X86_REG_RSP)==sp+8
  return u.reg_read(UC_X86_REG_RAX)
 base=0x6500000000
 for t in range(4):
  g=base+t*0x10000;exp=g+0x4000 if t&1 else 0
  u.mem_map(g,0x2000)
  u.reg_write(UC_X86_REG_GS_BASE,g)
  teb=bytearray(rng.randbytes(8192))
  tid=[0,12345,0x7fffffff,0xffffffff][t]
  slots=[rng.getrandbits(64) if (i+t)%7 else 0 for i in range(1088)]
  struct.pack_into('<I',teb,0x48,tid)
  struct.pack_into('<64Q',teb,0x1480,*slots[:64])
  struct.pack_into('<Q',teb,0x1780,exp)
  if exp:
   u.mem_map(exp,8192)
   u.mem_write(exp,struct.pack('<1024Q',*slots[64:]))
   u.mem_protect(exp,8192,UC_PROT_READ)
  u.mem_write(g,bytes(teb))
  for hi in (0,0xffffffff,0x84710452):
   for idx in list(range(1100))+[0x7fffffff,0x80000000,0xfffffffe,0xffffffff]+[rng.getrandbits(32) for _ in range(1024)]:
    last=rng.getrandbits(32)
    u.mem_write(g+0x68,struct.pack('<I',last))
    assert call(code+0x400,idx)==tid
    assert struct.unpack('<I',u.mem_read(g+0x68,4))[0]==last
    expected=slots[idx] if idx<64 or (idx<1088 and exp) else 0
    assert call(code,(hi<<32)|idx)==expected
    assert struct.unpack('<I',u.mem_read(g+0x68,4))[0]==(0 if idx<1088 else 87)
    n+=1
   got=u.mem_read(g,len(teb))
   assert got[:0x68]==teb[:0x68] and got[0x6c:]==teb[0x6c:]
   assert [u.reg_read(r)for r in keep]==vals
   assert u.reg_read(UC_X86_REG_GS_BASE)==g
 print('verified',n,'TLS and',n,'thread ID calls on 4 TEBs, no mismatches')
if __name__=='__main__':simulate(bodies)

