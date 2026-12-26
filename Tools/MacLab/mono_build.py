"""Build the mobile Unity Mono interpreter from pinned public sources.
Do not import a developer's framework, guest assembly, or a signed app.
"""
from __future__ import annotations
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import mono_corlib

HERE = Path(__file__).resolve().parent
SOURCES = json.loads((HERE / 'mono_sources.json').read_bytes())
ENGINE = 'libGLaDiOSMono.dylib'


def sha(file: Path) -> str:
    h = hashlib.sha256()
    with file.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def unpack(archive: Path, dest: Path):
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/usr/bin/tar', '-xf', archive, '--strip-components', '1', '-C', dest], check=True)


def interpreter_roots(rewrite):
    # Unity normally uses Boehm with a native JIT stack. Its Boehm adapter
    # ignores Mono's interpreter callback. The mobile interpreter stores live
    # references on separate stacks outside the native thread's stack bounds.
    # Feed only active slots to Boehm while the world is stopped. Scan now
    # (including interior pointers), never retain addresses after resuming.
    file = 'metadata/boehm-gc.c'
    anchor = 'static void\nmono_push_other_roots (void)\n{'
    rewrite(file, anchor, (HERE / 'mono_roots.inc').read_text() + '\n' + anchor)
    register = 'mono_gc_set_gc_callbacks (MonoGCCallbacks *callbacks)\n{\n}'
    rewrite(file, register, register[:-1] + '\tinterp_mark = callbacks->interp_mark_func;\n}')
    handles = '\t\tif (stack)\n\t\t\tpush_handle_stack (stack);'
    rewrite(file, handles, handles + '\n\t\tpush_interpreter_roots (info);')


def adapt(src: Path):
    def rewrite(name, original, updated):
        file = src / 'mono' / name
        text = file.read_text()
        if text.count(original) != 1:
            raise ValueError(f"Unity Mono source mismatch in {name}")
        file.write_text(text.replace(original, updated))
    interpreter_roots(rewrite)
    rewrite('utils/mono-threads-mach-helper.c', 'super.class = nsobject;', 'super.super_class = nsobject;')
    rewrite('metadata/icall.c', '\nICALL_SIGS\n};',
            '\n#define ICALL_SIG_TYPE__Bool ICALL_SIG_TYPE_bool\nICALL_SIGS\n};')
    # Use the iOS configuration without desktop remoting. Unity's GC
    # visitor must not reference a remoting-only class in that build.
    visitor = src / 'mono/metadata/unity-liveness.c'
    body = visitor.read_text()
    check = 'if (!isStruct && mono_class_has_parent_fast(klass, mono_defaults.real_proxy_class)) return FALSE;'
    if body.count(check) != 2:
        raise ValueError('Unexpected Unity GC visitor')
    visitor.write_text(body.replace(check, '#ifndef DISABLE_REMOTING\n\t' + check + '\n#endif'))
    # The no-remoting implementation exists in icall.c. Its declaration
    # is required by the generated internal-call list before its definition.
    guard = '#endif // __MONO_METADATA_ICALL_DECL_H__'
    rewrite('metadata/icall-decl.h', guard, '#if defined(DISABLE_REMOTING) && !defined(ENABLE_NETCORE)\n'
            'ICALL_EXPORT MonoBoolean ves_icall_IsTransparentProxy (MonoObject *proxy);\n#endif\n' + guard)
    # Class initialization can throw while the embedding API is catching
    # exceptions. Conversion consumes MonoError. Reset its output slot so
    # the outer invocation can release it normally, returning the exception.
    rewrite('mini/mini-runtime.c',
            '\tif (!mono_runtime_class_init_full (info->vtable, error)) {\n'
            '\t\tif (exc)\n\t\t\t*exc = (MonoObject*) mono_error_convert_to_exception (error);\n'
            '\t\treturn NULL;\n\t}',
            '\tif (!mono_runtime_class_init_full (info->vtable, error)) {\n'
            '\t\tif (exc) {\n\t\t\t*exc = (MonoObject*) mono_error_convert_to_exception (error);\n'
            '\t\t\terror_init (error);\n\t\t}\n\t\treturn NULL;\n\t}')
    # The iOS library uses no dynamic compiler. For interpreter-only
    # framework builds, also emit Mono's static method and interface
    # dispatch tables. The upstream compiler requests those tables only
    # for mixed-mode framework builds. Keep the runtime's checks intact.
    compiler = src / 'mono/mini/aot-compiler.c'
    text = compiler.read_text()
    lines = text.splitlines(keepends=True)
    count = 0
    for i, line in enumerate(lines):
        if 'acfg->num_trampolines [MONO_AOT_TRAMP_' not in line:
            continue
        if 'mono_aot_mode_is_full (&acfg->aot_opts)' in line:
            lines[i] = line.replace('mono_aot_mode_is_full (&acfg->aot_opts)',
                                    '(mono_aot_mode_is_full (&acfg->aot_opts) || mono_aot_mode_is_interp (&acfg->aot_opts))')
            count += 1
    if count != 5:
        raise ValueError('Unity Mono interpreter table options changed')
    compiler.write_text(''.join(lines))
    for name, marker in [('metadata/w32process-unix-osx.c', 'const struct section_64 *sec = getsectbynamefromheader_64'),
                         ('utils/mono-log-darwin.c', 'asl_log (NULL, NULL, to_asl_priority (level)')]:
        text = (src / 'mono' / name).read_text()
        pos = text.index(marker)
        body = text[text.rindex('\n', 0, pos) + 1:text.index(';', pos) + 1]
        rewrite(name, body, '#pragma clang diagnostic push\n#pragma clang diagnostic ignored "-Wdeprecated-declarations"\n'
                + body + '\n#pragma clang diagnostic pop')


