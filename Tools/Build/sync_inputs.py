#!/usr/bin/env python3
"""Publisher-side Git hooks. No credentials or machine paths in the checkout."""
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from build_lock import FOLDERS, LOCK_PATH, Lock, fingerprint, frozen_inputs, runtime_key
from engine_files import GRAPHICS
from engine_snapshot import file_sha256, sha256_digest, snapshot
from private_assets import ensure

SCRIPTS = ('sync_inputs.py', 'build_lock.py', 'engine_files.py', 'engine_snapshot.py',
           'pack_engine.py', 'exclusive_copy.py', 'private_assets.py')
ORIGIN = re.compile(r'(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)GeekerwanLab/(?:GLaDiOS|iDeck)(?:\.git)?/?', re.I)
OWNER = '# iDeck private input publisher v1'
ZERO = '0' * 40


def git(*args):
    return subprocess.check_output(['git', *args])


def git_path(*args):
    return Path(os.fsdecode(git(*args)).rstrip('\n')).resolve()


def contains(tree, name):
    return bool(git('ls-tree', '-z', tree, '--', name))


def tree_inputs(tree):
    """Read the actual index/commit, never execute code from the tree being pushed."""
    paths = ['Runtime/' + folder for folder in FOLDERS]
    names = git('ls-tree', '-rz', '--name-only', tree, '--', *paths).decode().split('\0')
    files = ((n[len('Runtime/'):], git('show', tree + ':' + n)) for n in names if n)
    return frozen_inputs(git('show', tree + ':Runtime/changes.json'), files)


def tree_lock(tree):
    lock = Lock.parse(git('show', tree + ':' + LOCK_PATH))
    if lock.runtime != fingerprint(tree_inputs(tree)):
        raise ValueError('源码与预编译依赖记录不匹配。请在构建机重新生成依赖。')
    return lock


def changes_required(old, new):
    """Reject a stale archive even if the source fingerprint has been changed."""
    needed = []
    for path in old.keys() | new.keys():
        if old.get(path) == new.get(path):
            continue
        if path.startswith(('Base/patches/', 'wine/', 'FEX/')):
            raise ValueError('上游运行资源已变化，请先适配新的资源基线：' + path)
        if path.startswith(('madeira-d3d12/', 'build/madeira-d3d12/', 'Graphics/MetalFX/')):
            name = GRAPHICS[1 if path.endswith('ngx.c') else 0]
        elif path.startswith('dxmt/'):
            name = 'app/Madeira/libdxmt_combined.a'
        elif path.startswith(('build/ntdll-unix/', 'build/win32u-unix/', 'build/wineserver/')):
            name = 'app/Madeira/lib' + path.split('/')[1].replace('-', '_') + '.a'
        else:
            raise ValueError('未映射的引擎源码，请先确认其构建输出：' + path)
        needed.append(name)
    return set(needed)


def check_rebuild(old, new, cache, required):
    if not required:
        return
    if old.sha256 == new.sha256:
        raise ValueError('源码变化但引擎附件未更新。请先重编对应组件。')

    def entries(lock):
        path = cache / lock.filename
        if not path.is_file() or path.is_symlink() or file_sha256(path) != lock.sha256:
            raise ValueError('缺少可校验的旧依赖包，请重新安装发布钩子并准备原版本。')
        digests = {}
        with zipfile.ZipFile(path) as z:
            for name in required:
                with z.open(name) as member:
                    digests[name] = sha256_digest(member)
        return digests

    before, after = entries(old), entries(new)
    missing = [n for n in required if before[n] == after[n]]
    if missing:
        raise ValueError('对应依赖仍是旧版，请先重编：' + ', '.join(sorted(missing)))


def capture(config, cache, runtime):
    return snapshot(Path(config['native']), Path(config['graphics']),
                    Path(config['workspace']), cache, runtime)


def prepare(config, cache):
    tree = git('write-tree').decode().strip()
    if not contains(tree, LOCK_PATH):
        if contains('HEAD', LOCK_PATH):
            raise ValueError('不能删除构建依赖锁文件。')
        return
    current = git('show', tree + ':' + LOCK_PATH)
    path = Path(LOCK_PATH)
    if path.is_symlink() or path.resolve() != Path.cwd() / path or path.read_bytes() != current:
        raise ValueError('依赖锁文件有未暂存修改，已保留原文件。')
    inputs = tree_inputs(tree)
    runtime = fingerprint(inputs)
    if runtime_key(Path.cwd()) != runtime:
        raise ValueError('引擎源码有未暂存变化，请将相互依赖的改动放在同一提交。')
    new = capture(config, cache, runtime)
    if contains('HEAD', LOCK_PATH):
        previous = tree_lock('HEAD')
        if current not in (previous.encode(), new.encode()):
            raise ValueError('已有其他暂存的锁文件，不能自动覆盖。')
        check_rebuild(previous, new, cache, changes_required(tree_inputs('HEAD'), inputs))
    if current == new.encode():
        return
    if path.read_bytes() != current or git('show', ':' + LOCK_PATH) != current:
        raise ValueError('依赖锁文件已同时更新，请重试。')
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(new.encode())
    os.replace(tmp.name, path)
    git('add', '--', LOCK_PATH)
    print('已暂存私有构建依赖记录', new.sha256[:12])


