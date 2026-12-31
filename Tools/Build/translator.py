# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Build the Windows translators in private target trees, separate from the iOS static libraries."""
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import zipfile

if __package__:
    from . import fetch_inputs, kosmickrisp, options
else:
    import fetch_inputs
    import kosmickrisp
    import options

BASE = Path(__file__).resolve().parents[2] / 'Runtime/Base'
# Local review inputs, never a download or a replacement for the release lock.
# The two experimental manifests live beside the standard subdirectory.
STANDARD_SHA256 = 'ddba1fbc3fa494ca18cb7cebc5b65e287771d827f1d1805f15901944688b73f6'
# Keep the real series digest, but don't reuse a standard manual trial.
APPLE_TUNE_PROFILE = 'standard-apple-m1'
# Explicit, independent research kits. Do not search other subdirectories
# for a replacement if the selected manifest or a patch is missing.
RESEARCH_SHA256 = {
    'scalar': '4bc5ac134dadffa367aea6ee4e9a2a49658d60d45f779041a1d7ef79c4a766a4',
    'scalar-rip': '1abb4540946f7cd0e2cb1d23e164bce6bab6e29e7c837f2b515ed512c9c87e42',
    'vector': '5a9cf216fc90035a5a1cbe631eaf31dd8a8fb1469d98632aac01930439c9c263',
    'wow64-absolute': 'fc387b79a4415d5020b205266e367ab2a0d25dc303230b83db009657f09f32d0',
    'scalar-mask': '6fb84013fa63c60fb30b9da69584d2eb0d4b68ec81199b997ef82ee49139fcad',
    'integer': '22a136495f9f0237310d967f1ea758ba3c72312dd8747847f77e7156e738bf8f',
}
SERIES_SHA256 = '674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c'
# Keep the earlier, independently pinned checkout usable for paired runs.
PREVIOUS_SERIES_SHA256 = '12c8cbd4b917f55b88b29be381b7bc2b7654cacda1fa8693e1097bf30e07eb46'
MODULES = {
    'arm64ec': ('arm64ec-windows/xtajit64.dll', 'arm64ec-windows/xtajit64-avx.dll'),
    'wow64': ('aarch64-windows/xtajit.dll',),
}


def research_variants():
    # A display declaration must never grant access to an unpinned directory.
    _, profiles = options.fex_profiles()
    names = tuple(key.removeprefix('research-') for key in profiles if key.startswith('research-'))
    if set(names) != RESEARCH_SHA256.keys():
        raise ValueError('Research FEX profiles and manifest pins differ')
    return names


def check_research_controls(profile, kind, data):
    """Check actual PE environment names against the setting table, per target."""
    _, profiles = options.fex_profiles()
    fallback, controls = profiles[profile]
    expected = {name for name, target in controls.items() if target in ('both', kind)}
    found = {name.decode() for name in re.findall(rb'(GLADIOS_FEX_[A-Z0-9_]+)\0', data)}
    if fallback != '0' or found != expected:
        raise ValueError(f'Unexpected FEX controls for {profile} {kind}: {sorted(found ^ expected)}')


def add_research_options(parser, group):
    group.add_argument('--research-fex', type=Path, metavar='CHECKOUT',
                       help='Use a separate local research checkout. Requires --variant.')
    parser.add_argument('--variant', choices=research_variants(),
                        help='Select one pinned research kit. See the per-kit defaults in Docs/CPU转译.md.')


def research_kit(parser, args):
    if (args.research_fex is None) != (args.variant is None):
        parser.error('--research-fex and --variant must be used together')
    if args.research_fex is not None:
        return SourceKit(args.research_fex, research=args.variant)
    return None


class SourceKit:
    """Consume the GLaDiOS 1023 bundle without executing its checkout's build scripts."""

    def __init__(self, checkout, *, standard=False, research=None, apple_tune=False):
        if apple_tune and not standard:
            raise ValueError('Apple tuning requires the standard FEX kit')
        directory = checkout.resolve() / 'GLaDiOS/1023'
        if research is not None:
            if standard or research not in RESEARCH_SHA256:
                raise ValueError('Select one known FEX research variant')
            self.profile = 'research-' + research
            directory = directory / 'research' / research
            pins = (RESEARCH_SHA256[research],)
        elif standard:
            self.profile = APPLE_TUNE_PROFILE if apple_tune else 'standard'
            directory = directory / 'standard'
            pins = (STANDARD_SHA256,)
        else:
            self.profile = 'experimental'
            pins = (SERIES_SHA256, PREVIOUS_SERIES_SHA256)
        self._load(directory, pins)

    def _load(self, directory, pins):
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


