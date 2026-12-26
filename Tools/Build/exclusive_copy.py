# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exclusive fallback for local files on volumes without hard links."""
from contextlib import suppress
import os
from pathlib import Path
import shutil


def copy_exclusive(src, dst: Path, *, mode: int, chunk_size: int = 0) -> None:
    """Copy without clobbering an existing file. The target is visible while copying."""
    def create(path, flags):
        return os.open(path, flags, mode)

    created = None
    try:
        with open(src, "rb") as reader, open(dst, "xb", opener=create) as writer:
            created = os.fstat(writer.fileno())
            shutil.copyfileobj(reader, writer, chunk_size)
    except BaseException:
        # A close failure also needs cleanup. Leave any replacement in place.
        with suppress(OSError):
            if created is not None and os.path.samestat(created, dst.lstat()):
                dst.unlink()
        raise
