"""Build the iOS KosmicKrisp ICD from the same sources used by restore.py."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from urllib.parse import unquote, urlsplit

if __package__:
    from . import fetch_inputs
else:
    import fetch_inputs


TOOLS = Path(__file__).resolve().parent
PATCHES = TOOLS.parents[1] / 'Runtime/Graphics/KosmicKrisp'
LOCK = TOOLS / 'kosmickrisp.lock.json'
RECIPE = TOOLS / 'kosmickrisp.sh'
PIN = 'b39d173ca9369c19fda2635be6655d308067e52d'
BASE = 37
COUNT = 53
LIB = 'gl/libvulkan_kosmickrisp'
SHIM, DRIVER, VERSION = (LIB + suffix for suffix in ('.dylib', '_real.dylib', '.version'))
LICENSE = 'licenses/KosmicKrisp-Mesa-license.rst'
FILES = (SHIM, DRIVER, VERSION, LICENSE)
RELEASE = f'mesa-{PIN} profile=playport patches={COUNT} llvm=22.1.8\n'


def series(directory, first, last):
    paths = sorted(directory.glob('*.patch'))
    if ([p.name.split('-', 1)[0] for p in paths] != [f'{i:04d}' for i in range(first, last + 1)]
            or any(p.is_symlink() or not p.is_file() for p in paths)):
        raise ValueError(f'KosmicKrisp 补丁序列不匹配，预期 {first:04d}–{last:04d}')
    return paths


def install_series(native):
    """Extend the verified 1023 baseline. Do not touch a caller's Mesa checkout."""
    directory = native / 'build/mesa-ios/playport-patches'
    series(directory, 1, BASE)
    for patch in series(PATCHES, BASE + 1, COUNT):
        with (directory / patch.name).open('xb') as dest:
            dest.write(patch.read_bytes())


