# SPDX-License-Identifier: GPL-3.0-only
frame=r"""
#include <cassert>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <algorithm>
#include <random>
#include <array>
#include <cstring>
#define FEX_IOS_HOST 1
@ARCH@
namespace LogMan::Msg { template<class...A>void EFmt(A...){ } }
namespace FEXCore::Allocator {
uintptr_t start=0,size=0;
void VirtualDontNeed(void *p,size_t n,bool reset) {
 assert(!reset&&n&&p&&!size); start=(uintptr_t)p;size=n;
}}
@HELPER@
struct LookupCacheEntry {uint64_t T,H;};
struct Test {
 struct StateType {uint64_t L1Mask;};
 struct Frame {StateType State;};
 struct ThreadInfo {Frame *CurrentFrame;};
 static constexpr unsigned MAX_L1_ENTRIES=131072,MIN_L1_ENTRIES=8192;
 static constexpr auto SamplePeriod=std::chrono::seconds(1);
 static inline LookupCacheEntry slots[MAX_L1_ENTRIES];
 uintptr_t L1Pointer=(uintptr_t)slots;
 uint64_t CurrentL1Entries,L1PointerMask,L2L3CacheHits;
 unsigned BcdGrowth,add=0;
 bool BcdSecond,BcdFold,BcdAlt,only;
 uint64_t inc,dec;
 bool DisableL2Cache()const{return only;}
 uint64_t DynamicL1CacheIncreaseCountHeuristic()const{return inc;}
 uint64_t DynamicL1CacheDecreaseCountHeuristic()const{return dec;}
 uint64_t GetScaledL1PointerMask(){return L1PointerMask<<4;}
 void AddL1Entry(uint64_t v,uint64_t w) {assert(v==123&&w==456);add++;}
 void step(int64_t ns){
  auto initial=CurrentL1Entries,old=L2L3CacheHits;
  L1PointerMask=initial-1;
  Frame f{{GetScaledL1PointerMask()}};
  ThreadInfo item{&f}; auto *Thread=&item;
  using namespace std::chrono;
  auto LastPeriod=nanoseconds(123456789123456LL);
  auto CurrentTime=LastPeriod+nanoseconds(ns);
  auto Period=CurrentTime-LastPeriod;
  uint64_t GuestAddress=123,HostCode=456;
  using namespace FEXCore::Allocator;
  size=start=add=0;
@BODY@
  bool ordinary=ns>=1000000000;
  auto limit=std::array<unsigned,8>{0,512,2048,8192,unsigned(initial/16),unsigned(initial/4),512,512};
  uint64_t max=(BcdGrowth==6?32768u:BcdGrowth==7?65536u:131072u);
  bool early=BcdSecond&&BcdFold&&BcdAlt&&only&&BcdGrowth>=1&&BcdGrowth<=7&&
             ns>=0&&!ordinary&&initial<max&&inc==250&&dec==50&&old>=limit[BcdGrowth];
  const double rate=ordinary?double(old)/(ns/1000000)*1000.0:0.0;
  const auto want=early?initial*2:ordinary&&rate>=inc?std::min<uint64_t>(initial*2,131072u)
                 :ordinary&&rate<dec?std::max<uint64_t>(initial/2,8192u):initial;
  assert(want==CurrentL1Entries && BcdQuick==early);
  assert(f.State.L1Mask==(want-1)*16 && L1PointerMask+1==want);
  assert(add==(want>initial && !early));
  assert((LastPeriod==CurrentTime)==(ordinary||early||!ns));
  assert(L2L3CacheHits==(ordinary||early?0:old));
  if(want>initial)assert(start==L1Pointer&&size==initial*16);
  else if(want<initial)assert(start==L1Pointer+want*16&&size==16*(MAX_L1_ENTRIES-want));
  else assert(!size&&!start);
 }
};
int main(){
 std::mt19937_64 random(710);
 unsigned cases=0;
 for(unsigned width=13;width<=17;width++)for(unsigned policy=0;policy<10;policy++) {
  for(unsigned i=0;i<100000;i++){
   Test c{};
   c.CurrentL1Entries=1u<<width;
   c.L2L3CacheHits=(1+random()%72)*256;
   c.BcdGrowth=policy;
   int flags=i%2?15:random()%16;
   c.BcdSecond=flags&1;c.BcdFold=flags&2;c.BcdAlt=flags&4;c.only=flags&8;
   c.inc=(i%13)==0?4096:250;
   c.dec=(i%19)==0?100:50;
   if(i%11==0)c.L2L3CacheHits=256;
   int64_t d=std::array<int64_t,12>{-1000000000,-1,0,1,2000001,999999999,1000000000,1876000000,6000000000,24000000000LL,870000000000000LL,int64_t(random()%2000000000)}[i%12];
   c.step(d);++cases;
  }
 }
 std::printf("PASS %u growth, timeout, non-default, shrink and invalidation boundaries\n",cases);
}"""
