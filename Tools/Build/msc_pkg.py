"""Pure-stdlib extractor for Apple's Metal Shader Converter installer .pkg (macOS & Windows)."""
from __future__ import annotations

from collections.abc import Iterator
import gzip
import io
import lzma
import os
from pathlib import Path
import struct
import xml.etree.ElementTree as ET
import zlib

TARGET_SUFFIX = "usr/local/lib_iOS/libmetalirconverter.dylib"
MACH_O_ARM64 = (0xFEEDFACF, 0x0100000C)
_BLOCK_SIZE = 1 << 20


class _FileSlice(io.RawIOBase):
    """Keep decoder read-ahead inside one XAR entry or pbzx chunk."""

    def __init__(self, source: io.BufferedReader, length: int):
        self.source = source
        self.remaining = length

    def readable(self) -> bool:
        return True

    def readinto(self, buf) -> int:
        size = min(len(buf), self.remaining)
        n = self.source.readinto(memoryview(buf)[:size])
        if n != size:
            raise ValueError("安装包 Payload 截断。")
        self.remaining -= n
        return n


def _iter_pbzx_stream(payload: io.BufferedReader, length: int) -> Iterator[bytes]:
    """Yield bounded blocks, including for large stored or XZ-compressed chunks."""
    payload.read(12)  # 4-byte magic + 8-byte flags
    remaining = length - 12
    while remaining >= 16:
        uncomp_len, comp_len = struct.unpack(">QQ", payload.read(16))
        remaining -= 16
        if comp_len > remaining:
            raise ValueError("Truncated pbzx chunk")
        remaining -= comp_len
        with io.BufferedReader(_FileSlice(payload, comp_len)) as chunk:
            if comp_len == uncomp_len:
                yield from iter(lambda: chunk.read(_BLOCK_SIZE), b"")
                continue
            if not chunk.peek(6).startswith(b"\xfd7zXZ\x00"):
                raise ValueError("Unsupported pbzx chunk compression")
            try:
                with lzma.LZMAFile(chunk) as xz:
                    yield from iter(lambda: xz.read(_BLOCK_SIZE), b"")
            except EOFError as exc:
                # Keep the exception raised by lzma.decompress on incomplete XZ.
                raise lzma.LZMAError(
                    "Compressed data ended before the end-of-stream marker was reached"
                ) from exc
            # LZMAFile may leave trailing padding in the chunk.
            while chunk.read(_BLOCK_SIZE):
                pass


class _BlockReader(io.RawIOBase):
    """Present successive pbzx blocks as a single stream to BufferedReader."""

    def __init__(self, blocks: Iterator[bytes]):
        self.blocks = blocks
        self.pending = memoryview(b"")

    def readable(self) -> bool:
        return True

    def readinto(self, buf) -> int:
        if not self.pending:
            self.pending = memoryview(next(self.blocks, b""))
        n = min(len(buf), len(self.pending))
        buf[:n] = self.pending[:n]
        self.pending = self.pending[n:]
        return n


def _read_cpio_field(stream: io.BufferedIOBase, size: int) -> bytes:
    """Avoid preallocating a declared name or dylib size before the data exists."""
    if 0 <= size <= _BLOCK_SIZE:
        return stream.read(size)
    result = io.BytesIO()
    while size > 0:
        block = stream.read(min(size, _BLOCK_SIZE))
        if not block:
            break
        result.write(block)
        size -= len(block)
    return result.getvalue()


def _extract_from_cpio(stream: io.BufferedIOBase) -> bytes:
    """Scan an odc (070707) or newc/crc (070701/070702) CPIO stream for the iOS dylib."""
    while True:
        magic = stream.read(6)
        if not magic:
            break
        if magic == b"070707":
            rest = stream.read(70)
            if len(rest) != 70:
                raise ValueError("Truncated odc CPIO header")
            namesize = int(rest[53:59], 8)
            filesize = int(rest[59:70], 8)
            name_pad = data_pad = 0
        elif magic in (b"070701", b"070702"):
            rest = stream.read(104)
            if len(rest) != 104:
                raise ValueError("Truncated newc CPIO header")
            filesize = int(rest[48:56], 16)
            namesize = int(rest[88:96], 16)
            name_pad = (4 - ((110 + namesize) % 4)) % 4
            data_pad = (4 - (filesize % 4)) % 4
        else:
            raise ValueError(f"Unsupported CPIO format: {magic!r}")

        name_raw = _read_cpio_field(stream, namesize)
        if name_pad:
            stream.read(name_pad)
        name = name_raw.rstrip(b"\x00").decode("utf-8", errors="replace")
        if name == "TRAILER!!!":
            break
        if name.lstrip("./") == TARGET_SUFFIX:
            data = _read_cpio_field(stream, filesize)
            if len(data) != filesize:
                raise ValueError("Truncated dylib payload in CPIO")
            return data
        remaining = filesize + data_pad
        while remaining > 0:
            skipped = stream.read(min(remaining, _BLOCK_SIZE))
            if not skipped:
                raise ValueError("Unexpected EOF skipping CPIO entry")
            remaining -= len(skipped)
    raise ValueError("未在安装包中找到 " + TARGET_SUFFIX)


