# SPDX-License-Identifier: GPL-3.0-only
# Link the six shared display-string constructors of our executable to
# our SwiftUI localization library before signing the device or simulator app.
from pathlib import Path
import struct, subprocess, sys
name = '@rpath/BCDChinese.framework/BCDChinese'
imports = {
'4TextVyACxcSyRzlufC':'text',
'5LabelVA2A4TextVRszAA5ImageVRs_rlE_06systemE0ACyAeGGqd___SStcSyRd__lufC':'label',
'6ButtonVA2A4TextVRszrlE_4role6actionACyAEGqd___AA0C4RoleVSgyyctcSyRd__lufC':'role',
'6ButtonVA2A4TextVRszrlE_6actionACyAEGqd___yyctcSyRd__lufC':'button',
'9TextFieldVA2A0C0VRszrlE_4text16onEditingChanged0F6CommitACyAEGqd___AA7BindingVySSGySbcyyctcSyRd__lufC':'edit',
'9TextFieldVA2A0C0VRszrlE_4text4axisACyAEGqd___AA7BindingVySSGAA4AxisOtcSyRd__lufC':'field'}
views={('_$s7SwiftUI'+k).encode():('_bcd_zh_'+v).encode() for k,v in imports.items()}
def link(path):
 p=Path(path)
 binary=bytearray(p.read_bytes())
 assert __debug__ and p.name in ('LocalTest','GLaDiOSPreview')
 def read(off,fmt='I'): return struct.unpack_from('<'+fmt,binary,off)
 def write(off,fmt,*values): struct.pack_into('<'+fmt,binary,off,*values)
 def string(off): return bytes(binary[off:binary.index(0,off)])
 assert read(0,'II')==(0xfeedfacf,0x100000c)
 n,size=read(16,'II')
 at=32; libs=[]
 for _ in range(n):
  c,z=read(at,'II')
  if c in [0xc,0x80000018,0x8000001f,0x80000023,0x20]:libs.append(string(at+read(at+8)[0]))
  if c==0x80000034: base,total=read(at+8,'II')
  if c==0x02: syms,count,strings,strlen=read(at+8,'IIII')
  if c==0x19 and string(at+8)==b'__TEXT':
   assert string(at+72)==b'__text'
   textstart=read(at+72+48)[0]
  at+=z
 assert at==32+size and name.encode() not in libs
 swiftui=next(i+1 for i,l in enumerate(libs) if b'/SwiftUI.framework/' in l and l.endswith(b'/SwiftUI'))
 chinese=len(libs)+1
 assert chinese<120
 commandLen=(24+len(name.encode())+8)//8*8
 assert at+commandLen<=textstart and not any(binary[at:at+commandLen])
 write(16,'II',n+1,size+commandLen)
 write(at,'IIIIII',12,commandLen,24,2,65536,65536)
 binary[at+24:at+24+len(name)]=name.encode()
 _,_,istart,table,num,kind,format=read(base,'7I')
 assert kind==1 and format==0 and table<total
 # Original names and offsets are checked before writing either import table.
 binds=[]
 for i in range(num):
  a=base+istart+4*i
  word,=read(a)
  b=base+table+(word>>9)
  binds.append((a,b,string(b),word))
 nl=[]
 for i in range(count):
  a=syms+16*i
  idx,typ,sect,desc=read(a,'IBBH')
  if typ==1: nl.append((a,strings+idx,string(strings+idx),desc))
 for tableRows in (binds,nl):
  selected={key:(a,b,value) for a,b,key,value in tableRows if key in views}
  assert set(selected)==set(views),set(views)-set(selected)
  for key,(a,b,value) in selected.items():
   assert not any(b<=off<=b+len(key) and k!=key or off<=b<=off+len(k) and k!=key for _,off,k,_ in tableRows)
   assert len(views[key])<len(key)
   if tableRows is binds:
    assert value&255==swiftui
    write(a,'I',(value&~255)|chinese)
   else:
    assert value>>8==swiftui
    write(a+6,'H',(value&255)|(chinese<<8))
   binary[b:b+len(key)]=views[key].ljust(len(key),b'\0')
 assert len(binary)==p.stat().st_size and binary[textstart:base]==p.read_bytes()[textstart:base]
 p.write_bytes(binary)
 data=subprocess.check_output(['xcrun','dyld_info','-imports',str(p)])
 assert sum(b'from BCDChinese' in row for row in data.splitlines())==len(views)
 print('Verified six localized views. Original code and game engine bytes unchanged.')
if __name__=='__main__': link(sys.argv[1])
