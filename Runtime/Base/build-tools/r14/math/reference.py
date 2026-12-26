"""Compare two BCD 1023 images in full, allowing only COFF time & CodeView ID."""
from pathlib import Path
from hashlib import sha256
import os
ref=Path(os.environ['SHIP'])/'ucrtbase.dll'
def normalize(p):
 b=bytearray(p.read_bytes())
 assert len(b)==1769472 and b[0x80:0x84]==b[0xceec4:0xceec8]
 assert b[0x7c:0x7e]==b'\x64\x86' and b[0xceedc:0xceee0]==b'RSDS' and b[0xceee8:0xceef0]==b'LLD PDB.'
 for i,n in [(0x80,4),(0xceec4,4),(0xceee0,8)]: b[i:i+n]=bytes(n)
 return sha256(b).hexdigest()
a=normalize(ref)
assert a==normalize(Path('out/retained.dll'))
print('Wine 12.0-rc2 unmodified matches 1023 except time and CodeView',a)
