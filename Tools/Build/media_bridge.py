#!/usr/bin/env python3
"""Rebuild the DXGI and D3D11 modules that negotiate HDR in games.

Use the restored DXMT sources, pinned Meson file lists and WineMetal exports.
Apply the remaining optional compatibility patches only to the -src pair.
See tools/build-d3d11-dll.sh and tools/build-dxgi-dll.sh in the BCD tree.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def run(*args):
    subprocess.run(args, check=True)


def capture(*args):
    return subprocess.check_output(args, text=True)


def sources(folder, name):
    # Only consume the named literal source array, before platform branches.
    text = (folder/'meson.build').read_text()
    block = text.split(name + ' = ', 1)[1].split(']', 1)[0]
    entries = re.findall(r"^\s*'([^']+\.(?:cpp|c))'", block, re.M)
    if not entries:
        raise ValueError(f'No {name} in {folder}')
    return [folder/f for f in entries]


def names(tool, dll, category='exports'):
    text = capture(tool, '--coff-' + category, dll)
    return set(re.findall(r'^\s*Name:[ \t]+(\S+)', text, re.M))


def compatibility_tree(native, work):
    """Some games and the MetalFX compatibility path load the -src modules."""
    root = work / 'compat'
    shutil.copytree(native/'dxmt', root/'dxmt')
    shutil.copytree(native/'iDeckMedia', root/'iDeckMedia')
    header = Path('madeira-d3d12/src/pe/madeira_graphics_entry.h')
    (root/header).parent.mkdir(parents=True)
    shutil.copyfile(native/header, root/header)
    src = root/'dxmt/src'
    for patch, target in (
            ('patch-dxgi-composition.py', 'dxgi/dxgi_factory.cpp'),
            ('patch-dxgi-modes-any-bpp.py', 'dxgi/dxgi_output.cpp'),
            ('patch-d3d11-src-all-arch.py', '.'),
            ('patch-d3d11-src-lsfg-bridge.py', 'd3d11')):
        run(sys.executable, '-B', native/'tools'/patch, src/target)
    return root/'dxmt'


def mark_builtin(dll):
    """Wine's i386 loader identifies its own libraries by a DOS stub tag.

    Same operation on our newly linked modules as wine/tools/winebuild/
    spec32.c:make_builtin_files, without requiring a second host Wine build.
    """
    tag = b'Wine builtin DLL\0'
    with dll.open('r+b') as f:
        header = f.read(64)
        offset = int.from_bytes(header[60:64], 'little')
        f.seek(offset)
        if header[:2] != b'MZ' or offset < 64 + len(tag) or f.read(4) != b'PE\0\0':
            raise ValueError(f'Not a Wine-compatible PE module: {dll.name}')
        f.seek(64)
        f.write(tag)


def build(native, reference, tools, work, output, target, jobs, compat=False):
    legacy = target == 'i386'
    triplet, machine = ('i686', 'i386') if legacy else ('arm64ec', 'arm64ec')
    compiler = tools/(triplet+'-w64-mingw32-clang')
    cxx = Path(str(compiler)+'++')
    readobj = tools/'llvm-readobj'
    root = compatibility_tree(native, work) if compat else native/'dxmt'
    src = root/'src'
    suffix = '-src' if compat else ''
    obj = work/(target+suffix)
    obj.mkdir()
    output.mkdir(exist_ok=compat)
    exports = names(readobj, reference/'winemetal.dll')
    if 'MadeiraCtl' not in exports:
        raise ValueError('The WineMetal input lacks the runtime control bridge')
    definition = obj/'winemetal.def'
    definition.write_text('LIBRARY winemetal.dll\nEXPORTS\n' + '\n'.join(sorted(exports)) + '\n')
    run(tools/'llvm-dlltool', '-m', machine, '-d', definition, '-l', obj/'libwinemetal.a')

    util = sources(src/'util', 'util_src')
    wsi = 'win32' if legacy else 'headless'
    util.extend(src/'util'/f'wsi_{part}_{wsi}.cpp' for part in ['monitor', 'window'])
    util.append(src/'util/wsi_platform_win32.cpp')
    parser = root/'libs/DXBCParser'
    libraries = {'util': util, 'dxmt': sources(src/'dxmt', 'dxmt_src'),
                 'parser': sources(parser, 'dxbc_parser_src')}
    modules = {'dxgi': sources(src/'dxgi', 'dxgi_src'),
               'd3d11': sources(src/'d3d11', 'd3d11_src') + sources(src/'d3d11', 'd3d10_src')}
    if compat:
        modules['d3d11'].append(src/'d3d11/d3d11_lsfg_bridge.cpp')
    common = ['-O3', '-DNDEBUG', '-fblocks', '-DNOMINMAX', '-D_WIN32_WINNT=0xa00',
              '-DDXMT_IOS=1', '-Wno-microsoft-exception-spec', '-Wno-extern-c-compat',
              '-Wno-unknown-pragmas', '-Wno-missing-braces', f'-ffile-prefix-map={root}/=']
    if legacy:
        common += ['-msse3', '-mfpmath=sse']
    paths = [root/'include', root/'libs', parser, work]
    paths.extend(src/d for d in ['d3d11', 'dxgi', 'dxmt', 'airconv', 'winemetal', 'util'])
    common.extend(f'-I{p}' for p in paths)

    def compile_one(source):
        dest = obj/('_'.join(source.resolve().relative_to(root).parts) + '.o')
        command = [compiler] if source.suffix == '.c' else [cxx, '-std=c++20', '-DDXMT_PAGE_SIZE=4096']
        run(*command, *common, '-c', source, '-o', dest)
        return dest

    objects = {}
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        for name, files in {**libraries, **modules}.items():
            objects[name] = list(pool.map(compile_one, files))
            if name in libraries:
                run(tools/'llvm-ar', 'rcsD', obj/f'lib{name}.a', *objects[name])

    for name in modules:
        folder = src/name
        dll = output/(name+suffix+'.dll')
        resource = obj/(name+'.res.o')
        run(tools/(triplet+'-w64-mingw32-windres'), '-i', folder/'version.rc', '-o', resource)
        libs = [obj/'libdxgi.a', obj/'libparser.a'] if name == 'd3d11' else []
        options = ['-Wl,--enable-stdcall-fixup', '-Wl,--kill-at'] if legacy else []
        run(cxx, '-shared', '-o', dll, *objects[name], resource, folder/(name+'.def'),
            *libs, obj/'libdxmt.a', obj/'libwinemetal.a', obj/'libutil.a', '-lntdll',
            '-static', '-Wl,--file-alignment=4096', '-Wl,--no-insert-timestamp',
            f'-Wl,--out-implib,{obj}/lib{name}.a', *options, '-lkernel32', '-luser32', '-lgdi32',
            '-lwinspool', '-lshell32', '-lole32', '-loleaut32', '-luuid', '-lcomdlg32', '-ladvapi32')
        previous = reference/dll.name
        if not names(readobj, previous) or names(readobj, dll) != names(readobj, previous):
            raise ValueError(f'Unexpected export change in {target}/{dll.name}')
        new_imports = names(readobj, dll, 'imports') - names(readobj, previous, 'imports')
        if new_imports:
            raise ValueError(f'Unexpected dependency in {target}/{dll.name}: {sorted(new_imports)}')
        if previous.read_bytes()[64:81] == b'Wine builtin DLL\0':
            mark_builtin(dll)
        print(target, dll.name, 'exports verified', flush=True)
    if not legacy:
        run(sys.executable, '-B', native/'tests/host/check-x64-graphics-entry.py',
            '--factory', output/('dxgi'+suffix+'.dll'), '--d3d11', output/('d3d11'+suffix+'.dll'))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage_media(folder, app):
    """Install only verified DXMT files in the private, not yet signed copy."""
    manifest = json.loads((folder/'verified.json').read_text())
    expected = {f'{arch}/{dll}' for arch in ('arm64ec-windows', 'i386-windows')
                if arch == 'arm64ec-windows' or (app/arch/'d3d11.dll').is_file()
                for dll in ('d3d11.dll', 'dxgi.dll')}
    if any((app/'arm64ec-windows'/(dll+'-src.dll')).exists() for dll in ('dxgi','d3d11')):
        expected.update(('arm64ec-windows/d3d11-src.dll', 'arm64ec-windows/dxgi-src.dll'))
    if set(manifest) != expected:
        raise ValueError('Media build and IPA have different Direct3D module sets')
    for relative in expected:
        src, dst = folder/relative, app/relative
        if (not dst.is_file() or dst.is_symlink() or not dst.resolve().is_relative_to(app.resolve())
                or src.is_symlink() or digest(src) != manifest[relative]):
            raise ValueError(f'Media module verification failed for {relative}')
    for relative in expected:
        shutil.copy2(folder/relative, app/relative)
    return manifest


def stage_graphics(folder, app):
    """Stage the two D3D12 entry points and the matching DXMT set for iv."""
    d3d12 = folder/'madeira_d3d12.dll'
    if (d3d12.is_symlink() or b'madeira_d3d12 bc1 converter ea968d228a68b060\0'
            not in d3d12.read_bytes()):
        raise ValueError('Unexpected D3D12 converter')
    # NGX has no media changes. Its pinned implementation must still match.
    if digest(folder/'nvngx.dll') != digest(app/'BCDMetalFX/nvngx.dll'):
        raise ValueError('MetalFX NGX differs from the iv runtime')
    copies = ['arm64ec-windows/d3d12.dll', 'arm64ec-windows/madeira_d3d12.dll']
    for key in copies:
        dst = app/key
        if dst.is_symlink() or not dst.is_file() or not dst.resolve().is_relative_to(app.resolve()):
            raise ValueError(f'Unexpected D3D12 path: {key}')
    if digest(app/copies[0]) != digest(app/copies[1]):
        raise ValueError('Mismatched iv D3D12 entry points')
    manifest = stage_media(folder/'media', app)
    for key in copies:
        shutil.copy2(d3d12, app/key)
        manifest[key] = digest(d3d12)
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('native', 'upstream_app', 'mingw', 'output'):
        parser.add_argument(name, type=Path)
    parser.add_argument('--jobs', type=int, default=min(os.cpu_count() or 4, 10))
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir()
    native = args.native.resolve(strict=True)
    with tempfile.TemporaryDirectory(dir=out) as scratch:
        work = Path(scratch)
        sdk = capture('xcrun', '--sdk', 'iphoneos', '--show-sdk-path').strip()
        shader = work/'dxmt_command.metallib'
        run('xcrun', 'metal', '-isysroot', sdk, '-std=metal3.1', '--target=air64-apple-ios18.0',
            f'-fmodules-cache-path={work}/cache', '-o', shader, native/'dxmt/src/dxmt/dxmt_command.metal')
        run('xxd', '-n', 'dxmt_command', '-i', shader, work/'dxmt_command.h')
        (work/'version.h').write_text((native/'dxmt/version.h.in').read_text().replace('@VCS_TAG@', 'GLaDiOS-1023'))
        for target in ('arm64ec', 'i386'):
            arch = target + '-windows'
            ref = args.upstream_app.resolve()/arch
            if target == 'i386' and not (ref/'d3d11.dll').is_file():
                continue
            build(native, ref, args.mingw.resolve(), work, out/arch, target, args.jobs)
            if target == 'arm64ec' and (ref/'d3d11-src.dll').is_file():
                build(native, ref, args.mingw.resolve(), work, out/arch, target, args.jobs, compat=True)
    manifest = {str(p.relative_to(out)): digest(p)
                for p in sorted(out.glob('*-windows/*.dll'))}
    (out/'verified.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    main()