class ProfiledBuild:
    """Rebuild the original 1023 Windows targets with scheduling and feedback only."""

    profile = 'optimized'
    series_sha256 = '1759470bd87987f48e385a82399250a6f7d5f3a76a7aad0afb5140b5ea0d5e0f'

    def __init__(self):
        directory = Path(__file__).with_name('FEX')
        recipe = SourceKit._read(directory / 'build.json', self.series_sha256)
        plan = json.loads(recipe)
        if plan['archive'] != fetch_inputs.SOURCE_SHA256 or plan['toolchain'] != fetch_inputs.MINGW_SHA256:
            raise ValueError('FEX build recipe targets a different source or compiler')
        self.targets = plan['targets']
        self.sources = set(plan['units'])
        self.script = SourceKit._read(directory / 'build.cmake', plan['cmake'])
        self.counts = {kind: SourceKit._read(directory / (kind + '.txt'), self.targets[kind]['counts'])
                       for kind in MODULES}

    def prepare(self, build, kind, mingw, env):
        # Use the checked bytes, even if files are replaced during the build.
        build.mkdir()
        (build / 'build.cmake').write_bytes(self.script)
        (build / 'CMakeCache.txt').write_text('CMAKE_PROJECT_FEX_INCLUDE:STRING=../out/build.cmake\n')
        counts = build / 'counts.txt'
        counts.write_bytes(self.counts[kind])
        profile = build / 'cold.profdata'
        subprocess.run([mingw / 'llvm-profdata', 'merge', '-o', profile, counts],
                       cwd=build, env=env, check=True)
        fetch_inputs._verify(profile, self.targets[kind]['profile'])

    def check_commands(self, build, kind, *, core_feedback=False):
        selected = set()
        # CMake can spell the same macOS scratch tree /tmp or /private/tmp.
        # Allow only the system aliases, keeping every path below them exact.
        roots = [build]
        if sys.platform == 'darwin':
            for short in (Path('/tmp'), Path('/var')):
                private = Path('/private') / short.name
                if build.is_relative_to(private) and short.resolve() == private:
                    roots.append(short / build.relative_to(private))
        profiles = dict.fromkeys(self.sources, 'cold.profdata')
        if core_feedback:
            if kind != 'arm64ec' or 'Core/Core.cpp' in profiles:
                raise ValueError('Unexpected Core.cpp feedback target')
            profiles['Core/Core.cpp'] = 'core6.profdata'
        sources = {str(root.parent / 'FEX/FEXCore/Source/Interface' / name): name
                   for root in roots for name in profiles}
        expected = {name: [['-fprofile-instr-use=' + str(root / filename),
                            '-Werror=profile-instr-out-of-date', '-Werror=profile-instr-unprofiled']
                           for root in roots] for name, filename in profiles.items()}
        commands = check_apple_tune(build, kind, count=60)
        for row in commands:
            args = shlex.split(row['command'])
            flags = [flag for flag in args if flag.startswith(('-fprofile-', '-fcs-profile-', '-Werror=profile-instr-'))]
            if not flags:
                continue
            source = sources.get(row['file'])
            if ('FEXCore_object.dir' not in Path(row['output']).parts or source in selected
                    or source is None or flags not in expected[source]):
                raise ValueError(f'Unexpected FEX profile options for {kind}: {source}')
            selected.add(source)
        if selected != profiles.keys():
            raise ValueError(f'Missing profiled FEX sources for {kind}')
        return commands, roots

    def core_objects(self, build, kind, *, core_feedback=False):
        """Match each core object to the command and source that produced it."""
        commands, roots = self.check_commands(build, kind, core_feedback=core_feedback)
        prefixes = [str(root.parent / 'FEX/FEXCore/Source') + '/' for root in roots]

        def source_name(path):
            for prefix in prefixes:
                if path.startswith(prefix):
                    name = path[len(prefix):]
                    if all(part not in ('', '.', '..') for part in name.split('/')):
                        return name
            raise ValueError(f'Unexpected FEX source path for {kind}: {path}')

        for row in commands:
            args = shlex.split(row['command'])
            flags = [arg for arg in args if arg.startswith(('-flto', '-fthinlto', '-fno-lto'))]
            obj = Path(row['output'])
            if 'FEXCore_object.dir' not in obj.parts:
                if flags:
                    raise ValueError('Unexpected LTO outside FEXCore_object')
                continue
            if obj.is_absolute() or '..' in obj.parts or obj.as_posix() != row['output']:
                raise ValueError('Unexpected FEX object path')
            source = source_name(row['file'])
            if args[-4:-1] != ['-o', row['output'], '-c'] or source_name(args[-1]) != source:
                raise ValueError(f'Unexpected FEX compile command for {kind}: {obj.name}')
            with (build / obj).open('rb') as stream:
                header = stream.read(4)
            yield source, obj, args, flags, header

    def check(self, build, kind, data):
        self.check_commands(build, kind)
        if hashlib.sha256(data).hexdigest() != self.targets[kind]['module']:
            raise ValueError(f'Unexpected optimized translator for {kind}. Use --template-fex for the original build.')


