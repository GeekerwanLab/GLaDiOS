"""Compile the Unity profile of Mono's public base class library with Roslyn.

The desktop 4.5 profile in the Mono SDK uses 32-bit GC handles. Unity
passes pointer-sized handles and requires the read-only Span signatures.
Only source files selected by the upstream macos_unityjit profile are used.
"""
from __future__ import annotations

from pathlib import Path
import re
import subprocess
import zipfile


def unix_path_checks(core: Path) -> None:
    # This build targets iOS only. On Unix GetInvalidPathChars returns a
    # single NUL, while the obsolete public array is shared and writable.
    # Do not consult that array from the BCL, especially during the file
    # system case probe in PathInternal's type initializer. Keep the public
    # field and methods unchanged for Unity's assembly contract.
    pattern = re.compile(r"\.IndexOfAny \((?:(?:System\.IO\.)?Path\.)?InvalidPathChars\)")
    for name, expected in (('System.IO/Path.cs', 10), ('System.IO/FileStream.cs', 1),
                           ('ReferenceSources/PathInternal.cs', 1)):
        file = core / name
        original = file.read_text()
        if name == 'System.IO/Path.cs' and r"return new char [1] { '\x00' };" not in original:
            raise ValueError('Unexpected Unity Mono Unix path character set')
        updated, count = pattern.subn(lambda _: r".IndexOf ('\0')", original)
        if count != expected:
            raise ValueError(f'Unexpected Unity Mono path checks in {name}')
        if name == 'System.IO/Path.cs':
            # In the iOS profile all directory and volume separators are '/'.
            # Use the single-character overload there. The portability mode
            # can still introduce an alternate separator, so retain its path.
            call = re.compile(r"(\w+)\.(LastIndexOf|IndexOf)Any \( *PathSeparatorChars *(, slast)?\)")

            def single_separator(match):
                target, operation, offset = match.groups()
                return ("(DirectorySeparatorChar == AltDirectorySeparatorChar && "
                        "DirectorySeparatorChar == VolumeSeparatorChar ? "
                        f"{target}.{operation} (DirectorySeparatorChar{offset or ''}) : {match[0]})")

            updated, separators = call.subn(single_separator, updated)
            if separators != 5:
                raise ValueError('Unexpected Unity Mono directory separator lookups')
        file.write_text(updated)


