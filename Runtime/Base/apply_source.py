#!/usr/bin/env python3
"""Recreate ARM64EC or WOW64 build inputs without modifying upstream."""
from pathlib import Path
import argparse, hashlib, json, os, plistlib, shutil, stat, subprocess, sys, tempfile

BASE=Path(__file__).resolve().parent

def require(cond,err):
    if not cond:
        raise SystemExit(err)

def digest(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda:f.read(1<<20),b''):
            h.update(block)
    return h.hexdigest()

def checked(root,name):
    p=root/name
    require(p.resolve().is_relative_to(root) and not p.is_symlink(),f'Unsafe input {name}')
    return p

def translations(meta):
    path=checked(BASE,'LocalChinese/zh-Hans.json')
    require(digest(path)==meta['locales'],'Changed translation source')
    ui=json.loads(path.read_text(encoding='utf8'))
    other=ui.pop('other')
    require(not ui['exact'].keys() & other.keys(),'Duplicate translation')
    tables={'Resources/BCDDisplay.plist':ui,
            'Resources/zh-Hans.lproj/Localizable.strings':{**ui['exact'],**other}}
    return {k:plistlib.dumps(v,fmt=plistlib.FMT_BINARY) for k,v in tables.items()}

def verify(root,files,after,launch):
    phase='after' if after else 'before'
    for name,entry in files.items():
        p=checked(root,name)
        expected=entry[phase]
        require((not p.exists()) if expected is None else p.is_file() and digest(p)==expected,
                f'{phase} mismatch: {name}')
    if after:
        for name,value in launch.items():
            path=checked(root,'LocalChinese/'+name)
            require(path.is_file() and digest(path)==value,f'LocalChinese drift {name}')

def source_copier():
    """Prefer independent copy-on-write files for a single staging tree."""
    if sys.platform != 'darwin':
        return shutil.copy2
    try:
        import ctypes
        libc = ctypes.CDLL(None)
        clone = libc.clonefile
        clone.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32)
        clone.restype = ctypes.c_int
        attrs = libc.listxattr
        attrs.argtypes = (ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int)
        attrs.restype = ctypes.c_ssize_t
    except (ImportError, AttributeError, OSError):
        return shutil.copy2

    # Darwin flags from sys/clonefile.h and sys/xattr.h.
    clone_flags = 0x0001 | 0x0002  # CLONE_NOFOLLOW | CLONE_NOOWNERCOPY
    xattr_nofollow = 0x0001

    def copy(src, dst):
        nonlocal clone
        if clone is None:
            return shutil.copy2(src, dst)
        info = os.lstat(src)
        path = os.fsencode(src)
        # clonefile strips set-ID bits and copies extended attributes, unlike copy2.
        if (not stat.S_ISREG(info.st_mode) or info.st_mode & (stat.S_ISUID | stat.S_ISGID)
                or getattr(info, 'st_flags', 0) or attrs(path, None, 0, xattr_nofollow) != 0):
            return shutil.copy2(src, dst)
        if clone(path, os.fsencode(dst), clone_flags) == 0:
            return dst
        # Avoid repeated failed clones on unsupported volumes. Never copy
        # through an unexpected entry in the private staging directory.
        if os.path.lexists(dst):
            raise FileExistsError(dst)
        clone = None
        return shutil.copy2(src, dst)

    return copy

def apply(root,args,files,patches,launch,generated):
    dst=args.copy_to.resolve() if args.copy_to else None
    if dst:
        require(dst.parent.is_dir() and not dst.exists() and not args.copy_to.is_symlink()
                and not dst.is_relative_to(root),'Choose a fresh output outside upstream')
    require(not (root/'LocalChinese').exists(),'Provide a clean upstream tree')
    with tempfile.TemporaryDirectory(dir=dst.parent if dst else None) as stage:
        stage=Path(stage).resolve()/'src'
        stage.mkdir()
        if not dst:
            # For validation, only the affected inputs need a working copy.
            for name,entry in files.items():
                if entry['before'] is not None:
                    (stage/name).parent.mkdir(parents=True,exist_ok=True)
                    shutil.copyfile(root/name,stage/name)
        else:
            sub=Path('FEX' if args.wow else '.')
            shutil.copytree(root/sub,stage/sub,symlinks=True,dirs_exist_ok=True,
                            ignore=shutil.ignore_patterns('.git'),copy_function=source_copier())
        verify(stage,files,False,{})
        for patch in patches:
            subprocess.run(['git','apply','--whitespace=nowarn',patch],cwd=stage,check=True)
        for name in launch:
            target=checked(stage,'LocalChinese/'+name)
            target.parent.mkdir(parents=True,exist_ok=True)
            if name in generated:
                target.write_bytes(generated[name])
            else:
                shutil.copyfile(checked(BASE,'LocalChinese/'+name),target)
        verify(stage,files,True,launch)
        if dst:
            require(not dst.exists() and not dst.is_symlink(),'Destination appeared')
            stage.rename(dst)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('upstream',type=Path)
    ap.add_argument('--wow',action='store_true')
    ap.add_argument('--archive',type=Path)
    group=ap.add_mutually_exclusive_group()
    group.add_argument('--copy-to',type=Path)
    group.add_argument('--check-patched',action='store_true')
    args=ap.parse_args()
    root=args.upstream.resolve(strict=True)
    meta=json.loads((BASE/'provenance.json').read_bytes())
    if args.archive:
        require(digest(args.archive)==meta['release_sha256']['BCD-source.tar.xz'],'Wrong archive')
    require((root/'FEX').is_dir() and (args.wow and args.check_patched or
        (root/'LICENSE-BCD.md').is_file() and (root/'wine').is_dir()),'Expected public source root')
    filename=('wow-' if args.wow else '')+'source-hashes.json'
    entries=checked(BASE,filename)
    require(digest(entries)==meta['map_sha256'][filename],'Changed source checksums')
    files=json.loads(entries.read_bytes())
    # Retain the original runtime's upstream manifest separately from
    # the three reviewed display-only edits to the GLaDiOS launcher.
    localized=meta.get('ideck_localized_sha256',{})
    require(set(localized)<=set(meta['launcher_sha256']),'Unknown localized component')
    launch={} if args.wow else {**meta['launcher_sha256'],**localized}
    sequence=['shared','wow64'] if args.wow else ['shared','arm64ec','wine','d3d12']
    patches=[]
    for key in sequence:
        p=checked(BASE,'patches/'+key+'.patch')
        require(digest(p)==meta['patches'][key],'Changed patch '+key)
        patches.append(p)
    verify(root,files,args.check_patched,launch)
    if not args.check_patched:
        apply(root,args,files,patches,launch,{} if args.wow else translations(meta))
    print(sequence[1],len(files),'patched files and',len(launch),'launcher files verified')

if __name__=='__main__':
    main()
