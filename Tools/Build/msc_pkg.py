"""Pure-stdlib extractor for Apple's Metal Shader Converter installer .pkg (macOS & Windows)."""
from __future__ import annotations

import gzip
import io
import lzma
import os
from pathlib import Path
import shutil
import struct
import xml.etree.ElementTree as ET
import zlib

TARGET_SUFFIX = "usr/local/lib_iOS/libmetalirconverter.dylib"
MACH_O_ARM64 = (0xFEEDFACF, 0x0100000C)


def _iter_pbzx_stream(raw: bytes):
    """Yield decompressed chunks from an Apple pbzx payload."""
    if not raw.startswith(b"pbzx"):
        raise ValueError("Invalid pbzx header")
    pos = 12  # 4-byte magic + 8-byte flags
    while pos + 16 <= len(raw):
        uncomp_len, comp_len = struct.unpack_from(">QQ", raw, pos)
        pos += 16
        if pos + comp_len > len(raw):
            raise ValueError("Truncated pbzx chunk")
        chunk = raw[pos : pos + comp_len]
        pos += comp_len
        if comp_len == uncomp_len:
            yield chunk
        elif chunk.startswith(b"\xfd7zXZ\x00"):
            yield lzma.decompress(chunk)
        else:
            raise ValueError("Unsupported pbzx chunk compression")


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
            name = stream.read(namesize).rstrip(b"\x00").decode("utf-8", errors="replace")
            if name == "TRAILER!!!":
                break
            norm = name.lstrip("./")
            if norm == TARGET_SUFFIX:
                data = stream.read(filesize)
                if len(data) != filesize:
                    raise ValueError("Truncated dylib payload in CPIO")
                return data
            remaining = filesize
            while remaining > 0:
                skipped = stream.read(min(remaining, 1 << 20))
                if not skipped:
                    raise ValueError("Unexpected EOF skipping CPIO entry")
                remaining -= len(skipped)
        elif magic in (b"070701", b"070702"):
            rest = stream.read(104)
            if len(rest) != 104:
                raise ValueError("Truncated newc CPIO header")
            filesize = int(rest[48:56], 16)
            namesize = int(rest[88:96], 16)
            name_raw = stream.read(namesize)
            pad = (4 - ((110 + namesize) % 4)) % 4
            if pad:
                stream.read(pad)
            name = name_raw.rstrip(b"\x00").decode("utf-8", errors="replace")
            if name == "TRAILER!!!":
                break
            norm = name.lstrip("./")
            if norm == TARGET_SUFFIX:
                data = stream.read(filesize)
                if len(data) != filesize:
                    raise ValueError("Truncated dylib payload in CPIO")
                return data
            data_pad = (4 - (filesize % 4)) % 4
            remaining = filesize + data_pad
            while remaining > 0:
                skipped = stream.read(min(remaining, 1 << 20))
                if not skipped:
                    raise ValueError("Unexpected EOF skipping CPIO entry")
                remaining -= len(skipped)
        else:
            raise ValueError(f"Unsupported CPIO format: {magic!r}")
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
        f.seek(heap_offset + off)
        payload = f.read(length)
        if len(payload) != length:
            raise ValueError("安装包 Payload 截断。")

    if payload.startswith(b"\x1f\x8b"):
        with gzip.GzipFile(fileobj=io.BytesIO(payload)) as gz:
            data = _extract_from_cpio(gz)
    elif payload.startswith(b"pbzx"):
        cpio_buf = io.BytesIO(b"".join(_iter_pbzx_stream(payload)))
        data = _extract_from_cpio(cpio_buf)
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
