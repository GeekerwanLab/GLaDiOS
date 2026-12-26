#include <cstdint>
#include <vector>
#include <map>
#include <unordered_set>
#include <random>
#include <cstdio>
#include <cassert>
#include <algorithm>
#include <iterator>
#include <ctime>
#include "residence.hpp"
using Table=std::map<uint64_t,std::unordered_set<uint64_t>>;
struct PairTable {
  Table m;
  BcdMembership hints;
  unsigned n=0;
  bool recent;
  explicit PairTable(bool enabled):recent(enabled) {}
  void clear(){
    if(recent)hints.Reset();
    m.clear();
  }
  void insert(uint64_t a,uint64_t page){
    if(!recent){m[page].insert(a);return;}
    if(hints.Register(m,a,page))n++;
  }
  std::vector<uint64_t> expire(uint64_t first, uint64_t last) {
    auto b=m.lower_bound(first),e=m.upper_bound(last);
    std::vector<uint64_t> cleared;
    for(auto it=b;it!=e;it++)for(uint64_t a:it->second){
      if(recent)hints.Forget(a,it->first);
      cleared.push_back(a);
    }
    m.erase(b,e);
    std::sort(cleared.begin(),cleared.end());
    return cleared;
  }
};
static void exact(){
  PairTable a(false),b(true);
  std::mt19937_64 r(25753);
  constexpr unsigned N=400000;
  size_t count=0,expired=0;
  for(unsigned j=0;j<N;j++){
    auto u=r();
    uint64_t addr=(u%500)*0x20000+0x10010000;
    if(j%31==0)addr=0;
    if(j%37==0)addr=UINT64_MAX;
    uint64_t page=(r()%110)+(j%2?0:0x100000);
    if(j%23==0)page=0;
    if(j%29==0)page=(UINT64_MAX>>12)-12;
    if(j%1237==0){a.clear();b.clear();}
    if(j%11==0){
      assert(a.expire(page,page+5)==b.expire(page,page+5));
      assert(a.m==b.m);
      expired++;
    }
    for(unsigned i=0;i<(j%6+1);i++){
      a.insert(addr,page+i);b.insert(addr,page+i);
      a.insert(addr,page+i);b.insert(addr,page+i);
      count+=2;
    }
    if(j%191==0)assert(a.m==b.m);
  }
  assert(a.m==b.m);
  // Find two actual colliding keys with distinct addresses. Whichever is evicted
  // still exists in the authoritative map. Invalidate and reinsert both ways.
  a.clear();b.clear();
  uint64_t x=1,y=2,pg=980;
  while(BcdMembership::Index(x,pg)!=BcdMembership::Index(y,pg+1))++y;
  for(int j=0;j<1000;j++){
    for(auto v:{x,y,x}){auto p=v==x?pg:pg+1;a.insert(v,p);b.insert(v,p);}
    assert(a.m==b.m);
    assert(a.expire(pg,pg+1)==b.expire(pg,pg+1));
  }
  std::printf("verified %zu page registrations, %zu interval invalidations and 1000 collision/refill cycles, %zu B/active thread\n",count,expired,sizeof(BcdMembership));
}
double timing(bool memo,int mode,unsigned &done){
  PairTable t(memo);std::mt19937_64 r(5835);
  unsigned n=(mode==0)?768:mode==1?4096:65536;
  std::vector<std::pair<uint64_t,uint64_t>> v;
  for(unsigned i=0;i<n;i++){
    auto a=0x100000000ull+(r()&0x07fffff0);
    auto p=(a>>12)+(i%7==0);
    v.emplace_back(a,p);t.insert(a,p);
  }
  t.n=0;
  auto now=[](){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);};
  uint64_t start=now();
  constexpr unsigned k=196608;
  for(unsigned i=0;i<k;i++){
    auto [a,p]=v[i%n];t.insert(a,p);
  }
  uint64_t dt=now()-start;
  done=t.n;
  if(t.m.empty())std::abort();
  return dt/double(k);
}
int main(int argc,char**){
  exact();
  if(argc>1)return 0;
  for(int i=0;i<3;i++)for(int j=0;j<9;j++){
    double t{},k{};unsigned n=0,m=0;
    if(j&1){t=timing(false,i,n);k=timing(true,i,m);}
    else{k=timing(true,i,m);t=timing(false,i,n);}
    std::printf("%d %d %.4f %.4f %u\n",i,j,t,k,m);
  }
}
