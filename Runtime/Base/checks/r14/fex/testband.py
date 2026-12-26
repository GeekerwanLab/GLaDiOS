# SPDX-License-Identifier: GPL-3.0-only
"""Check the generated selection and all boundary cases for the optional dynamic clock view."""
from pathlib import Path
import re,subprocess,sys,hashlib,json
tag=sys.argv[1];assert re.fullmatch('[a-z0-9_]+',tag)
d=Path('r14/variants')/tag
source=d/'FEX'
check=d/'checks'
check.mkdir(exist_ok=True)
s=(source/'Source/Windows/ARM64EC/Module.cpp').read_text()
i=s.index('uintptr_t BcdSharedData() {')
choose=s[i:s.index('\n}',i)+2]
emitter=(source/'FEXCore/Source/Interface/Core/JIT/MemoryOps.cpp').read_text()
i=emitter.index('    if (FEXCore::BcdReadMode && !Offset')
if 'FEXCore::BcdOutline &&' in emitter:
 a=emitter.index('      if (FEXCore::BcdOutline &&',i)
 b=emitter.index('      ARMEmitter::ForwardLabel Original, Done;',a)
 assert 'ldapur(Dst.X(),TMP1,0);' in emitter[a:b]
 emitter=emitter[:a]+emitter[b:]
body=emitter[i:emitter.index('      return;',i)]
for tok in ['OpSize::i32Bit || OpSize == IR::OpSize::i64Bit','MemReg.Idx() < 31','BcdReadRegs &','MemReg.Idx() != TMP1','MemReg.Idx() != TMP2','Dst.Idx() != TMP1','Dst.Idx() != TMP2','TMP1, MemReg, uint64_t{0x7ffe0000}','TMP2, TMP1, 11','TMP2, &Original','TMP2, STATE, offsetof(FEXCore::Core::CpuStateFrame, BcdSharedPage)','TMP1, TMP2, TMP1);','ldapur(Dst.X(), TMP1, 0);','ldapur(Dst.X(), MemReg, 0);']:
 if 'LocalReadCandidate' in body and tok in ('MemReg.Idx() < 31','BcdReadRegs &'):
  assert 'LocalReadCandidate(MemReg.Idx(), Dst.Idx())'in body
  assert 'Base>=31 || Out>=31 || !(FEXCore::BcdReadRegs & (1ULL << Base))'in emitter
  continue
 assert tok in body,tok
assert body.count('ldapur(')==4 and body.count('nop();')==2 and body.count('TMP2, &Original')==2
head=r'''#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cassert>
#include <vector>
#include <cstdio>
namespace LogMan::Msg { void EFmt(const char *){} }
namespace FEXCore::Core {struct CpuStateFrame { alignas(8) uint64_t BcdSharedPage; };}
namespace FEXCore {unsigned BcdReadMode;}
constexpr uint64_t Base=0x7ffe0000, Real=0x7151800000;
struct Map {uint64_t low,real,size;};
std::vector<Map> slots;
bool IosSubfloorEnum(unsigned i,uint64_t*l,uint64_t*r,uint64_t*s){
 if(i>=slots.size())return false;
 *l=slots[i].low; *r=slots[i].real; *s=slots[i].size;
 return true;
}
uint64_t gap;
uint64_t IosSubfloorToReal(uint64_t v){return v==gap?0:Real+v-Base;}
'''
setup=r'''int main(){
 Map good{Base,Real,4096};
 slots={};assert(!BcdSharedData());
 slots={good}; assert(BcdSharedData()==Real);
 slots.push_back(good);assert(!BcdSharedData());
 slots={good,{Base-1024,Real+8192,1025}};assert(!BcdSharedData());
 slots={good,{Base+4096,Real+8192,4096}};assert(BcdSharedData()==Real);
 for(int edge:{0,4095}){gap=Base+edge;assert(!BcdSharedData());}
 gap=0;
 for(auto no:std::vector<Map>{{Base,0,4096},{Base,Real,4095},{Base,Real+1,4096},{Base,Real,65537},{Base-1,Real,8192},{Base,UINT64_MAX,4096},{Base,1ull<<48,4096},{Base,1ull<<31,4096}}){
  slots={no};assert(!BcdSharedData());
 }
'''
s=head+choose+r'''
#include <random>
static uint64_t remap(uint64_t a,uint64_t view) {
 uint64_t r,x,y,nz,original;
 asm volatile(
 "cmp %5, %6\n\tmrs %3, nzcv\n\t"
 "eor %1,%5,#0x7ffe0000\n\tlsr %2,%1,#11\n\tcbnz %2,1f\n\t"
 "mov %2,%6\n\tcbz %2,1f\n\tadd %0,%2,%1\n\tb 2f\n"
 "1:\tmov %0,%5\n2:\tmrs %4,nzcv\n"
 : "=&r"(r),"=&r"(x),"=&r"(y),"=&r"(original),"=&r"(nz)
 : "r"(a),"r"(view) : "cc");
 assert(original==nz);
 return r;
}
''' +setup+r'''
 std::mt19937_64 gen(9443);
 unsigned n=0;
 auto check=[&](uint64_t a){
  for (uint64_t view:{Real,uint64_t(0)}) {
    auto r=remap(a,view);
    assert(r==((view!=0 && a>=Base && a<Base+2048)?Real+(a-Base):a));
    if(r!=a)assert(r>=Real && r+8<Real+4096);
    ++n;
  }
 };
 for(int64_t i=-4096;i<8192;++i){
  check(Base+i);check((Base+i)|(uint64_t(1)<<32));check((Base+i)|(uint64_t(1)<<63));
 }
 for(int i=0;i<500000;++i) check(gen());
 check(0);check(UINT64_MAX);
 printf("verified %u ARM64 operand decisions including unchanged NZCV, and 15 mapping fixtures\n",n);
}
'''
p=check/'band.cpp';p.write_text(s)
for flags in [['-O1','-fsanitize=address,undefined'],['-O3']]:
 out=check/('band'+flags[0][1:])
 subprocess.run(['xcrun','clang++','-std=c++20','-arch','arm64','-Werror','-Wall','-Wextra',*flags,p,'-o',out],check=True)
 subprocess.run([out],check=True)
