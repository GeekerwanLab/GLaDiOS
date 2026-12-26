"""Check every iOS L1 access point, including return RIP after a syscall."""
from pathlib import Path
import re,sys,subprocess,json,hashlib
d=Path('r14/variants')/sys.argv[1]
assert re.fullmatch('[a-z0-9_]+',d.name) and d.resolve().parent.name=='variants'
src=d/'FEX/FEXCore/Source/Interface/Core';results=d/'checks/fold'
results.mkdir(parents=True,exist_ok=True)
header=(src/'LookupCache.h').read_text()
assert header.count('BcdLookupIndex(')==5
assert '[GuestAddress & L1PointerMask]' not in header and '[Address & L1PointerMask]' not in header
assert 'BcdLookupIndex(Address, Entries - 1)' in header
index=header[header.index('static inline uint64_t BcdLookupIndex('):].split('\n}')[0]+'\n}'
(results/'Index.h').write_text('#define FEX_IOS_HOST 1\n#define ARCHITECTURE_arm64ec 1\nbool BcdFold;\n'+index+'\n')
p=(src/'Dispatcher/Dispatcher.cpp').read_text()
q=(src/'JIT/BranchOps.cpp').read_text()
for s,regs in [(p,[('TMP4','EC_CALL_CHECKER_PC_REG'),('TMP4','RipReg'),('TMP1','RipReg.R()'),('TMP1','TMP3')]),(q,[('TMP1','RipReg')])]:
 groups=s.split('if (FEXCore::BcdFold) {')[1:]
 assert len(groups)==len(regs)
 for z,(dst,reg) in zip(groups,regs):
  z=z.split('} else')[0]
  assert f'eor(ARMEmitter::Size::i64Bit, {dst}, {reg}, {reg}, ARMEmitter::ShiftType::LSR, 17);'in z,z[:280]
  assert f'and_(ARMEmitter::Size::i64Bit, TMP2, TMP2, {dst}, ARMEmitter::ShiftType::LSL,'in z
c=p[p.index('auto EmitL1Lookup ='):].split('  };')[0]
assert c.count('TMP3, TMP3, rip_offset);')==1
assert c.index('RFLAG_TF')<c.index('TMP3, TMP3, rip_offset);')<c.index('if (FEXCore::BcdFold)')<c.index('sub(TMP1, TMP1, TMP3);')
test=Path('r13/fex/indexcheck.cpp').read_text().replace('   forget(a,131072);','''   for (uint64_t step:{0ull,2ull,4ull,7ull,15ull}){
    uint64_t next=a+step;
    assert(find(next,131072)==(on?emitted(next,131071):(next&131071)));
   }
   forget(a,131072);''')
(results/'test.cpp').write_text(test)
for flags in [['-O1','-g','-fsanitize=address,undefined'],['-O3']]:
 cmd=results/('fixture'+flags[0][1:])
 subprocess.run(['xcrun','clang++','-std=c++20','-arch','arm64','-Wall','-Wextra','-Werror',*flags,results/'test.cpp','-o',cmd],check=True)
 subprocess.run([cmd],check=True)
print('five JIT sites, four C++ accesses, 2,500,000 RIP offsets verified')
