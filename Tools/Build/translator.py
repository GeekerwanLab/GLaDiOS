# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Build the Windows translators in private target trees, separate from the iOS static libraries."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

if __package__:
    from . import fetch_inputs, kosmickrisp
else:
    import fetch_inputs
    import kosmickrisp

RUNTIME = Path(__file__).resolve().parents[2] / 'Runtime'
BASE = RUNTIME / 'Base'
# The standard build uses only files in this checkout and the usual 1023
# archive. The two experimental series must be selected explicitly.
STANDARD_SHA256 = '445866805baa3238d7451794df2a2bd03184dc715e04786262f6bf879abe7546'
SERIES_SHA256 = '674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c'
# Keep the earlier, independently pinned checkout usable for paired runs.
PREVIOUS_SERIES_SHA256 = '12c8cbd4b917f55b88b29be381b7bc2b7654cacda1fa8693e1097bf30e07eb46'
MODULES = {
    'arm64ec': ('arm64ec-windows/xtajit64.dll', 'arm64ec-windows/xtajit64-avx.dll'),
    'wow64': ('aarch64-windows/xtajit.dll',),
}


class SourceKit:
    """Consume the GLaDiOS 1023 bundle without executing its checkout's build scripts."""

    def __init__(self, checkout=None):
        if checkout is None:
            self.profile = 'standard'
            directory = RUNTIME / 'Translation'
            pins = (STANDARD_SHA256,)
        else:
            self.profile = 'experimental'
            directory = checkout.resolve() / 'GLaDiOS/1023'
            pins = (SERIES_SHA256, PREVIOUS_SERIES_SHA256)
        raw = self._read(directory / 'series.json', *pins)
        self.series_sha256 = hashlib.sha256(raw).hexdigest()
        data = json.loads(raw)
        if data['format'] != 1 or data['archive'] != fetch_inputs.SOURCE_SHA256:
            raise ValueError('FEX source kit is for a different BCD archive')
        self.targets, self.darwin = data['targets'], data['darwin']
        self.patches = {}
        for name, digest in data['sha256'].items():
            self.patches[name] = self._read(directory / name, digest)

    @staticmethod
    def _read(path, digest, *alternatives):
        # Apply the exact bytes verified here, including in concurrent builds.
        if path.is_symlink() or not path.is_file():
            raise ValueError(f'Expected a regular file in the FEX source kit: {path.name}')
        content = path.read_bytes()
        if hashlib.sha256(content).hexdigest() not in (digest, *alternatives):
            raise ValueError(f'FEX source kit SHA-256 mismatch: {path.name}')
        return content

    def apply(self, root, kind, *, darwin=False):
        """Check every original, patch and result for the specific target."""
        step = (self.darwin if darwin else self.targets)[kind]
        for path, digest in step['inputs'].items():
            fetch_inputs._verify(root / path, digest)
        env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(root.parent))
        allowed = set(step['inputs'])
        changed = set()
        for name in step['series']:
            patch = self.patches[name]
            stat = subprocess.check_output(['git', 'apply', '--numstat', '-z'], input=patch, cwd=root, env=env)
            paths = {row.split(b'\t', 2)[-1].decode() for row in stat.split(b'\0') if row}
            if not paths or not paths <= allowed or any(not p.startswith('FEX/') for p in paths):
                raise ValueError(f'Unexpected FEX patch targets: {name}')
            subprocess.run(['git', 'apply', '--whitespace=error'], input=patch, cwd=root, env=env, check=True)
            changed |= paths
        if changed != allowed or changed != set(step['outputs']):
            raise ValueError('Incomplete FEX source transformation')
        for path, digest in step['outputs'].items():
            fetch_inputs._verify(root / path, digest)


def host_tools(cache, root):
    """Use just the two pinned macOS wheels already verified for the graphics build."""
    wheels = kosmickrisp.input_paths(cache / 'inputs')
    files = json.loads(kosmickrisp.LOCK.read_bytes())['files']
    for name in ('cmake', 'ninja'):
        fetch_inputs._verify(wheels[name], files[name]['sha256'])
    with zipfile.ZipFile(wheels['cmake']) as bundle:
        for member in bundle.namelist():
            if member == 'cmake/data/bin/cmake' or member.startswith('cmake/data/share/cmake-'):
                bundle.extract(member, root)
    tools = root / 'cmake/data/bin'
    with zipfile.ZipFile(wheels['ninja']) as bundle:
        executable, = (m for m in bundle.namelist() if m.endswith('.data/scripts/ninja'))
        with bundle.open(executable) as src, (tools / 'ninja').open('xb') as dst:
            shutil.copyfileobj(src, dst)
    for tool in ('cmake', 'ninja'):
        (tools / tool).chmod(0o700)
    return tools