def build(cache: Path, product: Path, simulator: bool = False):
    for name, (_, digest) in SOURCES.items():
        if (cache / name).is_symlink() or sha(cache / name) != digest:
            raise ValueError(f"Unity Mono input changed: {name}")
    cache = cache.resolve()
    product = product.resolve()
    with tempfile.TemporaryDirectory(prefix='gladios-mono-', dir='/private/tmp') as tmp:
        out = Path(tmp)
        src = out / 'src'
        unpack(cache / 'unity-mono.tar.gz', src)
        unpack(cache / 'gc.tar.gz', src / 'external/bdwgc')
        unpack(cache / 'atomic.tar.gz', src / 'external/bdwgc/libatomic_ops')
        adapt(src)
        for project in ('m4', 'autoconf', 'automake', 'libtool'):
            name, = [name for name in SOURCES if name.startswith(project + '-')]
            unpack(cache / name, out / 'gnu' / project)
        res = out / 'MonoRuntime'
        res.mkdir()
        unpack(cache / 'corefx-5b4edb9.tar.gz', src / 'external/corefx')
        unpack(cache / 'corert-11136ad.tar.gz', src / 'external/corert')
        mono_corlib.build(out, cache)
        shutil.copyfile(src / 'LICENSE', res / 'Mono-LICENSE.txt')
        gc = (src / 'external/bdwgc/README.md').read_text()
        (res / 'GC-Copyright.txt').write_text(gc[gc.index('## Copyright & Warranty'):])
        shutil.copyfile(HERE / 'mono_notice.txt', res / 'NOTICE.txt')
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(out), 'TMPDIR': tmp}
        if 'DEVELOPER_DIR' in os.environ:
            env['DEVELOPER_DIR'] = os.environ['DEVELOPER_DIR']
        mode = 'simulator' if simulator else 'device'
        with (out / 'output.log').open('wb') as log:
            result = subprocess.run(['/bin/bash', HERE / 'mono_build.sh', mode], cwd=out, stdout=log, stderr=log,
                                    env=env)
        if result.returncode:
            text = (out / 'output.log').read_text(errors='replace').splitlines()
            print('\n'.join([v for v in text if 'error:' in v or 'No rule' in v][-6:] + text[-12:]))
            raise RuntimeError('Unity Mono build failed')
        lib = out / ENGINE
        command = subprocess.check_output(['xcrun', 'vtool', '-show-build', lib], text=True)
        platforms = [line.split()[-1] for line in command.splitlines() if line.strip().startswith('platform ')]
        if platforms != ['IOSSIMULATOR' if simulator else 'IOS']:
            raise ValueError('Expected one mobile runtime for the selected platform')
        if any(not file.is_file() or any(v in file.read_bytes() for v in (b'/Users/', b'/private/tmp/', b'/var/folders/'))
               for file in (lib, res / 'mscorlib.dll')):
            raise ValueError('Unity Mono product missing or contains a private build path')
        dest = product / 'Frameworks' / ENGINE
        if dest.exists() or dest.is_symlink():
            raise ValueError('Existing Unity runtime')
        shutil.copytree(res, product / 'MonoRuntime')
        shutil.copy(lib, dest)
