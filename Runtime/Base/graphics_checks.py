# SPDX-License-Identifier: GPL-3.0-only
"""Host checks of the shipping C paths. No signing, GPU device or game files."""
from pathlib import Path
import subprocess as sp,sys,json,tempfile
def snip(s,k,end='\n}'):
 assert s.count(k)==1,(k,s.count(k))
 i=s.index(k)
 return s[i:s.index(end,i)+len(end)]
def stage(s,flags,temp):
 stride=flags['MADEIRA_D3D12_STRIDE_BATCH']
 packet=flags['MADEIRA_D3D12_RENDER_PACK']
 fifo=flags['MADEIRA_D3D12_FENCE_QUEUE']
 for key,bit in flags.items():
  assert s.count(key)==int(bool(bit))
 assert not any(key in s for key in ['[perf] bcd_fq ', '[perf] bcd_render_pack ','[perf] bcd_stride ','[perf] c14 '])
 out=[]
 if stride:
  first=snip(s,'static obj_handle_t mad_pso_for_strides(')
  end=s.index('        c_pso.pso = mad_pso_for_strides(e->pso, strides, &bcd_stable_variant);')
  begin=s.rindex('for (i = 0; i < 16; i++) {',0,end)
  assert end-begin<600 and 'bcd_stride_flags' in s[begin:end]
  assert '&& !bcd_stable_variant && c_pso.pso != e->pso->rps' in s
  (temp/'actual.h').write_text(first+'\nstatic obj_handle_t call(replay *e,int*stable){\n    unsigned i;\n    UINT strides[16];\n    '+s[begin:end].strip()+'\n    return mad_pso_for_strides(e->pso,strides,stable);\n}\n')
  out.append('checkstride.cpp')
 if packet:
  hdr=snip(s,'#define MAD_EB_BYTES','\nstruct mad_eb {')[:-len('struct mad_eb {')]+snip(s,'struct mad_eb {','\n};')
  hdr+='\n'+snip(s,'static size_t mad_eb_size(')+'\n'+snip(s,'static void mad_eb_repoint(')
  (temp/'actual_layout.h').write_text(hdr+'\n')
  entry=snip(s,'static int mad_eb_push(')
  gate='    if (kind==MAD_EB_RENDER && (b->bcd_pack&1u) && bcd_try_render(b,enc,c)) return 1;\n'
  assert entry.count(gate)==1
  base=entry.replace(gate,'').replace('mad_eb_push(','base_push(')
  (temp/'actual_push.h').write_text(base+'\n'+snip(s,'static int bcd_try_render(')+'\n'+entry+'\n')
  out.append('checkrender.c')
 if fifo:
  take=snip(s,'static int bcd_take_job(')
  add=snip(s,'static struct mad_fence_job *bcd_fence_add(')
  (temp/'queue.inc').write_text(take+'\n'+add+'\n')
  out.append('checkqueue.cpp')
 return out
def run(target,base,flags,checks):
 s=(target/'madeira-d3d12/src/pe/madeira_d3d12.c').read_text()
 w=target/'dxmt/src/winemetal'
 assert (w/'winemetal.h').is_file()
 with tempfile.TemporaryDirectory(prefix='bridge-host-') as path:
  d=Path(path)
  tests=stage(s,flags,d)
  assert tests
  for name in tests:
   cc=['clang++','-std=c++20'] if name.endswith('.cpp') else ['clang','-std=c2x','-Wno-unknown-attributes']
   for kind in ('fast','address,undefined','thread') if name.endswith('.cpp') else ('fast','address,undefined'):
    opt=['-O3'] if kind=='fast' else ['-O1','-fsanitize='+kind,'-fno-sanitize-recover=all']
    print('Testing',name,kind,flush=True)
    sp.run(['xcrun',*cc,'-Wall','-Wextra','-Werror',*opt,'-I',d,'-I',w,checks/name,'-o',d/'host'],check=True)
    sp.run([d/'host'],check=True)
  return len(tests)
if __name__=='__main__':
 if not __debug__:raise SystemExit(2)
 base=Path(__file__).resolve().parent
 target=Path(sys.argv[1]).resolve()
 sp.run([sys.executable,base/'apply_source.py',target,'--check-patched'],check=True)
 print(run(target,base,json.loads((base/'provenance.json').read_text())['graphics_defaults'],base/'checks/gpu'),'graphics test groups passed')