def source_tree(native, stock, root, kind):
    """The two 1023 targets have different verified FEX sources and allocator layouts."""
    if kind == 'arm64ec':
        shutil.copytree(native / 'FEX', root / 'FEX', symlinks=True, ignore=shutil.ignore_patterns('build-ios', '.git'))
    elif kind == 'wow64':
        subprocess.run([sys.executable, '-B', BASE / 'apply_source.py', stock, '--wow', '--copy-to', root],
                       env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(root.parent)), check=True)
    else:
        raise ValueError(f'Unknown FEX target: {kind}')


def interface(tool, dll, kind):
    """Retain Wine's built-in tag, target, hybrid metadata and the complete import/export contract."""
    with dll.open('rb') as f:
        header = f.read(81)
    if header[:2] != b'MZ' or header[64:] != b'Wine builtin DLL\0':
        raise ValueError(f'Missing Wine builtin marker: {dll.name}')
    report = subprocess.check_output([tool, '--file-headers', '--coff-load-config', '--coff-imports',
                                      '--coff-exports', dll], text=True)
    fmt = 'COFF-ARM64EC' if kind == 'arm64ec' else 'COFF-ARM64'
    if (f'Format: {fmt}\n' not in report or 'IMAGE_FILE_DLL ' not in report or
            (kind == 'arm64ec') != ('CHPEMetadata [' in report)):
        raise ValueError(f'Unexpected PE architecture: {dll.name}')
    imports = re.findall(r'^  (?:Name|Symbol|Ordinal): (.+)$', report, re.M)
    if not imports or 'Import {' not in report or 'Export {' not in report:
        raise ValueError(f'Missing FEX imports or exports: {dll.name}')
    return imports


def stage(work, app, cache, kit):
    # This is a separate rebuild of the two Windows PEs. Never replace any
    # component of the locked engine cache or touch the verified IPA on disk.
    folder = work / 'translators'
    folder.mkdir()
    tools = host_tools(cache, folder)
    mingw = work / fetch_inputs.MINGW_DIR / 'bin'
    reader = mingw / 'llvm-readobj'
    pinned = json.loads((BASE / 'provenance.json').read_bytes())['module_sha256']
    env = {k: os.environ[k] for k in ('HOME', 'TMPDIR', 'DEVELOPER_DIR') if k in os.environ}
    env.update(PATH=f'{tools}:/usr/bin:/bin:/usr/sbin:/sbin', MINGW=str(mingw),
               JOBS=str(min(8, os.cpu_count() or 1)), PYTHONDONTWRITEBYTECODE='1', PYTHONNOUSERSITE='1',
               GIT_CEILING_DIRECTORIES=str(folder), SOURCE_DATE_EPOCH='0')
    products = {}
    for kind, paths in MODULES.items():
        print('从源码编译 Windows 转译器', kind, flush=True)
        root = folder / kind
        source_tree(work / 'native', work / 'bcd-0.1.1023', root, kind)
        kit.apply(root, kind)
        build = root / 'out'
        subprocess.run(['bash', BASE / 'fex-make.sh', kind], cwd=root,
                       env=dict(env, FEX_ARM64EC_BUILD=str(build), FEX_WOW64_BUILD=str(build)), check=True)
        dll = build / 'Bin' / ('lib' + kind + 'fex.dll')
        actual = interface(reader, dll, kind)
        data = dll.read_bytes()
        if any(os.fsencode(p) in data for p in (work, Path.home())):
            raise ValueError(f'Local build path in {dll.name}')
        markers = (b'GLaDiOS: scalar fold=', b'GLaDiOS: branch moves=') if kind == 'arm64ec' else (b'GLaDiOS: WoW64 bitfields=',)
        if not all(marker in data for marker in markers):
            raise ValueError(f'Missing GLaDiOS code generation settings: {kind}')
        for path in paths:
            reference = app / path
            fetch_inputs._verify(reference, pinned[reference.name])
            if interface(reader, reference, kind) != actual:
                raise ValueError(f'FEX imports or exports changed: {path}')
            products[path] = dll, hashlib.sha256(data).hexdigest()
    for path, (dll, _) in products.items():
        shutil.copyfile(dll, app / path)
    return {path: digest for path, (_, digest) in products.items()}
