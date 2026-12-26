# SPDX-License-Identifier: GPL-3.0-only
"""Validate each fixed mask against per-thread pointer arithmetic, flags, tag
collision and invalidation. Execute on arm64 at -O3 and with ASan/UBSan."""
from pathlib import Path
import subprocess,sys,json,hashlib,re
d=Path('r14/variants')/sys.argv[1]
assert re.fullmatch('[a-z0-9_]+',d.name) and d.resolve().parent.name=='variants'
r=d/'FEX/FEXCore/Source/Interface/Core'
s=(r/'JIT/BranchOps.cpp').read_text()
seq=s[s.index('if (FEXCore::BcdFold && FEXCore::BcdIndexWidth && '):].split('} else',1)[0]
for token in ['RipReg.Idx()!=TMP1.Idx()', 'RipReg.Idx()!=TMP2.Idx()', 'sizeof(LookupCache::LookupCacheEntry)==16','ldr(TMP1, STATE, offsetof(FEXCore::Core::CpuStateFrame, State.L1Pointer));','eor(ARMEmitter::Size::i64Bit, TMP2, RipReg, RipReg, ARMEmitter::ShiftType::LSR, 17);','ubfiz(ARMEmitter::Size::i64Bit, TMP2, TMP2, 4, FEXCore::BcdIndexWidth);']:
 assert seq.count(token)==1
assert '&& !BcdEntries' in (r/'LookupCache.h').read_text()
assert 'L1PointerMask=CurrentL1Entries-1;' in (r/'LookupCache.cpp').read_text()
code=r'''
#include <cstdint>
#include <cassert>
#include <cstdio>
#include <random>
#include <vector>
struct alignas(16) Row {uint64_t host,guest;};
struct alignas(16) Slot {Row *table;uint64_t shifted;};
// Match the lookup, including NZCV preservation and the complete guest tag.
static uint64_t pair(const Slot &s,uint64_t g) {
  uint64_t v,miss,old,flags;
  __asm__ volatile(
    "cmp %[g],#4\n mrs %[old],nzcv\n"
    "ldr x10,[%[s]]\n eor x11,%[g],%[g],lsr #17\n"
    "ubfiz x11,x11,#4,#@\n add x10,x10,x11\n ldp x11,x10,[x10]\n"
    "sub %[miss],x10,%[g]\n mov %[v],x11\n mrs %[flags],nzcv"
    :[v]"=&r"(v),[miss]"=&r"(miss),[old]"=&r"(old),[flags]"=&r"(flags)
    :[g]"r"(g),[s]"r"(&s):"x10","x11","x12","cc","memory");
  assert(old==flags);
  return miss?0:v;
}
int main(){
  std::mt19937_64 rng(881820);
  uint64_t tries=0, hits=0;
  for(unsigned n:{8192,16384,32768,65536,131072}) {
    std::vector<Row> t(131072);
    Slot s{t.data(),(n-1u)<<4};
    auto idx=[](uint64_t x,uint64_t mask){return (x^(x>>17))&mask;};
    for (unsigned i=0;i<400000;i++){
      uint64_t x=rng()|1, z=x^(uint64_t{1}<<42);
      assert(idx(x,n-1)==idx(z,n-1));
      auto &a=t[idx(x,n-1)];
      a={rng()|1,x};
      assert(pair(s,x)==a.host && pair(s,z)==0);hits++;
      a={rng()|1,z};
      assert(pair(s,z)==a.host && pair(s,x)==0);hits++;
      for (unsigned w=8192;w<=n;w*=2){
        auto &r=t[idx(z,w-1)];
        if(r.guest==z)r.guest=0;
      }
      assert(!pair(s,z));tries+=5;
    }
  }
  printf("constant bits @: %llu checks, %llu full-tag hits and this geometry OK\n",tries,hits);
}
'''
dest=d/'checks/constant'
dest.mkdir(parents=True,exist_ok=True)
for bits in [15,16,17]:
 c=dest/f'fixed{bits}.cpp'
 c.write_text(code.replace('@',str(bits)).replace('8192,16384,32768,65536,131072',str(1<<bits)))
 for k,opt in [('san',['-O1','-fsanitize=address,undefined']),('opt',['-O3'])]:
  exe=c.with_suffix('.'+k)
  subprocess.run(['xcrun','clang++','-std=c++20','-arch','arm64','-Wall','-Wextra','-Werror',*opt,c,'-o',exe],check=True)
  subprocess.run([exe],check=True)
