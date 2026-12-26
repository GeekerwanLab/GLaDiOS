"""Build one deterministic snapshot of the approved device link and graphics inputs."""
import hashlib
import os
from pathlib import Path
import struct
import tempfile
import zipfile

from build_lock import Lock
from engine_files import GRAPHICS
from pack_engine import pack, sanitize, write_entry


def sha256_digest(stream) -> bytes:
    """Read through EOF so zipfile checks the CRC of each requested member."""
    digest = hashlib.sha256()
    buffer = memoryview(bytearray(256 * 1024))
    # Let ZipExtFile return short blocks instead of joining them to fill the buffer.
    while count := stream.readinto1(buffer):
        digest.update(buffer[:count])
    return digest.digest()


def file_sha256(path: Path) -> str:
    with path.open('rb') as stream:
        return sha256_digest(stream).hex()


def graphics_binary(path, workspace):
    if (path.resolve() != path or not path.is_file() or path.stat().st_nlink != 1
            or not 512 <= path.stat().st_size <= 16 * 1024 * 1024):
        raise ValueError('Expected a regular release DLL: ' + path.name)
    data = path.read_bytes()
    pe = int.from_bytes(data[60:64], 'little')
    if (not data.startswith(b'MZ') or pe < 64 or pe + 24 > len(data)
            or data[pe:pe+4] != b'PE\0\0' or struct.unpack_from('<H', data, pe+4)[0] != 0x8664
            or not struct.unpack_from('<H', data, pe+22)[0] & 0x2000):
        raise ValueError('Unexpected PE library: ' + path.name)
    required = (b'MadeiraD3D12MetalFXV1',)
    if path.name == 'madeira_d3d12.dll':
        required += (b'madeira_d3d12 bc1 converter ea968d228a68b060\0',)
    else:
        required += (b'NVSDK_NGX_D3D12_EvaluateFeature',)
    if any(x not in data for x in required) or b'[fx-ngx]' in data:
        raise ValueError('Expected release-mode, iv-compatible graphics DLLs')
    # LLVM-MinGW ships its public CI runner source prefix in CRT debug records.
    # Allow only that exact prefix while scanning. Do not modify PE bytes.
    checked = data.replace(b'/Us' b'ers/runner/work/llvm-mingw/', b'/crt-source/')
    if sanitize(checked, workspace) != checked:
        raise ValueError('Recompile graphics without paths to the local workspace')
    return data


def snapshot(native, graphics, workspace, cache, runtime):
    """Keep only the immutable, hash-named result. The cache is outside the worktree."""
    if not graphics.is_relative_to(workspace) or graphics.resolve() != graphics:
        raise ValueError('Use a real graphics directory under the build workspace')
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        archive = Path(tmp) / 'inputs.zip'
        pack(native, archive, workspace, strip_virtual=True)
        with zipfile.ZipFile(archive, 'a') as z:
            for name in GRAPHICS:
                write_entry(z, name, graphics_binary(graphics / Path(name).name, workspace))
        digest = file_sha256(archive)
        lock = Lock(runtime, digest, archive.stat().st_size)
        target = cache / lock.filename
        try:
            os.link(archive, target)
        except FileExistsError:
            if (target.is_symlink() or not target.is_file() or target.stat().st_size != lock.size
                    or file_sha256(target) != digest):
                raise ValueError('Incorrect data already in publisher cache')
        return lock