def publish(lock, cache):
    local = cache / lock.filename
    ensure(lock.tag, lock.filename, lock.size, lock.sha256, local if local.is_file() else None)
    print('私有构建依赖已核验', lock.sha256[:12])


def pre_push(config, cache, remote, lines):
    if not ORIGIN.fullmatch(remote):
        return
    seen = set()
    for line in lines:
        _, tip, ref, old = line.split()
        if tip == ZERO or not ref.startswith('refs/heads/'):
            continue
        if not contains(tip, LOCK_PATH):
            if ref == 'refs/heads/main':
                raise ValueError('当前 main 缺少构建依赖锁文件。')
            continue
        lock = tree_lock(tip)
        if ref == 'refs/heads/main' and git('rev-parse', 'HEAD').decode().strip() == tip:
            if capture(config, cache, lock.runtime) != lock:
                raise ValueError('依赖在提交后又有变化。请再次提交后再推送。')
        limits = []
        if old != ZERO and subprocess.run(['git', 'cat-file', '-e', old + '^{commit}'],
                                          stderr=subprocess.DEVNULL).returncode == 0:
            limits = ['^' + old]
        revisions = git('rev-list', '--reverse', tip, *limits, '--', LOCK_PATH).decode().split()
        for revision in dict.fromkeys(revisions + [tip]):
            if not contains(revision, LOCK_PATH):
                continue
            item = lock if revision == tip else tree_lock(revision)
            if item not in seen:
                publish(item, cache)
                seen.add(item)


def install(state, args):
    """Install reviewed copies in this checkout's Git directory, never global hooks."""
    if not ORIGIN.fullmatch(git('remote', 'get-url', '--push', 'origin').decode().strip()):
        raise ValueError('仅支持 GeekerwanLab/GLaDiOS 的私有源仓库。')
    if git_path('rev-parse', '--git-common-dir') != git_path('rev-parse', '--git-dir'):
        raise ValueError('请在主工作树配置构建机。')
    hooks = git_path('rev-parse', '--git-path', 'hooks')
    if hooks != state.parent / 'hooks' or (state.parent / 'hooks').is_symlink():
        raise ValueError('检测到自定义 Git hooks，请保留原设置并单独接入。')
    gh = shutil.which('gh')
    if not gh:
        raise ValueError('请先安装并登录 GitHub CLI。')
    paths = [hooks / 'pre-commit', hooks / 'pre-push']
    for path in paths:
        if path.is_symlink() or path.exists() and OWNER not in path.read_text().splitlines()[:2]:
            raise ValueError('已存在其他 Git hook，未覆盖：' + path.name)
    workspace = args.workspace.resolve(strict=True)
    native = args.native or workspace / 'work/bcd/r18/native'
    graphics = args.graphics or workspace / 'work/bcd/r17/graphics/dh'
    config = dict(workspace=str(workspace), native=str(native.absolute()),
                  graphics=str(graphics.absolute()), gh=str(Path(gh).absolute().parent))
    state.mkdir(mode=0o700, exist_ok=True)
    active = tree_lock('HEAD')
    generated = capture(config, state / 'objects', active.runtime)
    if generated != active:
        # A deliberate switch of the trusted output directory must still be
        # compared against the last published snapshot at the next commit.
        old = state / 'objects' / active.filename
        if (not (args.native or args.graphics) or not (state / 'config.json').is_file()
                or not old.is_file() or old.is_symlink()
                or file_sha256(old) != active.sha256):
            raise ValueError('本地构建输入与 HEAD 不一致。请先恢复对应的正式版依赖。')
    for name in SCRIPTS:
        shutil.copyfile(HERE / name, state / name)
    (state / 'config.json').write_text(json.dumps(config, indent=2) + '\n')
    hooks.mkdir(mode=0o700, exist_ok=True)
    launcher = shlex.quote(str(state / 'sync_inputs.py'))
    for path in paths:
        path.write_text(f'#!/bin/sh\n{OWNER}\nexec /usr/bin/python3 -IB {launcher} {path.name} "$@"\n')
        path.chmod(0o700)
    print('本地依赖发布钩子已安装', hooks)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['install', 'prepare', 'pre-commit', 'pre-push', 'verify'])
    parser.add_argument('--workspace', type=Path, default=Path.cwd().parent)
    parser.add_argument('--native', type=Path)
    parser.add_argument('--graphics', type=Path)
    parser.add_argument('remote', nargs='?')
    parser.add_argument('url', nargs='?')
    args = parser.parse_args()
    os.chdir(git_path('rev-parse', '--show-toplevel'))
    state = git_path('rev-parse', '--git-common-dir') / 'ideck-sync'
    if state.is_symlink():
        raise ValueError('Unexpected publisher state symlink')
    if args.action == 'install':
        install(state, args)
        return
    if args.action == 'verify':
        lock = tree_lock('HEAD')
        ensure(lock.tag, lock.filename, lock.size, lock.sha256)
        print('仓库发布页中已存在与 HEAD 匹配的构建依赖。')
        return
    config = json.loads((state / 'config.json').read_text())
    os.environ['PATH'] = config['gh'] + os.pathsep + os.environ['PATH']
    if args.action == 'pre-push':
        pre_push(config, state / 'objects', args.url or '', sys.stdin)
    else:
        prepare(config, state / 'objects')


if __name__ == '__main__':
    os.umask(0o077)
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(str(error))
