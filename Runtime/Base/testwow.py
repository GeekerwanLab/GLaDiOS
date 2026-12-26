# SPDX-License-Identifier: GPL-3.0-only
"""Compile the actual 32-bit selector, index, and isolated secondary table as
a host fixture. Verify disk/user opt-outs, full tags, collisions and eviction."""
import tempfile,subprocess as sp,sys,re,json
from pathlib import Path
def exercise(src,config):
 policy=config['policy']
 assert type(policy)==int and 1<=policy<=7
 selector=(src/'Source/Windows/WOW64/Module.cpp').read_text()
 chip='#if defined(FEX_IOS_HOST) && defined(FEX_GUEST_WINDOW) && !defined(ARCHITECTURE_arm64ec)'
 a=selector.index(chip+'\n  {\n    FEX_CONFIG_OPT(ByFile, DISKCACHE);')
 z=selector.index('\n#endif',a)
 branch=selector[a:z+7]
 assert 'BCD_TEST_'not in branch and 'HistoryName'not in branch
 growth=re.findall(r'FEXCore::BcdGrowth=(\d+);',branch)
 assert len(growth)<=1 and ('BCD_DISABLE_EARLY_GROWTH'in branch)==bool(growth)
 if growth:assert re.search(r'g'+growth[0]+r'(?:b16)?(?:t(?:32|64|96|128))?7$',config['tag'])
 delay=re.findall(r'pause_ticks=(\d+)',branch)
 assert len(delay)<=1 and ('BCD_LOCAL_TIMED_HINT_AVAILABLE'in branch)==bool(delay)
 if delay:assert config['tag'].endswith('t'+delay[0]+'7')
 branch=branch.replace('getenv(', 'value(').replace('__asm volatile("mrs %0, CNTFRQ_EL0" : "=r"(Hz));','Hz=hz;')
 assert 'asm volatile' not in branch
 h=(src/'FEXCore/Source/Interface/Core/LookupCache.h').read_text()
 index=h[h.index('static inline uint64_t BcdLookupIndex('):].split('\n}')[0]+'\n}'
 aux=h[h.index('struct alignas(64) BcdSecondary'):].split('\n};')[0]+'\n};'
 assert 'if(BcdFold) A ^= A >> 17;'in index
 assert h.count('[BcdLookupIndex(')==4
 unit=r'''
#include <cstddef>
#include <cstdint>
#include <cassert>
#include <cstring>
#include <cstdio>
#include <memory>
#include <random>
#define FEX_IOS_HOST
#define FEX_GUEST_WINDOW
#define FEX_CONFIG_OPT(LABEL, VAL) auto LABEL=[&]{return VAL;}
namespace LogMan::Msg {template<class...Args> static void EFmt(Args...){}}
namespace FEXCore {
bool BcdFold,BcdMemoRequested,BcdSecond,BcdTimedPause;
unsigned BcdGrowth;
'''+index+'\n'+aux+r'''
}
int main(){
 constexpr unsigned Policy='''+str(policy)+r''';
 const char* opts[]={nullptr,"0","1",""};
 const char* hints[]={nullptr,"0","1","","10","1x"};
 int total=0;
 for(unsigned c=0;c<8;++c)for(auto local:opts)for(auto wow:opts)for(auto growth:opts)
 for(auto permit:hints)for(auto off:hints)for(uint64_t hz:{24000000ULL,1000000000ULL}) {
   ++total;
   FEXCore::BcdTimedPause=false;
   FEXCore::BcdGrowth=0;
   FEXCore::BcdMemoRequested=FEXCore::BcdSecond=FEXCore::BcdFold=true;
   auto value=[&](const char*k) {
     if (!strcmp(k,"MADEIRA_FEX_LOCAL_OFF"))return local;
     if (!strcmp(k,"BCD_DISABLE_EARLY_GROWTH"))return growth;
     if (!strcmp(k,"BCD_LOCAL_TIMED_HINT_AVAILABLE"))return permit;
     if (!strcmp(k,"BCD_DISABLE_TIMED_PAUSE"))return off;
     assert(!strcmp(k,"BCD_DISABLE_WOW_LOOKUP"));
     return wow;
   };
   bool DISKCACHE=c&1,ENABLECODECACHINGWIP=c&2,DISABLEL2CACHE=c&4;
'''+branch+r'''
   const bool active=!(c&3) && !(local&&local[0]=='1') && !(wow&&wow[0]=='1');
   assert(FEXCore::BcdGrowth==(FEXCore::BcdFold&&FEXCore::BcdSecond&&!(growth&&*growth=='1')?SHIP_GROWTH:0u));
   assert(FEXCore::BcdTimedPause==(SHIP_HINT && active && hz==1000000000ULL && permit && !strcmp(permit,"1") && (!off || *off!='1')));
   assert(FEXCore::BcdFold==(active&&!!(Policy&4)));
   assert(FEXCore::BcdMemoRequested==(active&&bool(c&4)&&!!(Policy&1)));
   assert(FEXCore::BcdSecond==(active&&bool(c&4)&&!!(Policy&2)));
 }
 using S=FEXCore::BcdSecondary;
 auto t=std::make_unique<S>();
 using namespace FEXCore;
 std::mt19937 g(1709);
 for(int k=0;k<2;++k) {
  BcdFold=k!=0;
  for(unsigned j=0;j<1000000;++j) {
   const uint64_t a=(uint32_t(g())|1u), b=a^(1ULL<<28);
   assert(b>0 && S::Index(a)==S::Index(b));
   for(int i=13;i<=17;++i) {
    uintptr_t p,offset;
    auto mask=(uintptr_t{1}<<i)-1;
    asm volatile("eor %[fold], %[a], %[a], lsr #17\n"
                 "and %[e], %[m], %[fold], lsl #4\n"
                  : [fold]"=&r"(p),[e]"=&r"(offset):[a]"r"(a),[m]"r"(mask<<4));
    assert(BcdLookupIndex(a,mask)*16==(BcdFold?offset:((a&mask)<<4)));
   }
   auto &v=t->Table[S::Index(a)];
   t->Publish(a,1024); assert(v.Guest==a && v.Host==1024);
   t->Publish(b,2048); t->Forget(a); assert(v.Guest==b && v.Host==2048);
   t->Forget(b);assert(!v.Guest);
   t->Publish(a,0);assert(!v.Guest);
  }
 }
 t->Publish(1,1024);t->Reset();
 for(const auto &v:t->Table)assert(!v.Guest);
 assert(total==36864);
 printf("WOW64 passed %d selector states, 10M indexed probes and 2M full-tag collision + eviction cycles\n",total);
}
'''
 unit=unit.replace('SHIP_GROWTH',(growth or ['0'])[0]+'u').replace('SHIP_HINT',str(int(bool(delay))))
 with tempfile.TemporaryDirectory(prefix='wowcheck-')as t:
  f=Path(t)/'test.cpp';f.write_text(unit)
  for flags in [['-O3'],['-O1','-fsanitize=address,undefined']]:
   p=Path(t)/'compare'
   sp.run(['xcrun','clang++','-arch','arm64','-std=c++20','-Wall','-Wextra','-Werror',*flags,f,'-o',p],check=True)
   sp.run([p],check=True,timeout=60)
if __name__=='__main__':
 if not __debug__:raise SystemExit('Requires Python assertions')
 exercise(Path(sys.argv[1])/'FEX',json.loads(Path(sys.argv[2]).read_text()))
