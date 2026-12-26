# SPDX-License-Identifier: GPL-3.0-only
"""Run the actual generated A64 fragments on the Mac. No guest samples involved."""
from pathlib import Path
import sys,subprocess,hashlib,json,re
n=sys.argv[1]
assert re.fullmatch(r'[a-z0-9_]+',n)
p=Path('r14/variants')/n
d=p/'checks'/'seen'
d.mkdir(exist_ok=True,parents=True)
base=p/'FEX/Source/Windows/ARM64EC'
s=(base/'Module.S').read_text()
seen=(Path('r14/fex')/'seen.hpp').read_text()
a=(base/'IosJitAlias.cpp').read_text()
assert seen in a and a.index('BcdPublishPages(PeBase, Size);')<a.index('g_Entries[i].PeBase = PeBase;')
def wrap(name,code):
 hit=s[s.index('ios_ec_xlate_hit:\n'):s.index('ios_ec_xlate_done:\n')]
 t=f'.p2align 4\n.globl _{name}\n_{name}:\n stp x28,x23,[sp,#-16]!\n mov x28,x0\n mov x9,x1\n'
 t+=(code+hit+'ios_ec_xlate_done:\n mov x0,x9\n ldp x28,x23,[sp],#16\n ret\n').replace('ios_ec_','L'+name+'_')
 for var in ['IosAliasCount','IosAliasEntries','BcdSeen']:
  t=t.replace('#:lo12:'+var,'_'+var+'@PAGEOFF').replace(', '+var,', _'+var+'@PAGE')
 return t
def section(anchor):
 return s[s.index(anchor):].split('\n#endif')[0]+'\n'
ways=section('  // Per-thread lookup')
fast=section('  // Per-thread seen lookup')
assert fast.count('BcdSeen')==2
orig=s.split('ExitFunctionECJitWays:\n',1)[1].split('  // Per-thread lookup',1)[0]
assert s.split('ExitFunctionECJitSeen:\n',1)[1].split('  // Per-thread seen lookup',1)[0]==orig
asm='.text\n'+wrap('linear',ways)+wrap('mapped',fast)
shadow='ExitFunctionECJitCount:\n' in s
if shadow:
 asm+=wrap('shadow',section('  // Per-thread range hint Count'))
 asm+='.p2align 4\n.globl _bucket\n_bucket:\n stp x28,x23,[sp,#-16]!\n mov x28,x4\n mov x9,x3\n'
 asm+=s[s.index('  and x16,x9,#65535\n'):s.index('bcd_ec_size_end:')+len('bcd_ec_size_end:')]
 asm+='\n mov x0,x9\n ldp x28,x23,[sp],#16\n ret\n'
(d/'code.S').write_text(asm)
(d/'publish.cc').write_text('#include <stdint.h>\n'+seen+r'''
extern "C" void publish(uint64_t start,uint64_t size){BcdPublishPages(start,size);}
''')
src=Path('r13/fex/checkmap.c').read_text().replace('4248/8+128','8192/8')
src=src.replace('static void init(','''extern void publish(uint64_t,uint64_t);
extern uint64_t BcdSeen[4096];
extern uint64_t shadow(Frame*,uint64_t),bucket(uint64_t,uint64_t,uint64_t,uint64_t,Frame*);
static void init(''').replace('IosAliasEntries[i]=(struct','publish(0x381400000ull+(i<<20),0x81000); IosAliasEntries[i]=(struct')
if shadow:
 src=src.replace('assert(mapped(b,t)==ref);','''assert(mapped(b,t)==ref);
    static _Thread_local Frame c;
    assert(shadow(&c,t)==ref);
    assert(c.words[7256/8]==0);''')
 extra=r'''
 const int edges[]={0,1,2,3,4,7,8,15,16,31,32,63,64,127,255,1023};
 const int rvas[]={0x601f4,0x613e0,0x619ec};
 Frame f={0};
 for(int h=0;h<4;h++)for(int k=0;k<2050;k++)for(int l=0;l<8;l++)for(int j=0;j<8;j++){
   uint64_t addr=0x130000000ull+(h<3?rvas[h]:0x619ed);
   int pos=0;
   for(unsigned z=0;z<sizeof(edges)/sizeof(*edges);z++){
     int e=edges[z],mixed=(e==8||e==16||e==32||e==64);
     if(k<=e){pos+=mixed&&((h==2?l:l|j)&7);break;}
     pos+=1+mixed;
   }
   assert(pos>=0 && pos<21 && bucket(l,j,k,addr,&f)==addr);
   if(h<3)assert(f.words[7264/8+h*21+pos]--==1);
 }
 for(unsigned k=0;k<8192/8;k++)assert(!f.words[k]);
 puts("524800 bucket checks, including alignment and no-match");
'''
else:extra=''
extras=r'''
 Frame a={0},b={0};
 uint64_t seed=93;
 for(int i=0;i<6200;i++){
   uint64_t p=mix(&seed)&0x000fffffffffffffull,sz=(mix(&seed)&0xffffff)+1;
   unsigned ix=mix(&seed)%1024;
   publish(p,sz);
   IosAliasEntries[ix]=(struct entry){p,p+0x3100000000ull,sz,0};
   check(&a,&b,p);check(&a,&b,p+sz-1);
   check(&a,&b,p+sz);check(&a,&b,p-1);
 }
 publish(UINT64_MAX-1,4);
 for(unsigned i=0;i<4096;++i)assert(BcdSeen[i]==UINT64_MAX);
 puts("24800 cross-page replacement probes and overflow fallback");
'''
src=src.replace('test();if(argc!=1)return 0;', 'test();\n'+extra+'\nif(argc!=1){'+extras+'return 0;}')
(d/'check.c').write_text(src)
for flags in (['-O1','-fsanitize=address,undefined'],['-O3']):
 def cmd(*args):subprocess.run(['xcrun',*args,*flags,'-arch','arm64'],cwd=d,check=True)
 cmd('clang++','-std=c++20','-c','publish.cc','-o','publish.o')
 cmd('clang','-std=c17','check.c','publish.o','code.S','-o','check')
 subprocess.run([d/'check','test'],check=True)
 if '-O3' in flags:subprocess.run([d/'check'],check=True)

