"""Compile the original Wine integer classification code alongside tests."""
from pathlib import Path
import re,sys
base=Path('wine')
text=(base/'dlls/msvcrt/math.c').read_text()
constants=(base/'include/msvcrt/float.h').read_text()
out=['/* Wine / LGPL-2.1-or-later. Extracted from dlls/msvcrt/math.c and include/msvcrt/float.h. See wine/COPYING.LIB. */']
out+=re.findall(r'^#define _FPCLASS_[A-Z]+\s+0x[0-9A-Fa-f]+',constants,re.M)
if len(out)!=11: raise ValueError('class constants changed')
for name in ('_finite','_finitef','_isnan','_isnanf','_fpclass','_fpclassf'):
    m=re.search(r'^int CDECL '+name+r'\(.*?^\}',text,re.M|re.S)
    if not m: raise ValueError(name)
    out.append(m[0].replace('int CDECL '+name,'static int reference'+name).replace('UINT64','uint64_t').replace('UINT32','uint32_t'))
Path(sys.argv[1]).write_text('\n'.join(out)+'\n')