class LTOBuild(ProfiledBuild):
    """Use full LTO only for the verified subset of each 1023 Windows target."""

    profile = 'optimized-lto'
    recipe_sha256 = 'c394b5d0efaa65afe77e69e4666afd0bd35694c2e89e1ffcfd3abc580fa48205'

    def __init__(self):
        super().__init__()
        directory = Path(__file__).with_name('FEX')
        plan = json.loads(SourceKit._read(directory / 'lto.json', self.recipe_sha256))
        if plan['base'] != self.series_sha256:
            raise ValueError('LTO requires the verified 1023 compiler configuration')
        self.script += b'\n' + SourceKit._read(directory / 'lto.cmake', plan['cmake'])
        self.link_targets = plan['targets']
        self.series_sha256 = self.recipe_sha256

    def check(self, build, kind, data):
        target = self.link_targets[kind]
        sources = set()
        for source, obj, _, flags, header in self.core_objects(build, kind):
            bitcode = header == b'BC\xc0\xde'
            if flags != (['-flto=full'] if bitcode else []):
                raise ValueError(f'Unexpected LTO mode for {kind}: {obj.name}')
            if bitcode:
                if source in sources:
                    raise ValueError(f'Duplicate LTO source for {kind}: {source}')
                sources.add(source)
        names = ('\n'.join(sorted(sources)) + '\n').encode()
        if len(sources) != target['count'] or hashlib.sha256(names).hexdigest() != target['sources']:
            raise ValueError(f'Unexpected LTO sources for {kind}')
        if hashlib.sha256(data).hexdigest() != target['module']:
            raise ValueError(f'Unexpected LTO translator for {kind}')


class WideLTOBuild(LTOBuild):
    """Extend the ARM64EC subset while keeping WoW64 on the same 57 sources."""

    profile = 'optimized-wide-lto'
    extension_sha256 = '2da2e8c0525deaf7d79f16822e91335d6e2c5555c8de5b31b9b446bbafa0db3c'

    def __init__(self):
        super().__init__()
        directory = Path(__file__).with_name('FEX')
        plan = json.loads(SourceKit._read(directory / 'wide.json', self.extension_sha256))
        if plan['base'] != self.series_sha256:
            raise ValueError('Extended ARM64EC LTO requires the verified LTO configuration')
        self.script += b'\n' + SourceKit._read(directory / 'wide.cmake', plan['cmake'])
        self.link_targets['arm64ec'] = plan['arm64ec']
        self.series_sha256 = self.extension_sha256