def _find_payload_entry(toc: ET.Element) -> tuple[int, int]:
    """Locate MetalShaderConverter.pkg/Payload (or any Payload) in XAR TOC XML."""
    candidates = []

    def walk(elem: ET.Element, prefix: str = "") -> None:
        for child in elem.findall("file"):
            name = child.findtext("name", "")
            path = f"{prefix}/{name}" if prefix else name
            if name == "Payload":
                data = child.find("data")
                if data is not None:
                    off = int(data.findtext("offset", "-1"))
                    length = int(data.findtext("length", "-1"))
                    if off >= 0 and length > 0:
                        candidates.append((path, off, length))
            walk(child, path)

    walk(toc)
    if not candidates:
        raise ValueError("安装包中缺少 Payload。")
    for path, off, length in candidates:
        if "MetalShaderConverter" in path:
            return off, length
    return candidates[0][1], candidates[0][2]


def validate_ios_dylib(data: bytes) -> None:
    """Confirm the extracted binary is an arm64 iOS Mach-O dylib."""
    if len(data) < 4096 or struct.unpack_from("<II", data, 0) != MACH_O_ARM64:
        raise ValueError("libmetalirconverter.dylib 不是有效的 ARM64 Mach-O 文件。")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    pos = 32
    found_ios = False
    for _ in range(ncmds):
        if pos + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, pos)
        if cmdsize < 8 or pos + cmdsize > len(data):
            break
        if cmd == 0x32 and cmdsize >= 24:  # LC_BUILD_VERSION
            platform = struct.unpack_from("<I", data, pos + 8)[0]
            if platform == 2:  # PLATFORM_IOS
                found_ios = True
                break
        pos += cmdsize
    if not found_ios:
        raise ValueError("libmetalirconverter.dylib 不是 iOS 平台构建（缺少 PLATFORM_IOS）。")


def extract_from_pkg(pkg_path: Path) -> bytes:
    """Extract usr/local/lib_iOS/libmetalirconverter.dylib from an Apple .pkg."""
    if pkg_path.is_symlink() or not pkg_path.is_file():
        raise ValueError(f"无效的 Metal Shader Converter 安装包：{pkg_path}")
    with pkg_path.open("rb") as f:
        hdr = f.read(28)
        if len(hdr) != 28:
            raise ValueError("安装包文件不完整。")
        magic, hdr_size, _ver, toc_comp_len, _toc_uncomp_len, _cksum = struct.unpack(">4sHHQQI", hdr)
        if magic != b"xar!" or hdr_size < 28 or toc_comp_len <= 0 or toc_comp_len > 16 << 20:
            raise ValueError("不是有效的 Apple .pkg (XAR) 安装包。")
        f.seek(hdr_size)
        toc_xml = zlib.decompress(f.read(toc_comp_len))
        root = ET.fromstring(toc_xml)
        toc = root.find("toc")
        if toc is None:
            raise ValueError("安装包目录结构异常。")
        off, length = _find_payload_entry(toc)
        heap_offset = hdr_size + toc_comp_len
        if heap_offset + off + length > os.fstat(f.fileno()).st_size:
            raise ValueError("安装包 Payload 截断。")
        f.seek(heap_offset + off)
        with io.BufferedReader(_FileSlice(f, length), buffer_size=128 << 10) as payload:
            prefix = payload.peek(4)[:4]
            if prefix.startswith(b"\x1f\x8b"):
                with gzip.GzipFile(fileobj=payload) as gz:
                    data = _extract_from_cpio(gz)
            elif prefix.startswith(b"pbzx"):
                blocks = _iter_pbzx_stream(payload, length)
                try:
                    with io.BufferedReader(_BlockReader(blocks)) as cpio:
                        data = _extract_from_cpio(cpio)
                finally:
                    # The old decoder checked every pbzx chunk, even after the target.
                    for _ in blocks:
                        pass
            else:
                raise ValueError("不支持的 Payload 压缩格式。")
    validate_ios_dylib(data)
    return data


def resolve_source(override: Path | None = None) -> Path | None:
    """Locate Apple's Metal Shader Converter .pkg (or direct iOS .dylib)."""
    if override is not None:
        return override.expanduser().resolve()
    env_path = os.environ.get("MADEIRA_MSC_PACKAGE", "").strip()
    if env_path:
        p = Path(env_path).expanduser().resolve()
        if p.is_file() and not p.is_symlink():
            return p
    downloads = Path.home() / "Downloads"
    if downloads.is_dir():
        matches = sorted(
            (p for p in downloads.glob("Metal*Shader*Converter*.pkg") if p.is_file() and not p.is_symlink()),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )
        if matches:
            return matches[0]
    return None


def stage_dylib(source: Path, dest: Path) -> bytes:
    """Extract (from .pkg) or copy (from .dylib) a verified iOS libmetalirconverter.dylib."""
    if source.is_symlink() or not source.is_file():
        raise ValueError(f"找不到 Metal Shader Converter 文件：{source}")
    if source.suffix.lower() == ".dylib":
        data = source.read_bytes()
        validate_ios_dylib(data)
    else:
        data = extract_from_pkg(source)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(".dylib.tmp")
    tmp.write_bytes(data)
    tmp.chmod(0o755)
    tmp.replace(dest)
    return data
