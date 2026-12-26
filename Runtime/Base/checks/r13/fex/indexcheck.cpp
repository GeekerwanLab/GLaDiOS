#include <cstdint>
#include <cstdio>
#include <cassert>
#include <random>
#include <array>
#include "Index.h"
struct Entry{uint64_t h=0,g=0;};
static_assert(sizeof(Entry)==16);
static std::array<Entry,131072> table;
static uint64_t emitted(uint64_t g, uint64_t mask) {
  uint64_t r=0,scaled=mask<<4;
  asm volatile("eor %0, %1, %1, lsr #17\n\tand %0, %2, %0, lsl #4":"=&r"(r):"r"(g),"r"(scaled));
  return r/16;
}
static uint64_t find(uint64_t g,uint64_t n) {
  auto i=BcdLookupIndex(g,n-1);
  if(BcdFold)assert(i==emitted(g,n-1));
  else assert(i==(g&(n-1)));
  return i;
}
static void forget(uint64_t target,uint64_t n){
 for(unsigned sz=8192;sz<=n;sz*=2){
   auto& e=table[find(target,sz)];
   if(e.g==target)e.g=0;
 }
}
int main(){
 std::mt19937_64 rnd(522);
 for(unsigned on=0;on<2;on++){
  BcdFold=on;
  for(unsigned i=0;i<250000;i++){
   auto a=rnd()|1;
   for(unsigned n=8192;n<=131072;n*=2)table[find(a,n)]={i+1,a};
   forget(a,131072);
   for(unsigned n=8192;n<=131072;n*=2)assert(table[find(a,n)].g!=a);
   // Force collision and ensure invalidating a displaced entry doesn't
   // erase the newer unrelated mapping.
   auto other=a^(on?((1ull<<17)^1ull):(1ull<<17));
   auto &x=table[find(a,131072)];
   auto &y=table[find(other,131072)];
   assert(&x==&y);x={i+1,a};y={i+2,other};forget(a,131072);assert(y.g==other);
  }
 }
 std::puts("500000 address tests x five cache sizes, growth, invalidation and collisions verified");
}
