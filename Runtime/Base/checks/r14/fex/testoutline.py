# SPDX-License-Identifier: GPL-3.0-only
"""Check both encodings independently on the host. The test returns a pointer
as an integer; neither arbitrary addresses nor guest data are read."""
from pathlib import Path
import sys,hashlib,json,subprocess,re
name=sys.argv[1]
assert re.fullmatch('[a-z0-9_]+',name)
d=Path('r14/variants')/name
src=d/'FEX/FEXCore/Source/Interface/Core/JIT'
j=(src/'JIT.cpp').read_text()
m=(src/'MemoryOps.cpp').read_text()
assert j.count('BcdChecks.clear()')==1 and j.index('BcdChecks.clear()')<j.index('BcdChecks) {')
code=j[j.index('  for (auto& Check:BcdChecks)'):].split('\n  }',1)[0]
assert code.count('BindOrRestart')==1 and code.count('OrRestart')==4
assert code.count('0x7ffe0000')==2 and 'TMP2,TMP2,11' in code
assert code.count('ldr(')==1 and 'offsetof(FEXCore::Core::CpuStateFrame,BcdSharedPage)' in code
assert 'ldapur'not in code and 'str('not in code
hot=m[m.index('if (FEXCore::BcdOutline'):].split('return;',1)[0]
assert hot.index('mov(ARMEmitter::Size::i64Bit,TMP1,MemReg);')<hot.index('tbnz_OrRestart(MemReg,0')<hot.index('Bind(&Check.Resume)')<hot.index('ldapur(Dst.X(),TMP1,0);')<hot.index('nop();')
assert j.index('for (auto& Check:BcdChecks)')<j.index('const uint64_t CodeOnlySize')<j.index('CodeHeader->OffsetToBlockTail')
check=d/'checks'
base=(check/'band.cpp').read_text()
for far in (0,1):
 branch='tbz %5, #0, 2f\\n\\tb 3f\\n\\t' if far else 'tbnz %5,#0,3f\\n\\t'
 padding='.space 65536\\n' if far else ''
 asm=r''' asm volatile(
 "cmp %5, %6\n\tmrs %3,nzcv\n\tmov %0,%5\n\t@branch@"
 "2:\tmrs %4,nzcv\n\tb 4f\n@pad@"
 "3:\teor %2,%5,#0x7ffe0000\n\tlsr %2,%2,#11\n\tcbnz %2,2b\n\t"
 "mov %2,%6\n\tcbz %2,2b\n\teor %0,%5,#0x7ffe0000\n\tadd %0,%2,%0\n\tb 2b\n4:\n"
'''.replace('@branch@',branch).replace('@pad@',padding)
 text=(base[:base.index(' asm volatile(')]+asm+base[base.index(' : "=&r"'):]).replace('view!=0 && a>=Base','(a&1) && view!=0 && a>=Base')
 if far:
  # Use executable-safe, branch-over padding with an explicit branch at
  # both ends and force the C compiler to keep the copy out of line.
  text=text.replace('static uint64_t remap','__attribute__((noinline)) static uint64_t remap')
 target=check/f'outline{far}.cpp'
 target.write_text(text)
 for flag in [['-O1','-fsanitize=address,undefined'],['-O3']]:
  exe=target.with_suffix('.'+flag[0][1:])
  subprocess.run(['xcrun','clang++','-std=c++20','-arch','arm64','-Wall','-Wextra','-Werror',*flag,target,'-o',exe],check=True)
  subprocess.run([exe],check=True)

