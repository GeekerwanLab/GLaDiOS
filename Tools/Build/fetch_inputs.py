"""Resolve pinned GLaDiOS 1023 inputs without replacing cached files."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import time


CACHE = Path.home() / "Library/Caches/GeekerwanLab/iDeck/1023"
SOURCE = "BCD-source.tar.xz"
SOURCE_SHA256 = "7a91b603eff7871b8a7489ad6649c9c83a8e58c719de99939de9607263fb1f4b"
IPA = "iDeck-1023-iv.ipa"
IPA_SHA256 = "faff7de21f481a1585c87d19d701d94d7a76250172c8c70efa7cd91615d561af"
RELEASES_BASE = "https://github.com/GeekerwanLab/GLaDiOS/releases/download/"
PUBLIC = RELEASES_BASE + "v0.1.1023-iv/"
if __package__:
    from . import engine_download
    from .build_lock import read_lock
    from .exclusive_copy import copy_exclusive
else:
    import engine_download
    from build_lock import read_lock
    from exclusive_copy import copy_exclusive

ENGINE_TAG = read_lock().tag

MINGW_DIR = "llvm-mingw-20260421-ucrt-macos-universal"
MINGW = MINGW_DIR + ".tar.xz"
MINGW_SHA256 = "bd85a3975723815cef28dbbd2ca2cb0c926f6b348a12a0453f39f7af273cb3f7"
MINGW_URL = "https://github.com/mstorsjo/llvm-mingw/releases/download/20260421/" + MINGW
BISON_DIR = "bison-3.8.2"
BISON = BISON_DIR + ".tar.xz"
BISON_SHA256 = "9bba0214ccf7f1079c5d59210045227bcf619519840ebfa80cd3849cff5a5bf2"
BISON_URL = "https://ftp.gnu.org/gnu/bison/" + BISON


def _verify(path, expected):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"构建材料必须是普通文件：{path.name}")
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for part in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(part)
    if digest.hexdigest() != expected:
        raise ValueError(f"{path.name} 的 SHA-256 不符。请核实文件来源或换用空缓存目录。")


def _publish(src: Path, dst: Path) -> None:
    try:
        os.link(src, dst)
        return
    except FileExistsError:
        raise
    except OSError:
        pass

    # Match open("xb") permissions, subject to the current umask.
    copy_exclusive(src, dst, mode=0o666, chunk_size=1024 * 1024)


def _fetch(path, expected, engine=False, *, url=None, small_asset_retry=None):
    # Suppress tool diagnostics, which may contain temporary redirect URLs.
    env = dict(os.environ, GH_HOST="github.com", GH_PROMPT_DISABLED="1",
               GH_NO_UPDATE_NOTIFIER="1", GH_DEBUG="")
    with tempfile.TemporaryDirectory(dir=path.parent) as folder:
        partial = Path(folder) / path.name
        if engine:
            target_url = url or (RELEASES_BASE + ENGINE_TAG + "/" + path.name)
        else:
            target_url = url or {MINGW: MINGW_URL, BISON: BISON_URL}.get(path.name, PUBLIC + path.name)
        cmd = ["curl", "-q", "--silent", "--fail", "--location", "--http1.1",
               "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "20",
               "--speed-limit", "256", "--speed-time", "90", "--continue-at", "-",
               "--output", str(partial), target_url]
        for attempt in range(3):
            if attempt:
                time.sleep(2 ** attempt)
            if small_asset_retry is not None and attempt == 1:
                print("通过公开接口重试。 Retrying via the public GitHub Releases API.", flush=True)
                try:
                    partial.write_bytes(small_asset_retry())
                    break
                except engine_download.Interrupted:
                    partial.unlink(missing_ok=True)
                    continue
            if engine and attempt == 1:
                print("整包下载中断，正在分段获取预编译引擎依赖。", flush=True)
                try:
                    engine_download.download(ENGINE_TAG, partial, read_lock().size, expected, env)
                    break
                except engine_download.Interrupted:
                    partial.unlink(missing_ok=True)
                    continue
            timeout = 180 if engine and attempt == 0 else 3600
            print(f"下载 {path.name} ({attempt + 1}/3)", flush=True)
            try:
                result = subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                        timeout=30 if small_asset_retry is not None else timeout)
            except FileNotFoundError:
                raise ValueError(f"下载 {path.name} 需要安装 {cmd[0]}。") from None
            except subprocess.TimeoutExpired:
                continue
            if result.returncode == 0:
                break
            if result.returncode == 33:  # A server without byte-range support.
                partial.unlink(missing_ok=True)
        else:
            raise ValueError(f"{path.name} 下载失败。请检查 GitHub 网络连接。")
        _verify(partial, expected)
        partial.chmod(0o600)
        try:
            _publish(partial, path)  # Never replace another process's input.
        except FileExistsError:
            _verify(path, expected)


def resolve(cache: Path, offline: bool = False) -> tuple[Path, Path, Path, Path, Path]:
    """Return verified source, neutral IPA, prebuilt engine and Windows build tools."""
    if __package__:
        from .engine_cache import FILENAME, SHA256
    else:
        from engine_cache import FILENAME, SHA256

    cache = cache.absolute()
    inputs = ((cache / SOURCE, SOURCE_SHA256), (cache / IPA, IPA_SHA256),
              (cache / FILENAME, SHA256), (cache / MINGW, MINGW_SHA256),
              (cache / BISON, BISON_SHA256))
    missing = []
    for path, expected in inputs:
        if path.is_symlink() or path.exists():
            _verify(path, expected)
        else:
            missing.append((path, expected))
    if missing and offline:
        raise ValueError("离线缓存缺少 " + "、".join(path.name for path, _ in missing))
    if missing:
        cache.mkdir(parents=True, exist_ok=True, mode=0o700)
        for path, expected in missing:
            _fetch(path, expected, engine=path.name == FILENAME)
    return cache / SOURCE, cache / IPA, cache / FILENAME, cache / MINGW, cache / BISON