class DefaultBuild:
    """Keep ARM64EC on the profiled recipe and link-optimize only WoW64."""

    profile = 'optimized-wow64-lto'
    series_sha256 = '2f945cfbe5271b3c6a70da67695781251b69e1be9fe47538b5510de4c73c9c12'

    def __init__(self):
        path = Path(__file__).with_name('FEX') / 'default.json'
        pinned = json.loads(SourceKit._read(path, self.series_sha256))
        self.recipes = {'arm64ec': ProfiledBuild(), 'wow64': LTOBuild()}
        if pinned != {kind: recipe.series_sha256 for kind, recipe in self.recipes.items()}:
            raise ValueError('Unexpected default FEX target recipes')
        # The paired package verifier needs the selected DLLs. LTOBuild.targets
        # describes only the base profile from which its link recipe is derived.
        self.targets = {'arm64ec': self.recipes['arm64ec'].targets['arm64ec'],
                        'wow64': self.recipes['wow64'].link_targets['wow64']}

    def prepare(self, build, kind, mingw, env):
        self.recipes[kind].prepare(build, kind, mingw, env)

    def check(self, build, kind, data):
        self.recipes[kind].check(build, kind, data)


class CoreFeedbackBuild(DefaultBuild):
    """Keep the default WoW64 recipe and extend only ARM64EC Core.cpp."""

    profile = 'optimized-core-feedback'
    extension_sha256 = '9447a5ea16a3abb36ed1d67785c7dcca35fab9fc76082ed92c220cbf5d20e2be'

    def __init__(self):
        super().__init__()
        directory = Path(__file__).with_name('FEX')
        plan = json.loads(SourceKit._read(directory / 'core6.json', self.extension_sha256))
        if plan['base'] != self.series_sha256:
            raise ValueError('Core feedback requires the pinned default build')
        self.extra = plan
        self.core_counts = SourceKit._read(directory / 'core6.txt', plan['counts'])
        self.recipes['arm64ec'].script += b'\n' + SourceKit._read(directory / 'core6.cmake', plan['cmake'])
        self.targets['arm64ec'] = dict(self.targets['arm64ec'], module=plan['module'])
        self.series_sha256 = self.extension_sha256

    def prepare(self, build, kind, mingw, env):
        if kind == 'arm64ec':
            fetch_inputs._verify(build.parent / 'FEX/FEXCore/Source/Interface/Core/Core.cpp', self.extra['source'])
        super().prepare(build, kind, mingw, env)
        if kind == 'arm64ec':
            source = build / 'core6.txt'
            source.write_bytes(self.core_counts)
            profile = build / 'core6.profdata'
            subprocess.run([mingw / 'llvm-profdata', 'merge', '-o', profile, source],
                           cwd=build, env=env, check=True)
            fetch_inputs._verify(profile, self.extra['profile'])

    def check(self, build, kind, data):
        if kind != 'arm64ec':
            return super().check(build, kind, data)
        seen = set()
        disabled = ('@', '-Wno-profile-instr-', '-Wno-error=profile-instr-')
        for source, _, args, flags, header in self.recipes[kind].core_objects(build, kind, core_feedback=True):
            if flags or not header.startswith(b'A\xa6'):
                raise ValueError('Expected native ARM64EC object')
            if source in seen or '-w' in args or any(arg.startswith(disabled) for arg in args):
                raise ValueError('Unexpected ARM64EC core feedback command')
            seen.add(source)
        if hashlib.sha256(data).hexdigest() != self.extra['module']:
            raise ValueError('Unexpected ARM64EC core feedback translator')


class LinkLifetimeKit(SourceKit):
    """Separate teardown experiment on the optimized build. No runtime switches."""

    profile = 'block-links-lifetime'
    manifest = '9beed3de9e659efcafa42924fae3a44af3fd997575b94d538289ce2da3a910e6'
    modules = {
        'arm64ec': '64224d2770fbdab339fc10971ea98f91719b1dc3ac4f48d90bb3d3fde18ca7de',
        'wow64': 'afa4d07eb1b183604c2833f8f1a49fdaec48acc1e0cd023fa3efd898aba8a014',
    }

    def __init__(self, checkout):
        self._load(checkout.resolve() / 'GLaDiOS/1023/research' / self.profile, (self.manifest,))
        self.recipe = ProfiledBuild()

    def prepare(self, build, kind, mingw, env):
        self.recipe.prepare(build, kind, mingw, env)

    def check(self, build, kind, data):
        self.recipe.check_commands(build, kind)
        if hashlib.sha256(data).hexdigest() != self.modules[kind]:
            raise ValueError(f'Unexpected block link lifetime translator for {kind}')


