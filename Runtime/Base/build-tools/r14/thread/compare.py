from apply import functions
from reference import *
from collections import Counter
import runpy
vx=runpy.run_path('../math/verify.py')
def files(k):
 return PE('out/'+k+('.usd.dll' if k=='kernel32' else '.original.dll')),PE('out/'+k+'.thread.dll')
if __name__=='__main__':
 for k,d in functions.items():
  p,q=files(k)
  bad=Counter();miss=[];headers=Counter()
  for a,b,t in p.cm:
   if t!=1:continue
   for j in range(a,a+b,4):
    u=p.u(p.off(j));v=q.u(q.off(j))
    if u!=v: bad[(hex(u&0xffc003ff),(v-u)>>10)]+=1
  for nm in p.exports:
   if nm in d:continue
   try:
    x,y=[vx['signature'](pe,nm)for pe in (p,q)]
    headers[x[0],y==x]+=1
    if x!=y:miss.append((nm,x[0],p.exports[nm],q.exports[nm]))
   except Exception as e:
    headers[str(e)[:13]]+=1
  print(k,bad.most_common(8),len(bad),'entries',headers,miss[:2])

