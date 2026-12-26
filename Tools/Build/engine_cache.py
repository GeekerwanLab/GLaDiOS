"""Install the private iOS arm64 link inputs for the BCD 0.1.1023 GLaDiOS overlay.

The archive contains vetted static libraries, FEX headers and two graphics DLLs.
Paths are relative to a restored tree. No built app, converter, profiles or SDK.
The publisher follows universal.trim_our_build's equal-length workspace prefix normalization
on the prebuilt inputs. ZIP entries use FILES order, epoch 1980-01-01, Unix mode
0100600 and DEFLATE level 6. Keep the cache outside Git and public release assets.
"""
from contextlib import ExitStack, suppress
import hashlib
import io
import os
import shutil
import stat
from pathlib import Path
import zipfile

if __package__:
    from .build_lock import read_lock, runtime_key
    from .engine_files import FILES as BASE_FILES, GRAPHICS
else:
    from build_lock import read_lock, runtime_key
    from engine_files import FILES as BASE_FILES, GRAPHICS

LOCK = read_lock()
RUNTIME_KEY = LOCK.runtime
FILENAME = LOCK.filename
SHA256 = LOCK.sha256
SIZE = LOCK.size
FILES = BASE_FILES + GRAPHICS


def install(archive: Path, native: Path) -> None:
    """Verify the entire cache before writing. Never replace source files or links."""
    native = Path(native)
    if native.is_symlink() or not native.is_dir():
        raise ValueError("Expected an existing, non-symlink source tree")
    native = native.resolve()
    with Path(archive).open("rb") as stream:
        data = stream.read(SIZE + 1)
    if len(data) != SIZE or hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError(f"SHA-256 mismatch for {FILENAME}")
    with ExitStack() as rollback:
        _extract(data, native, rollback)
        rollback.pop_all()


def _remove_created(dest: Path, original: os.stat_result) -> None:
    # A missing or replaced path is no longer ours. Keep the installation error.
    with suppress(OSError):
        if os.path.samestat(dest.lstat(), original):
            dest.unlink()


def _extract(data: bytes, native: Path, rollback: ExitStack) -> None:
    with zipfile.ZipFile(io.BytesIO(data)) as package:
        if tuple(entry.orig_filename for entry in package.infolist()) != FILES:
            raise ValueError("Unexpected engine cache entries")
        for entry in package.infolist():
            if not stat.S_ISREG(entry.external_attr >> 16):
                raise ValueError(f"Expected a regular file: {entry.filename}")
            dest = native / entry.filename
            for parent in reversed(dest.relative_to(native).parents):
                directory = native / parent
                if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
                    raise ValueError(f"Unsafe engine directory: {parent}")
            if dest.exists() or dest.is_symlink():
                raise ValueError(f"Unsafe or occupied engine path: {entry.filename}")
        # Keep the fixed set of outputs open so inode numbers cannot be reused
        # if another writer replaces an earlier file during extraction.
        outputs = ExitStack()
        try:
            for name in FILES:
                dest = native / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                with package.open(name) as src:
                    dst = outputs.enter_context(dest.open("xb"))
                    rollback.callback(_remove_created, dest, os.fstat(dst.fileno()))
                    shutil.copyfileobj(src, dst)
                    dst.flush()
        except BaseException:
            # Closing a partially flushed buffer can fail again.
            with suppress(OSError):
                outputs.close()
            raise
        outputs.close()
