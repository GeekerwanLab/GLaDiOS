# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the shipped selector logic, not a reimplementation, on the host.
Replace only configuration, logger and timer access with test inputs."""
from pathlib import Path
import subprocess as sp,json,sys,re,hashlib
name=sys.argv[1]
assert re.fullmatch('dailywait192all[0-9a-z]+',name)
d=Path('r14/variants')/name
cfg=json.loads((d/'release.json').read_bytes())
assert cfg['common'] and isinstance(cfg['portable_pause'],bool) 
text=(d/'FEX/Source/Windows/ARM64EC/Module.cpp').read_text()
start=text.index('  FEX_CONFIG_OPT(BcdDiskCache, DISKCACHE);')
body=text[start:text.index('  const char* HistoryOpt',start)]
k=text.index('    if (const char *off = getenv("BCD_DISABLE_EC_MAP")')
body+=text[k:text.index('\n#endif',k)]
assert 'if (BcdTitle && !getenv("FEX_MAXINST"))'in text
body=body.replace('getenv(','value(').replace('__asm volatile("mrs %0, CNTFRQ_EL0" : "=r"(Hz));','Hz=timer;')
assert 'asm volatile' not in body
head=r'''
#include <cassert>
#include <cstdio>
#include <cstdint>
#include <string>
#include <cstring>
#include <strings.h>
#define _stricmp strcasecmp
#define FEX_CONFIG_OPT(name,key) auto name=[&](){return key;}
namespace LogMan::Msg { template<class...T> static void EFmt(const char*,T...){} }
namespace FEXCore {
bool BcdSkipTest;
unsigned BcdFeed,BcdGrowth;
uint32_t BcdPauseTicks,BcdEntries,BcdIndexWidth;
bool BcdShortExit,BcdMemoRequested,BcdFold,BcdSecond,BcdTimedPause,BcdOutline,BcdTypedReads;
unsigned BcdReadMode,BcdFallThrough,BcdLoadShape[31];
uint64_t BcdReadRegs;
}
static void test(const std::string &HistoryName, unsigned bits,unsigned eco, bool match) {
 using namespace FEXCore;
 BcdSkipTest=false;BcdFeed=0;BcdGrowth=0;BcdPauseTicks=0;
 BcdShortExit=BcdMemoRequested=BcdFold=BcdSecond=BcdTimedPause=BcdOutline=BcdTypedReads=false;
 BcdReadMode=BcdFallThrough=BcdEntries=BcdIndexWidth=0;
 memset(BcdLoadShape,0,sizeof(BcdLoadShape));BcdReadRegs=0;
 [[maybe_unused]] const bool DISABLEL2CACHE=bits&2048;
 const bool DISKCACHE=bits&1,ENABLECODECACHINGWIP=bits&2;
 auto value=[&](const char *k)->const char*{
  if (!strcmp(k,"BCD_DISABLE_TITLE_TABLE")) return bits&32768?"1":nullptr;
  if (!strcmp(k,"FEX_DYNAMICL1CACHE")) return bits&65536?"0":nullptr;
  if (!strcmp(k,"FEX_DYNAMICL1CACHEINCREASECOUNTHEURISTIC")) return bits&131072?"41":nullptr;
  if (!strcmp(k,"FEX_DYNAMICL1CACHEDECREASECOUNTHEURISTIC")) return bits&262144?"3":nullptr;
  if (!strcmp(k,"BCD_DISABLE_EARLY_GROWTH")) return bits&16384?"1":nullptr;
  if (!strcmp(k,"BCD_DISABLE_LOOKUP_FEEDBACK")) return bits&4096?"1":nullptr;
  if (!strcmp(k,"BCD_DISABLE_SHORT_RETRY")) return bits&8192?"1":nullptr;
  if (!strcmp(k,"BCD_DISABLE_LINK_PACK")) return bits&1024?"1":nullptr;
  const char *names[]={"MADEIRA_FEX_LOCAL_OFF","BCD_DISABLE_OUTLINE",
  "BCD_DISABLE_BRANCH_ORDER","BCD_LOCAL_TIMED_HINT_AVAILABLE","BCD_DISABLE_TIMED_PAUSE",
  "BCD_DISABLE_EC_MAP","BCD_DISABLE_EC_SEEN"};
  for(unsigned j=0;j<7;j++)if(!strcmp(names[j],k))return (bits&(4u<<j))?"1":nullptr;
  assert(false);return nullptr;
 };
 uint64_t timer=bits&512?24000000ULL:1000000000ULL;
 auto IosEcExitLean=eco;
'''
tail=r'''
 const bool actual=!(bits&7);
 assert(BcdCommon==actual && BcdTitle==(actual&&match));
 assert(BcdGrowth==((actual&&!(bits&16384))?GROWTH:0u));
 assert(BcdFeed==((actual&&!(bits&4096))?FEED:0u));
 assert(BcdSkipTest==(SKIP && actual && (bits&2048) && !(bits&8192)));
 assert(BcdShortExit==(PACKED && actual && !(bits&1024)));
 const bool fixed=actual && match && !(bits&0x78000) && TITLE_TABLE;
 assert(BcdEntries==(fixed ? 131072u : 0u));
 assert(BcdIndexWidth==(fixed ? 17u : 0u));
 const bool special=actual&&match&&COUNT&&!(bits&8);
 assert(BcdMemoRequested==actual && BcdFold==actual && BcdSecond==actual);
 assert(BcdReadMode==(special?2u:0u) && BcdOutline==special);
 assert(BcdFallThrough==((!actual||!match||(bits&16))?0u:TRAIL));
 const bool canWait=actual&&(OTHER_PAUSE||match)&&(bits&32)&&!(bits&64)&&!(bits&512);
 assert(BcdTimedPause==(canWait&&!USE_TICKS));
 assert(BcdPauseTicks==(canWait&&USE_TICKS?(match?192u:COMMON_NS):0u));
 assert(IosEcExitLean==((actual&&eco==1&&!(bits&128))?(bits&256?3:6):eco));
 if(COUNT) {
  unsigned checks=0;
  for(unsigned j=0;j<31;j++){
    assert(bool(BcdReadRegs&(1ull<<j))==bool(BcdLoadShape[j]));
    checks+=__builtin_popcount(BcdLoadShape[j]);
  }
  assert(checks==COUNT);
 }
}
int main(){
 for (unsigned b=0;b<BCD_CASES;b++)for(unsigned opt=0;opt<4;opt++){
   test("b1-Win64-Shipping.exe",b,opt,true);
   test("B1-win64-shipping.EXE",b,opt,true);
   test("other.exe",b,opt,false);
   test("Unity64.exe",b,opt,false);
   test("bench-cpu-x64.exe",b,opt,false);
   test("new-game.exe",b,opt,false);
   test("UE5-Win64-Shipping.exe",b,opt,false);
   test("b1-Win64-Shipping.exe.bak",b,opt,false);
 }
 puts("verified all BCD_CASE_TOTAL common and title selector combinations");
}
'''.replace('PACKED',str(int(bool(cfg.get('compact'))))).replace('COUNT',str(len(cfg['shapes']))).replace('TRAIL',str(cfg['branch'])+'u')
assert ('BcdPauseTicks' in body)==('common_ns' in cfg)
tail=tail.replace('USE_TICKS',str(int('common_ns' in cfg))).replace('COMMON_NS',str(cfg.get('common_ns',0))+'u')
cases=524288 if cfg.get('title_bits') else 32768
tail=tail.replace('TITLE_TABLE',str(int(cfg.get('title_bits',0)==17))).replace('BCD_CASES',str(cases)).replace('BCD_CASE_TOTAL',str(32*cases))
tail=tail.replace('GROWTH',str(cfg.get('growth',0))+'u').replace('OTHER_PAUSE',str(int(cfg['portable_pause'])))
tail=tail.replace('FEED',str(cfg.get('feed',0))+'u').replace('SKIP',str(int(cfg.get('skip',False))))
work=d/'checks/common';work.mkdir(exist_ok=True,parents=True)
src=work/'choices.cpp';src.write_text(head+body+tail)
for flags in [['-O1','-fsanitize=address,undefined'],['-O3']]:
 out=work/flags[0][1:]
 sp.run(['xcrun','clang++','-arch','arm64','-std=c++20','-Wall','-Wextra','-Werror',*flags,src,'-o',out],check=True)
 sp.run([out],check=True)
