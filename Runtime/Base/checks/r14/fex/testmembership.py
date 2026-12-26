"""Host model exercises the exact reverse-map hint; CI checks the actual include in the variant."""
from pathlib import Path
import sys,subprocess,tempfile,hashlib,json
d=Path('r14/variants')/sys.argv[1];base=Path('r14/fex')
assert d.is_dir() and d.resolve().parent==Path('r14/variants').resolve()
hdr=(base/'membership.hpp').read_text()
h=(d/'FEX/FEXCore/Source/Interface/Core/LookupCache.h').read_text()
assert hdr in h and h.index('BcdRecent->Forget')<h.index('CachedCodePages.erase')
s=Path('r13/fex/verify_members.cpp').read_text().replace('#include "residence.hpp"','#include "membership.hpp"')
s=s.replace('if(j%23==0)page=0;','if (j%3)page=addr>>12;\n    if(j%23==0)page=0;')
i=s.index('  // Find two actual');j=s.index('double timing',i)
s=s[:i]+r'''
  uint64_t keys[5]={0x7ff700000010ULL};
  for(unsigned i=1;i<5;++i) {
    uint64_t trial=keys[i-1]+0x1000;
    while(BcdMembership::Index(trial)!=BcdMembership::Index(keys[0]))++trial;
    keys[i]=trial;
  }
  a.clear();b.clear();
  for(unsigned j=0;j<10000;j++){
    auto x=keys[r()%5],p=x>>12;
    auto u=r()%4;
    for(uint64_t page:{p,p,p+1,p}){a.insert(x,page);b.insert(x,page);}
    if(j%2==0) {
      uint64_t q=keys[u]>>12;
      assert(a.expire(q,q+1)==b.expire(q,q+1));
    }
    if(j%47==0){b.clear();a.clear();}
    assert(a.m==b.m);
  }
  for(auto x:keys){
    auto p=x>>12;
    b.clear();
    assert(b.hints.Register(b.m,x,p));
    assert(!b.hints.Register(b.m,x,p));
    assert(b.hints.Register(b.m,x,p+2));
    assert(b.expire(p+2,p+2).size()==1);
    assert(!b.hints.Register(b.m,x,p));
    assert(b.expire(p,p).size()==1);
    assert(b.hints.Register(b.m,x,p));
    assert(b.m[p].count(x)==1);
    b.clear();assert(b.hints.Register(b.m,x,p));
  }
  std::printf("verified %zu registrations, %zu ranges, 10000 five-way conflicts, cross-page and resets\n",count,expired);
}
'''+s[j:]
out=d/'checks/membership';out.mkdir(parents=True,exist_ok=True)
(out/'fixture.cpp').write_text(s)
(out/'membership.hpp').write_text(hdr)
for k in ('san','timed'):
 flags=['-O1','-g','-fsanitize=address,undefined']if k=='san' else ['-O3']
 subprocess.run(['xcrun','clang++','-std=c++20','-arch','arm64','-Wall','-Wextra','-Werror',*flags,out/'fixture.cpp','-o',out/k],check=True)
 b=subprocess.check_output([out/k]+(['san'] if k=='san'else[]),text=True)
 print(k,b.splitlines()[0]);(out/(k+'.txt')).write_text(b)
assert '10000 five-way' in b
