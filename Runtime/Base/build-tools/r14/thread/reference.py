"""Reproducible Wine binaries, normalize only link time and CodeView GUID fragment."""
from pathlib import Path
import hashlib,os,sys
sys.path.insert(0,'../math')
from pe import PE
ship=Path(os.environ['SHIP'])
def norm(f):
 p=PE(f)
 d=bytearray(p.d)
 nt=p.u(0x3c)
 idx=nt+24+112+6*8
 assert p.u(idx+4)==28
 dbg=p.off(p.u(idx))
 cv=p.off(p.u(dbg+20))
 assert p.u(dbg+12)==2
 assert p.u(nt+8)==p.u(dbg+4)
 assert d[cv:cv+4]==b'RSDS' and d[cv+12:cv+20]==b'LLD PDB.'
 for i,n in [(nt+8,4),(dbg+4,4),(cv+4,8)]: d[i:i+n]=bytes(n)
 return d
def digest(buf):return hashlib.sha256(buf).hexdigest()
def match(a,b):
 aa=norm(a);bb=norm(b);ok=aa==bb
 if ok:print(a.name,b.name,'matched',len(aa),digest(aa))
 else:
  diff=[i for i,(x,y) in enumerate(zip(aa,bb)) if x!=y]
  print(a.name,b.name,'different',len(aa),len(bb),len(diff),[hex(i)for i in diff[:4]])
 return ok
if __name__=='__main__':
 for k in ['kernelbase','kernel32']:
  stock=Path(f'out/{k}.original.dll')
  for f in sorted(ship.glob(k+'*.dll')): match(stock,f)
 if Path('out/kernel32.usd.dll').exists():
  assert match(Path('out/kernel32.usd.dll'),ship/'kernel32-usd.dll')

