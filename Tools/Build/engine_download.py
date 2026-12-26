"""Bounded retries for public release downloads on unstable connections."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

API_BASE = 'https://api.github.com/repos/GeekerwanLab/GLaDiOS/releases/'
CHUNK = 512 * 1024


class Interrupted(ValueError):
    """Network failure, as distinct from an invalid asset."""


def _request(url, env, span=None):
    # Public HTTPS Range/metadata fetch with no gh CLI requirement.
    cmd = ['curl', '-q', '--silent', '--fail', '--location', '--http1.1',
           '--proto', '=https', '--proto-redir', '=https', '--connect-timeout', '20',
           '-H', 'User-Agent: GLaDiOS-Build']
    if span is not None:
        cmd += ['-H', 'Accept: application/octet-stream', '-H', 'Range: bytes=%d-%d' % span]
    else:
        cmd += ['-H', 'Accept: application/vnd.github+json']
    cmd.append(url)
    for attempt in range(3):
        if attempt:
            time.sleep(2 ** attempt)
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

    def read(first):
        last = min(first + CHUNK, size) - 1
        block = _request(endpoint, env, (first, last))
        if len(block) != last - first + 1:
            raise ValueError('下载区段不完整。')
        return block

    with tempfile.NamedTemporaryFile(dir=dest.parent) as staged:
        digest = hashlib.sha256()
        pool = ThreadPoolExecutor(max_workers=5)
        try:
            for block in pool.map(read, range(0, size, CHUNK)):
                digest.update(block)
                staged.write(block)
        finally:
            pool.shutdown(wait=True, cancel_futures=True)
        if digest.hexdigest() != sha256:
            raise ValueError('预编译引擎分段下载的 SHA-256 不符。')
        staged.flush()
        try:
            os.link(staged.name, dest)
        except OSError:
            shutil.copyfile(staged.name, dest)
