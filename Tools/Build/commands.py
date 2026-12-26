#!/usr/bin/env python3
"""Create a compact CPU-side D3D12 recorder in a separate build directory."""
from pathlib import Path
import argparse, shutil, re
root=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser()
p.add_argument("--source",type=Path,default=root.parent/'work/bcd/r17/graphics/dh')
p.add_argument("--out",type=Path,default=root.parent/'work/bcd/r17/graphics/dj')
a=p.parse_args()
src=a.source
dst=a.out
assert __debug__ and dst.resolve()!=src.resolve()
dst.mkdir(parents=True,exist_ok=True)
for path in src.glob("*.h"):
    if path.name.startswith(("mad_","madeira_")): continue
    shutil.copyfile(path,dst/path.name)
shutil.copyfile(root/'Runtime/Graphics/DeckCommands.h',dst/'DeckCommands.h')
s=(src/'madeira_d3d12.c').read_text()
def update(old,new):
    global s
    assert s.count(old)==1,(old[:45],s.count(old))
    s=s.replace(old,new)
update('struct mad_cmd {\n    enum mad_ck kind;', '#include "DeckCommands.h"\nstruct mad_cmd {\n    enum mad_ck kind;\n    UINT nrt;')
update('        struct bcd_fx_frame bcd_fx;', '        struct bcd_fx_frame *fx;')
rts=next(line for line in s.splitlines(True) if 'struct mad_resource *rt[8]; UINT n;' in line and '} rts;' in line)
update(rts,'        struct ideck_targets rts;\n')
update('    struct mad_cmd *cmds;\n    unsigned ncmds, ccap;',
       '    struct mad_cmd *cmds;\n    struct ideck_cmd_pool extra;\n    unsigned ncmds, ccap;')
update('''    c = &l->cmds[l->ncmds++];
    memset(c, 0, sizeof *c);
    c->kind = kind;''','''    _Static_assert(sizeof(struct mad_cmd)==96, "D3D12 hot command size changed");
    c = &l->cmds[l->ncmds];
    memset(c, 0, sizeof *c);
    if (kind == MC_BCD_FX) {
        c->u.fx=ideck_cmd_append(&l->extra,sizeof(*c->u.fx));
        if (!c->u.fx) return NULL;
    }
    c->kind=kind;
    l->ncmds++;''')
update('free(l->cmds); free(l->used);', 'ideck_cmd_destroy(&l->extra); free(l->cmds); free(l->used);')
update('free(s->cmds); free(s->used);', 'ideck_cmd_destroy(&s->extra); free(s->cmds); free(s->used);')
update('    l->ncmds = 0;\n    l->nused = 0;', '    ideck_cmd_rewind(&l->extra);\n    l->ncmds = 0;\n    l->nused = 0;')
update('        s->cmds = l->cmds;', '        ideck_cmd_exchange(&s->extra, &l->extra);\n        s->cmds = l->cmds;')
update('    s->ncmds = 0; s->nused = 0;', '    ideck_cmd_rewind(&s->extra);\n    s->ncmds = 0; s->nused = 0;')
update('    if (n > 8) n = 8;\n    for (i = 0; i < n && rtvs; i++) {',
       '''    if (n > 8) n = 8;
    if (!ideck_cmd_targets(&l->extra, &c->u.rts, rtvs ? n : 0)) { --l->ncmds; return; }
    for (i = 0; i < n && rtvs; i++) {''')
update('''            memcpy(e.rt, c->u.rts.rt, sizeof e.rt); e.nrt = c->u.rts.n; e.depth = c->u.rts.depth;
            memcpy(e.rtp, c->u.rts.v, sizeof e.rtp); e.dp = c->u.rts.dv;''',
       '''            ideck_cmd_load(&c->u.rts,e.rt,e.rtp);
            e.nrt=c->nrt; e.depth=c->u.rts.depth; e.dp=c->u.rts.dv;''')
s=s.replace('->u.rts.n','->nrt')
s,n=re.subn(r'(\w+)->u\.rts\.rt\[(\w+)\]',r'IDECK_RT_SLOT(\1->u.rts,\2)',s)
assert n==4,n
s,n=re.subn(r'(\w+)->u\.rts\.v\[(\w+)\]',r'IDECK_RT_PART(\1->u.rts,\2)',s)
assert n==2,n
# A bundle can be reset before the parent executes. Deep-copy only the overflow
# slots. Roll back all recording cursors if allocation fails.
update('''    n0 = l->ncmds;
    for (i = 0; i < b->ncmds; i++) {''','''    n0 = l->ncmds;
    struct ideck_cmd_page *page0 = l->extra.page;
    unsigned slot0 = l->extra.next;
    for (i = 0; i < b->ncmds; i++) {''')
update('''        if (!c) { l->ncmds = n0; return; }   /* all or nothing */
        *c = b->cmds[i];''','''        if (c) {
            if (c->kind == MC_BCD_FX) *c->u.fx=*b->cmds[i].u.fx;
            else {
                *c=b->cmds[i];
                if (c->kind==MC_RTS && !ideck_cmd_clone_targets(&l->extra,&c->u.rts)) c=NULL;
            }
        }
        if (!c) {
            l->ncmds=n0; l->ncdata=base;
            l->extra.page=page0; l->extra.next=slot0;
            return;
        }''')
s=s.replace('->u.bcd_fx.', '->u.fx->')
assert not re.search(r'\bu\.(rts\.(n|v|rt)\b|bcd_fx\b)',s)
for name in ('fx_record.h','fx_encode.h'):
    contents=(src/name).read_text()
    assert contents.count('->u.bcd_fx')==1
    (dst/name).write_text(contents.replace('&packet->u.bcd_fx','packet->u.fx').replace('packet->u.bcd_fx=p;','*packet->u.fx=p;'))
(dst/'madeira_d3d12.c').write_text(s)
print("Prepared GLaDiOS recorder in",dst.name)