def command(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def fetch_git(path, project, commit, offline):
    if not path.exists() and not path.is_symlink():
        if offline:
            raise ValueError('离线缓存缺少 ' + path.name)
        print('下载', path.name, flush=True)
        with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
            repo = Path(tmp) / 'bare'
            subprocess.run(['git', 'init', '-q', '--bare', repo], check=True)
            command('git', '-C', repo, '-c', 'credential.helper=', 'fetch', '-q', '--depth=1',
                    f'https://github.com/KhronosGroup/{project}.git', commit,
                    env=dict(os.environ, GIT_TERMINAL_PROMPT='0'))
            if command('git', '-C', repo, 'rev-parse', 'FETCH_HEAD') != commit:
                raise ValueError('Khronos 源码版本不匹配')
            command('git', '-C', repo, 'update-ref', 'HEAD', commit)
            repo.rename(path)
    if (path.is_symlink() or not path.is_dir()
            or command('git', '-C', path, 'rev-parse', '--is-bare-repository') != 'true'
            or command('git', '-C', path, 'rev-parse', 'HEAD^{commit}') != commit):
        raise ValueError('KosmicKrisp 构建依赖版本不匹配 ' + path.name)
    command('git', '-C', path, 'fsck', '--no-dangling', '--no-progress')


def input_paths(folder):
    return {name: folder / unquote(urlsplit(dep['url']).path.split('/')[-1])
            for name, dep in json.loads(LOCK.read_bytes())['files'].items()}


def resolve(cache, offline):
    """Pin downloads, including the host tools. No SDK or compiler for --fetch-only."""
    folder = cache.resolve() / 'KosmicKrisp/inputs'
    lock = json.loads(LOCK.read_bytes())
    if not offline:
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    for name, path in input_paths(folder).items():
        dep = lock['files'][name]
        url = dep['url']
        if path.exists() or path.is_symlink():
            fetch_inputs._verify(path, dep['sha256'])
        elif offline:
            raise ValueError('离线缓存缺少 ' + path.name)
        else:
            fetch_inputs._fetch(path, dep['sha256'], False, url=url)
    for project, commits in lock['khronos'].items():
        for commit in commits:
            fetch_git(folder / f'{project}-{commit}', project, commit, offline)
    return folder.parent


def stock_recipes(cache, work, *, offline):
    """The signed legacy pipeline and Mac GPU test only need this part of stock."""
    stock = cache / fetch_inputs.SOURCE
    if not offline and not stock.exists() and not stock.is_symlink():
        fetch_inputs._fetch(stock, fetch_inputs.SOURCE_SHA256, False)
    fetch_inputs._verify(stock, fetch_inputs.SOURCE_SHA256)
    native = work / 'bcd-0.1.1023'
    subprocess.run(['/usr/bin/tar', '-xJf', stock, '-C', work,
                    'bcd-0.1.1023/build/mesa-ios'], check=True)
    install_series(native)
    return native


def prepare_mesa(native, inputs, tools):
    """Apply without fuzz to a clean copy, then check the actual postimages."""
    build = native / 'build/mesa-ios'
    work = tools / 'kosmickrisp/playport'
    work.mkdir(parents=True)
    archive = f'mesa-{PIN}.tar.gz'
    shutil.copyfile(inputs / archive, work / archive)
    source = work / f'mesa-{PIN}'
    subprocess.run([tools / 'python/bin/python3', build / 'fetch-playport.py', work], check=True)
    for patch in series(build / 'playport-patches', 1, COUNT):
        subprocess.run(['/usr/bin/patch', '-s', '-p1', '-N', '-F', '0', '-t', '-i', patch],
                       cwd=source, check=True)
        digest = hashlib.sha256(patch.read_bytes()).hexdigest()
        (source / ('.madeira-applied-' + patch.name)).write_text(digest + '\n')
    lock = json.loads(LOCK.read_bytes())
    for path, digest in lock['patched'].items():
        fetch_inputs._verify(source / path, digest)
    print(f'KosmicKrisp 已应用 {COUNT} 个补丁，核实 {len(lock["patched"])} 个源码文件', flush=True)
    return source


def prepare_khronos(inputs, tools):
    host = tools / 'kosmickrisp-host/src'
    host.mkdir(parents=True)
    for project, commits in json.loads(LOCK.read_bytes())['khronos'].items():
        for commit in commits:
            name = f'{project}-{commit}'
            command('git', '-c', 'advice.detachedHead=false', 'clone', '-q', '--no-local',
                    '--depth=1', inputs / name, host / name)
            if command('git', '-C', host / name, 'rev-parse', 'HEAD') != commit:
                raise ValueError('Khronos checkout mismatch: ' + name)


def key(sdk):
    """Include the stock 37 patches/recipes via the verified 1023 archive."""
    digest = hashlib.sha256((fetch_inputs.SOURCE_SHA256 + sdk).encode())
    for path in (Path(__file__), RECIPE, LOCK, *series(PATCHES, BASE + 1, COUNT)):
        digest.update(path.name.encode() + b'\0' + hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def publish(output, target):
    # A concurrent build may have completed this exact key. The caller
    # validates the winning cache, including when output lost that race.
    try:
        output.rename(target)
    except OSError:
        if not target.is_dir() or target.is_symlink():
            raise


def tree_digest(folder):
    """LLVM installs both shared libraries and symlinks, plus generated headers."""
    digest = hashlib.sha256()
    for path in sorted(folder.rglob('*')):
        if path.is_symlink():
            if not path.resolve(strict=True).is_relative_to(folder):
                raise ValueError('LLVM 本地链接指向缓存外部')
            content = b'L' + os.fsencode(os.readlink(path))
        elif path.is_file():
            h = hashlib.sha256()
            with path.open('rb') as stream:
                for data in iter(lambda: stream.read(1024 * 1024), b''):
                    h.update(data)
            content = b'F' + h.digest()
        else:
            continue
        digest.update(os.fsencode(path.relative_to(folder)) + b'\0' + content + b'\0')
    return digest.hexdigest()


def llvm_prefix(root, run):
    if os.environ.get('KK_LLVM_CONFIG'):
        config = Path(os.environ['KK_LLVM_CONFIG']).resolve(strict=True)
        if config.name != 'llvm-config' or command(config, '--version') != '22.1.8':
            raise ValueError('KK_LLVM_CONFIG 应指向 LLVM 22.1.8 的 llvm-config')
        if command(config, '--has-rtti') != 'YES':
            raise ValueError('Mesa 需要启用 RTTI 的 LLVM 22.1.8，请取消 KK_LLVM_CONFIG 以使用自动构建。')
        return Path(command(config, '--prefix'))
    # A changed Metal patch should rebuild Mesa without also rebuilding Clang.
    version = command('xcodebuild', '-version').encode()
    files = json.loads(LOCK.read_bytes())['files']
    deps = ''.join(files[name]['sha256'] for name in ('llvm', 'cmake', 'ninja', 'python'))
    stamp = hashlib.sha256(version + deps.encode() + RECIPE.read_bytes())
    target = root / ('llvm-' + stamp.hexdigest())
    if not target.exists() and not target.is_symlink():
        print('首次编译 LLVM / Clang 22.1.8，可能需要较长时间', flush=True)
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            output = Path(tmp) / 'host'
            output.mkdir()
            run('llvm', output / 'prefix')
            (output / 'SHA256').write_text(tree_digest(output / 'prefix'))
            publish(output, target)
    prefix = target / 'prefix'
    if (target.is_symlink() or prefix.is_symlink() or not prefix.is_dir()
            or (target / 'SHA256').read_text() != tree_digest(prefix)):
        raise ValueError('LLVM 本机缓存校验失败，请检查缓存或改用空目录')
    return prefix


def build(native, inputs, folder):
    with tempfile.TemporaryDirectory(prefix='ideck-kk-') as tmp:
        tools = Path(tmp).resolve()
        # Keep shell globs confined to the verified inputs, even in a shared cache.
        pins = tools / 'pins'
        pins.mkdir()
        for path in input_paths(inputs).values():
            (pins / path.name).symlink_to(path)
        log = tools / 'build.log'

        def run(step, prefix):
            with log.open('wb') as stream:
                job = subprocess.run(['bash', RECIPE, step, pins, tools, native, prefix],
                                     cwd=tools, stdout=stream, stderr=subprocess.STDOUT)
            if job.returncode:
                with log.open('rb') as stream:
                    stream.seek(max(0, log.stat().st_size - 10000))
                    raise ValueError(f'KosmicKrisp {step} 编译失败\n' + stream.read().decode(errors='replace'))

        print('准备 KosmicKrisp 构建工具', flush=True)
        run('tools', tools)
        source = prepare_mesa(native, inputs, tools)
        prepare_khronos(inputs, tools)
        llvm = llvm_prefix(inputs.parent, run)
        print('编译 KosmicKrisp 和 Metal 重试库', flush=True)
        run('driver', llvm)
        product = native / 'app/Madeira'
        if (source / 'docs/license.rst').read_bytes() != (product / LICENSE).read_bytes():
            raise ValueError('KosmicKrisp Mesa 许可文件不匹配')
        for name in FILES:
            dest = folder / name
            dest.parent.mkdir(exist_ok=True)
            shutil.copyfile(product / name, dest)
            if dest.suffix == '.dylib':
                dest.chmod(0o755)
                data = dest.read_bytes()
                if any(os.fsencode(str(path)) in data
                       for path in (Path.home(), native.parent, tools)):
                    raise ValueError('KosmicKrisp 含有本机构建路径')
                command('codesign', '-f', '-s', '-', '--timestamp=none', dest)


def verify_driver(folder, template):
    if (folder / VERSION).read_text() != RELEASE:
        raise ValueError('KosmicKrisp 版本与当前补丁集不匹配')
    if (folder / LICENSE).read_bytes() != (template / LICENSE).read_bytes():
        raise ValueError('KosmicKrisp Mesa 许可文件与基线不匹配')
    for name in (SHIM, DRIVER):
        binary = folder / name
        info = {line.strip() for line in command('xcrun', 'vtool', '-show-build', binary).splitlines()}
        exports = set(command('nm', '-gjU', binary).splitlines())
        expected = set(command('nm', '-gjU', template / name).splitlines())
        install_id = '@rpath/' + binary.name
        if (command('xcrun', 'lipo', '-archs', binary) != 'arm64'
                or 'platform IOS' not in info
                or 'minos 26.0' not in info
                or command('otool', '-D', binary).splitlines()[-1] != install_id
                or not expected or not exports.issuperset(expected)):
            raise ValueError('KosmicKrisp 二进制接口不兼容 ' + name)
        command('codesign', '--verify', '--strict', binary)
    real = (folder / DRIVER).read_bytes()
    if ('@rpath/' + Path(DRIVER).name not in command('otool', '-L', folder / SHIM)
            or b'kk-retry: shim in front of KosmicKrisp' not in (folder / SHIM).read_bytes()
            or not all(marker in real for marker in
                       (b'KKIDECK-M263-A1', b'MADEIRA_KK_PC_SENTINEL_BYTES',
                        b'MADEIRA_KK_ARCHIVE_CHUNK', b'MADEIRA_KK_LIB_CACHE'))):
        raise ValueError('KosmicKrisp 驱动缺少补丁或重试入口')


def digests(folder):
    return {name: hashlib.sha256((folder / name).read_bytes()).hexdigest() for name in FILES}


def check_cache(folder):
    receipt = folder / 'SHA256.json'
    if (folder.is_symlink() or receipt.is_symlink() or not receipt.is_file()
            or any((folder / name).is_symlink() or not (folder / name).is_file() for name in FILES)
            or json.loads(receipt.read_bytes()) != {'key': folder.name, 'files': digests(folder)}):
        raise ValueError('KosmicKrisp 本机缓存校验失败，请检查缓存或改用空目录')


def stage(app, root, *, native=None):
    sdk = command('xcrun', '--sdk', 'iphoneos', '--show-sdk-build-version')
    folder = root / key(sdk + command('xcodebuild', '-version'))
    if not folder.exists() and not folder.is_symlink():
        if native is None:
            resolve(root.parent, offline=False)
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            output = Path(tmp) / folder.name
            output.mkdir()
            if native is None:
                native = stock_recipes(root.parent, Path(tmp), offline=False)
            build(native, root / 'inputs', output)
            verify_driver(output, app)
            receipt = {'key': folder.name, 'files': digests(output)}
            (output / 'SHA256.json').write_text(json.dumps(receipt, sort_keys=True) + '\n')
            publish(output, folder)
    check_cache(folder)
    verify_driver(folder, app)
    expected = digests(folder)
    for name in FILES:
        shutil.copyfile(folder / name, app / name)
    if digests(app) != expected:
        raise ValueError('KosmicKrisp 暂存文件不匹配')
    print('已验证并替换 KosmicKrisp', RELEASE.strip(), flush=True)
    return expected
