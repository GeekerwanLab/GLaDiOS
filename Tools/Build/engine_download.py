"""Bounded retries for public release downloads on unstable connections."""
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Event

API_BASE = 'https://api.github.com/repos/GeekerwanLab/GLaDiOS/releases/'
CHUNK = 512 * 1024
WORKERS = 5


class Interrupted(ValueError):
    """Network failure, as distinct from an invalid asset."""


def _request(url, env, span=None, *, stop=None):
    # Public HTTPS Range/metadata fetch with no gh CLI requirement.
    cmd = ['curl', '-q', '--silent', '--fail', '--location', '--http1.1',
           '--proto', '=https', '--proto-redir', '=https', '--connect-timeout', '20',
           '-H', 'User-Agent: GLaDiOS-Build']
    if span is not None:
        cmd += ['-H', 'Accept: application/octet-stream', '-H', 'Range: bytes=%d-%d' % span]
    else:
        cmd += ['-H', 'Accept: application/vnd.github+json']
    cmd.append(url)
    if stop is None:
        stop = Event()
    for attempt in range(3):
        if attempt:
            stop.wait(2 ** attempt)
        if stop.is_set():
            break
        try:
            result = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                    stderr=subprocess.DEVNULL, env=env, timeout=60)
        except subprocess.TimeoutExpired:
            continue
        except OSError:
            break
        if result.returncode == 0:
            if span is None or len(result.stdout) == span[1] - span[0] + 1:
                return result.stdout
    raise Interrupted('无法读取 Release 或下载区段。')


def _write_ranges(read, size, staged):
    digest = hashlib.sha256()
    offsets = range(0, size, CHUNK)
    ready = {}
    stop = Event()
    pool = ThreadPoolExecutor(max_workers=WORKERS)
    try:
        pending = {pool.submit(read, offset, stop): offset for offset in offsets[:WORKERS]}
        for first in offsets:
            # Check all completed requests for errors before refilling the window.
            while first not in ready or any(f.done() for f in pending):
                for future in wait(pending, return_when=FIRST_COMPLETED).done:
                    offset = pending.pop(future)
                    ready[offset] = future.result()
            block = ready.pop(first)
            # Refill only as the writer takes a block, overlapping its hash and I/O.
            following = first + WORKERS * CHUNK
            if following < size:
                pending[pool.submit(read, following, stop)] = following
            digest.update(block)
            staged.write(block)
    finally:
        # Wake retries before returning. An in-flight curl may still finish but
        # must not start another attempt alongside the caller's fallback.
        stop.set()
        pool.shutdown(wait=False, cancel_futures=True)
    return digest.hexdigest()


def download(tag: str, dest: Path, size: int, sha256: str, env: dict):
    release = json.loads(_request(API_BASE + 'tags/' + tag, env))
    if (not isinstance(release, dict) or release.get('tag_name') != tag
            or release.get('draft') is not False or release.get('prerelease') is not True
            or not isinstance(release.get('assets'), list)):
        raise ValueError('预编译引擎依赖发布状态不符。')
    matches = [a for a in release['assets'] if isinstance(a, dict) and a.get('name') == dest.name]
    if len(matches) != 1:
        raise ValueError('预编译引擎附件缺失或重复。')
    asset = matches[0]
    if (type(asset.get('id')) is not int or asset['id'] <= 0
            or asset.get('state') != 'uploaded'
            or asset.get('size') != size
            or (asset.get('digest') is not None and asset.get('digest') != 'sha256:' + sha256)):
        raise ValueError('预编译引擎附件与锁文件不符。')
    endpoint = asset.get('browser_download_url') or (API_BASE + 'assets/' + str(asset['id']))

    # dest is the caller's private curl output, which can survive a timeout.
    if not dest.is_symlink() and dest.is_file() and dest.stat().st_size == size:
        digest = hashlib.sha256()
        with dest.open('rb') as existing:
            for block in iter(lambda: existing.read(CHUNK), b''):
                digest.update(block)
        if digest.hexdigest() == sha256:
            return

    def read(first, stop):
        last = min(first + CHUNK, size) - 1
        block = _request(endpoint, env, (first, last), stop=stop)
        if len(block) != last - first + 1:
            raise ValueError('下载区段不完整。')
        return block

    staged = tempfile.NamedTemporaryFile(dir=dest.parent, delete=False)
    try:
        with staged:
            actual = _write_ranges(read, size, staged)
        if actual != sha256:
            raise ValueError('预编译引擎分段下载的 SHA-256 不符。')
        os.replace(staged.name, dest)
    finally:
        Path(staged.name).unlink(missing_ok=True)