def prepare_apple_tune(build):
    # Bootstrap only the fresh private cache. The pinned script stays intact.
    # project(FEX) resolves this fixed path from its sibling source directory.
    build.mkdir()
    shutil.copyfile(Path(__file__).with_name('fex-apple.cmake'), build / 'fex-apple.cmake')
    (build / 'CMakeCache.txt').write_text('CMAKE_PROJECT_FEX_INCLUDE:STRING=../out/fex-apple.cmake\n')


def check_apple_tune(build, kind, *, count=57):
    """Verify the pinned 1023 compile commands before staging either PE."""
    expected = ['-march=armv8-a+crc']
    if kind == 'arm64ec':
        expected.append('-mcpu=cortex-a78')
    expected.append('-mtune=apple-m1')
    core = []
    commands = json.loads((build / 'compile_commands.json').read_bytes())
    for row in commands:
        flags = [arg for arg in shlex.split(row['command']) if arg.startswith(('-march=', '-mcpu=', '-mtune='))]
        if 'FEXCore_object.dir' in Path(row['output']).parts:
            if flags != expected:
                raise ValueError(f'Unexpected FEX core target flags for {kind}: {flags}')
            core.append(row['output'])
        elif any(arg.startswith('-mtune=') for arg in flags):
            raise ValueError(f'Unexpected tuning outside FEXCore_object for {kind}')
    if len(core) != count or len(set(core)) != count:
        raise ValueError(f'Expected {count} distinct FEXCore_object outputs for {kind}')
    return commands


def stage(work, app, cache, kit, *, secondary=False):
    # This is a separate rebuild of the two Windows PEs. Never replace any
    # component of the locked engine cache or touch the verified IPA on disk.
    folder = work / ('rdr2-translators' if secondary else 'translators')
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
    stock = isinstance(kit, (DefaultBuild, ProfiledBuild))
    feedback = stock or isinstance(kit, LinkLifetimeKit)
    apple_tune = kit.profile == APPLE_TUNE_PROFILE
    for kind, paths in MODULES.items():
        print('从源码编译 Windows 转译器', kind, flush=True)
        root = folder / kind
        source_tree(work / 'native', work / 'bcd-0.1.1023', root, kind)
        build = root / 'out'
        if not stock:
            kit.apply(root, kind)
        if feedback:
            kit.prepare(build, kind, mingw, env)
        if apple_tune:
            prepare_apple_tune(build)
        subprocess.run(['bash', BASE / 'fex-make.sh', kind], cwd=root,
                       env=dict(env, FEX_ARM64EC_BUILD=str(build), FEX_WOW64_BUILD=str(build)), check=True)
        if apple_tune:
            check_apple_tune(build, kind)
        dll = build / 'Bin' / ('lib' + kind + 'fex.dll')
        actual = interface(reader, dll, kind)
        data = dll.read_bytes()
        if any(os.fsencode(p) in data for p in (work, Path.home())):
            raise ValueError(f'Local build path in {dll.name}')
        if feedback:
            kit.check(build, kind, data)
        else:
            markers = (b'GLaDiOS: scalar fold=', b'GLaDiOS: branch moves=') if kind == 'arm64ec' else (b'GLaDiOS: WoW64 bitfields=',)
            if not all(marker in data for marker in markers):
                raise ValueError(f'Missing GLaDiOS code generation settings: {kind}')
            if apple_tune or kit.profile.startswith('research-'):
                check_research_controls(kit.profile, kind, data)
        for path in paths:
            reference = app / path
            fetch_inputs._verify(reference, pinned[reference.name])
            if interface(reader, reference, kind) != actual:
                raise ValueError(f'FEX imports or exports changed: {path}')
            products[path] = dll, hashlib.sha256(data).hexdigest()
    for path, (dll, _) in products.items():
        shutil.copyfile(dll, app / path)
    return {path: digest for path, (_, digest) in products.items()}