def build(out: Path, cache: Path) -> None:
    src = out / 'src'
    tools = out / 'corlib-tools'
    tools.mkdir()
    sdk = tools / 'dotnet'
    sdk.mkdir()
    subprocess.run(['/usr/bin/tar', '-xf', cache / 'dotnet-sdk-10.0.405-osx-arm64.tar.gz',
                    '-C', sdk], check=True)
    ilasm = tools / 'ilasm'
    with zipfile.ZipFile(cache / 'ilasm-osx-arm64.11.0.1.nupkg') as z:
        ilasm.write_bytes(z.read('runtimes/osx-arm64/native/ilasm'))
    ilasm.chmod(0o700)
    with zipfile.ZipFile(cache / 'mono.cecil.0.11.6.nupkg') as z:
        (tools / 'Mono.Cecil.dll').write_bytes(z.read('lib/netstandard2.0/Mono.Cecil.dll'))

    dotnet = sdk / 'dotnet'
    for binary in (ilasm, dotnet):
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', binary], check=True)
    env = {'HOME': str(tools), 'PATH': '/usr/bin:/bin', 'TMPDIR': str(out),
           'DOTNET_ROOT': str(sdk), 'DOTNET_CLI_HOME': str(tools),
           'DOTNET_CLI_TELEMETRY_OPTOUT': '1', 'DOTNET_NOLOGO': '1',
           'DOTNET_GENERATE_ASPNET_CERTIFICATE': 'false', 'DOTNET_SKIP_FIRST_TIME_EXPERIENCE': '1'}
    mcs = src / 'mcs'
    core = mcs / 'class/corlib'
    unix_path_checks(core)
    target = out / 'MonoRuntime/mscorlib.dll'
    refs = tools / 'references.rsp'
    assemblies = sorted((sdk / 'packs/Microsoft.NETCore.App.Ref').glob('10.*/ref/net10.0/*.dll'))
    if not assemblies:
        raise ValueError('Missing compiler reference assemblies')
    refs.write_text(''.join('-r:' + str(a) + '\n' for a in assemblies))
    csc = sdk / 'sdk/10.0.405/Roslyn/bincore/csc.dll'

    def run(*args):
        subprocess.run(args, env=env, cwd=core, check=True)

    def tool(name, *args):
        dll = tools / (name + '.dll')
        run(dotnet, csc, '-nologo', '-noconfig', '-nostdlib+', '-target:exe', '@' + str(refs),
            '-out:' + str(dll), *args)
        (tools / (name + '.runtimeconfig.json')).write_text(
            '{"runtimeOptions":{"tfm":"net10.0","framework":{"name":"Microsoft.NETCore.App","version":"10.0.0"}}}')
        return dll

    gen = tool('gensources', mcs / 'tools/gensources/gensources.cs')
    replace = tool('replace', '-r:' + str(tools / 'Mono.Cecil.dll'),
                   mcs / 'tools/cil-stringreplacer/cil-stringreplacer.cs',
                   mcs / 'class/Mono.Options/Mono.Options/Options.cs')
    consts = mcs / 'build/common/Consts.cs.in'
    abi = re.search(r'^MONO_CORLIB_VERSION=(.+)$', (src / 'configure.ac').read_text(), re.M)
    if not abi:
        raise ValueError('Unknown Mono interface version')
    consts.with_suffix('').write_text(consts.read_text().replace('@MONO_CORLIB_VERSION@', abi[1].strip())
                                     .replace('@MONO_VERSION@', '6.13.0'))
    sources = tools / 'core.rsp'
    run(dotnet, gen, '--strict', '--platformsdir:../../build', sources, 'corlib.dll', 'macos', 'unityjit')
    feature = re.search(r'^REFERENCE_SOURCES_FLAGS = -d:(.+)$', (core / 'Makefile').read_text(), re.M)
    if not feature:
        raise ValueError('No base class library feature set')
    defines = ('BIT64,NET_4_0,NET_4_5,NET_4_6,MONO,UNITY_JIT,UNITY,WIN_PLATFORM,DISABLE_COM,INSIDE_CORLIB,'
               'MONO_CULTURE_DATA,LIBC,REGISTRY_ASSEMBLY,MONO_FEATURE_SRE,FEATURE_MACL,FEATURE_REMOTING,'
               'MONO_COM,FEATURE_COMINTEROP,FEATURE_ROLE_BASED_SECURITY,MONO_FEATURE_THREAD_ABORT,'
               'MONO_FEATURE_THREAD_SUSPEND_RESUME,MONO_FEATURE_MULTIPLE_APPDOMAINS,MONO_FEATURE_CONSOLE,'
               'MONO_FEATURE_APPLETLS')
    args = tools / 'core-options.rsp'
    options = ['-nostdlib+', '-unsafe', '-target:library', '-optimize+', '-deterministic', '-langversion:10',
               '-runtimemetadataversion:v4.0.30319', '-nowarn:612,618,3001,3002,3003,1699',
               '-define:' + feature[1].strip() + ',' + defines, '-resource:LinkerDescriptor/mscorlib.xml',
               '-pathmap:' + str(src) + '=/unity']
    options += ['-resource:resources/' + path.name for path in sorted((core / 'resources').glob('collation*.bin'))]
    args.write_text('\n'.join(options) + '\n')
    run(dotnet, csc, '-nologo', '-noconfig', '-out:' + str(target), '@' + str(args), '@' + str(sources))
    # Use Mono's own final build step for framework resources and intrinsic methods.
    part = tools / 'corlib.unsafe.dll.tmp'
    run(ilasm, core / 'System.Runtime.CompilerServices/Unsafe.il', '-dll', '-noautoinherit', '-output=' + str(part))
    run(dotnet, replace, '--mscorlib-debug', '--resourcestrings:' + str(mcs / 'class/referencesource/mscorlib/mscorlib.txt'),
        '--ilreplace:' + str(part), target)
    documents = [src / 'Third Party Notices.md']
    for library in ('corefx', 'corert'):
        documents.extend(src / 'external' / library / name for name in
                         ('LICENSE.TXT', 'PATENTS.TXT', 'THIRD-PARTY-NOTICES.TXT'))
    (target.parent / 'Corlib-Notices.txt').write_bytes(b'\n'.join(file.read_bytes() for file in documents))
