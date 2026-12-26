# SPDX-License-Identifier: GPL-3.0-only
"""Build actual x86/x64 heuristic in a test runner and race the cross-TU counter.
The runner sets up a fresh budget before each test. The product never resets it."""
from pathlib import Path
import subprocess,sys,tempfile,re,runpy
def source(t):
 return t[t.index('// An early change from N to 2*N rows'):].split('static inline bool BcdBurst',1)[0].strip()
def run():
 assert __debug__
 if len(sys.argv)==3:
  header='FEX/FEXCore/Source/Interface/Core/LookupCache.h'
  a,b=((Path(folder)/header).read_text()for folder in sys.argv[1:])
  assert source(a)==source(b)
  from testdata import frame as code
 else:raise SystemExit('Use host_checks.py with both patched source trees.')
 with tempfile.TemporaryDirectory()as td:
  d=Path(td)
  common=d/'credit.h'
  common.write_text('#include <atomic>\n#include <cstdint>\n'+source(a))
  peer=d/'peer.cpp'
  peer.write_text('#include "credit.h"\nbool peer(uint64_t n){return BcdCanGrow(n);}\n')
  main=d/'threads.cpp'
  main.write_text(r'''#include "credit.h"
#include <thread>
#include <cassert>
#include <cstdio>
#include <array>
bool peer(uint64_t n);
int main(){
  assert(BcdRemainingRows.load()==1048576);
  for(auto bad:{uint64_t{0},uint64_t{1},uint64_t{8191},uint64_t{8193},uint64_t{131072},UINT64_MAX})
    assert(!BcdCanGrow(bad)&&!peer(bad)&&BcdRemainingRows.load()==1048576);
  for(unsigned rep=0;rep<32;rep++){
    BcdRemainingRows.store(1u<<20);
    std::array<std::thread,12> threads;
    std::array<uint32_t,12> grants{};
    std::atomic<int> ready=0;
    for(unsigned i=0;i<threads.size();i++)threads[i]=std::thread([&,i]{
      ready.fetch_add(1);
      while(ready.load()!=12)std::this_thread::yield();
      for(unsigned k=0;k<8000;k++){
        unsigned cost=8192u<<((i+rep+k)%4);
        bool ok=(i%2?peer(cost):BcdCanGrow(cost));
        if(ok)grants[i]+=cost;
      }
    });
    for(auto& t:threads)t.join();
    unsigned sum=0;for(auto s:grants)sum+=s;
    assert(sum==1048576&&BcdRemainingRows.load()==0&&!peer(8192));
  }
  puts("PASS 3072000 charges over 12 threads and 2 translation units");
}''')
  for v,flags in [('rel',['-O3']),('san',['-O1','-fsanitize=address,undefined','-fno-sanitize-recover=all']),('race',['-O1','-fsanitize=thread'])]:
   def build(path,*sources):
    subprocess.run(['xcrun','clang++','-std=c++20','-Wall','-Wextra','-Werror',*flags,*sources,'-o',path],check=True)
    subprocess.run([path],check=True,timeout=60)
   build(d/v,main,peer)
   if v=='race':continue
   for x,mac in ((a,'ARCHITECTURE_arm64ec'),(b,'FEX_GUEST_WINDOW')):
    h=x
    helper=h[h.index('static inline bool BcdBurst'):].split('\n}',1)[0]+'\n}'
    body=h[h.index('    bool BcdQuick=false;'):].split('      L2L3CacheHits = 0;',1)[0]+'      L2L3CacheHits = 0;\n    }'
    assert body.count('BcdCanGrow(CurrentL1Entries)')==1
    lead='  uint32_t allowance=(old%7==1?0:old%7==2?initial-1:old%7==3?initial:1048576);\n  BcdRemainingRows.store(allowance);\n'
    src='#include "credit.h"\n'+code.replace('@ARCH@','#define '+mac+' 1').replace('@HELPER@',helper).replace('@BODY@',lead+body)
    src=src.replace('old>=limit[BcdGrowth];','old>=limit[BcdGrowth] && initial<=allowance;\n  assert(BcdRemainingRows.load()==allowance-(early?initial:0));')
    assert src.count('initial<=allowance')==1
    p=d/'timing.cpp';p.write_text(src)
    build(d/'timing',p)
if __name__=='__main__':run()
