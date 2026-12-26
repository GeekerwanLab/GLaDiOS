"""Generate small x64 front doors for two Wine thread accessors. Native EC paths stay native."""
import json,os
from pathlib import Path
functions={'kernelbase':{'TlsGetValue':'''
movl %ecx, %ecx
movl $0, %gs:0x68
cmpl $64, %ecx
jae 1f
movq %gs:0x1480(,%rcx,8), %rax
ret
1:
subl $64, %ecx
cmpl $1024, %ecx
jae 2f
movq %gs:0x1780, %rax
testq %rax, %rax
jz 3f
movq (%rax,%rcx,8), %rax
3:
ret
2:
movl $87, %gs:0x68
xorl %eax, %eax
ret
'''},'kernel32':{'GetCurrentThreadId':'''
movl %gs:0x48, %eax
ret
'''}}
head='''/*
 * x86-64 only. ARM64EC callers retain Wine's original definitions.
 * Offsets verified against Wine's own TEB and PEB declarations below.
 */
#if 0
#pragma makedep arm64ec_x64
#endif
#ifdef __arm64ec_x64__
#include <stdarg.h>
#include "windef.h"
#include "winbase.h"
#include "winternl.h"
#include "wine/asm.h"
#include <stddef.h>
_Static_assert(offsetof(TEB,ClientId.UniqueThread)==0x48, "TEB ID");
_Static_assert(offsetof(TEB,LastErrorValue)==0x68, "TEB last error");
_Static_assert(offsetof(TEB,TlsSlots)==0x1480, "TLS inline");
_Static_assert(offsetof(TEB,TlsExpansionSlots)==0x1780, "TLS extended");
_Static_assert(TLS_MINIMUM_AVAILABLE==64, "inline count");
_Static_assert(sizeof(((PEB*)0)->TlsExpansionBitmapBits)*8==1024, "extended count");
_Static_assert(sizeof(void*)==8, "x64 only");
_Static_assert(ERROR_SUCCESS==0 && ERROR_INVALID_PARAMETER==87, "errors");
'''
def emit(k,funcs):
 src=Path('wine/dlls')/k
 mf=src/'Makefile.in'
 base=Path(k+'.original').read_text()
 needle='\tthread.c '+chr(92)+'\n'
 assert base.count(needle)==1
 mk=base.replace(needle,needle+'\tx64thread.c '+chr(92)+'\n')
 assert mf.read_text() in {base,mk}
 code=head
 for name,asm in funcs.items():
  code+='__ASM_GLOBAL_FUNC( "EXP+#'+name+'", '+json.dumps(asm.strip().replace('\n','\n\t'))+' )\n'
 code+='#endif\n'
 if mf.read_text()!=mk:mf.write_text(mk)
 (src/'x64thread.c').write_text(code)
if __name__=='__main__':
 for k,v in functions.items():emit(k,v)

def pair_kernel():
 src=Path('wine/dlls/kernel32')
 def update(file,key,body):
  base=Path(os.environ['U'])/'wine/dlls/kernel32'/file
  value=base.read_text()
  assert value.count(key)==1
  new=value.replace(key,body)
  path=src/file
  assert path.read_text() in (value,new)
  if path.read_text()!=new:path.write_text(new)
 update('kernel32.spec','GetCurrentThreadId() KERNEL32_GetCurrentThreadId','GetCurrentThreadId()')
 key='DWORD WINAPI KERNEL32_GetCurrentThreadId(void)'
 value=(Path(os.environ['U'])/'wine/dlls/kernel32/thread.c').read_text()
 hdr=value.index('#include')
 unit=value[hdr:value.index(key)+len(key)]
 update('thread.c',unit,'/* Pair the EC definition with the x64 export under the same name. */\n#define GetCurrentThreadId WineLocalThreadIdHeader\n'+unit[:-len(key)]+'#undef GetCurrentThreadId\nDWORD WINAPI GetCurrentThreadId(void)')
if __name__=='__main__':pair_kernel()

