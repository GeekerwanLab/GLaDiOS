"""Tests for pure-stdlib Metal Shader Converter .pkg extraction & deploy helpers."""
from contextlib import nullcontext
import gzip
import io
import lzma
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/Build"))
sys.path.insert(0, str(ROOT / "Tools/Deploy/gladios-deploy/scripts"))
import deploy
import msc_pkg


def _fake_macho(platform: int = 2) -> bytes:
    """Minimal valid Mach-O arm64 binary with LC_BUILD_VERSION."""
    # mach_header_64 (32 bytes): magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved
    hdr = struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0)
    # LC_BUILD_VERSION (24 bytes): cmd=0x32, cmdsize=24, platform, minos, sdk, ntools
    lc = struct.pack("<IIIIII", 0x32, 24, platform, 0x000D0000, 0x001B0000, 0)
    return hdr + lc + b"\x00" * 4096


def _odc_cpio(entries: list[tuple[str, bytes]]) -> bytes:
    out = bytearray()
    for name, body in [*entries, ("TRAILER!!!", b"")]:
        name_b = name.encode("utf-8") + b"\x00"
        hdr = (
            b"070707"
            + b"000000" + b"000000" + b"100755" + b"000000" + b"000000"
            + b"000001" + b"000000" + b"00000000000"
            + f"{len(name_b):06o}".encode()
            + f"{len(body):011o}".encode()
        )
        out.extend(hdr + name_b + body)
    return bytes(out)


def _newc_cpio(entries: list[tuple[str, bytes]], *, crc: bool = False) -> bytes:
    out = bytearray()
    for name, body in [*entries, ("TRAILER!!!", b"")]:
        name_b = name.encode("utf-8") + b"\x00"
        hdr = (
            (b"070702" if crc else b"070701")
            + b"00000001" + b"000081ED" + b"00000000" + b"00000000"
            + b"00000001" + b"00000000"
            + f"{len(body):08X}".encode()
            + b"00000000" + b"00000000" + b"00000000" + b"00000000"
            + f"{len(name_b):08X}".encode()
            + (f"{sum(body) & 0xFFFFFFFF:08X}".encode() if crc else b"00000000")
        )
        out.extend(hdr + name_b)
        pad = (4 - ((110 + len(name_b)) % 4)) % 4
        out.extend(b"\x00" * pad)
        out.extend(body)
        dpad = (4 - (len(body) % 4)) % 4
        out.extend(b"\x00" * dpad)
    return bytes(out)


def _pbzx(*chunks: tuple[bytes, bool]) -> bytes:
    out = bytearray(b"pbzx" + struct.pack(">Q", 1 << 24))
    for chunk, compress in chunks:
        encoded = lzma.compress(chunk, preset=0) if compress else chunk
        out.extend(struct.pack(">QQ", len(chunk), len(encoded)))
        out.extend(encoded)
    return bytes(out)


def _make_xar(payload: bytes, prefix: bytes = b"") -> bytes:
    toc = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<xar><toc><file id="1"><name>MetalShaderConverter.pkg</name><type>directory</type>'
        '<file id="2"><name>Payload</name><type>file</type>'
        f'<data><offset>{len(prefix)}</offset><length>{len(payload)}</length><size>{len(payload)}</size></data>'
        '</file></file></toc></xar>'
    ).encode("utf-8")
    comp_toc = zlib.compress(toc)
    hdr = struct.pack(">4sHHQQI", b"xar!", 28, 1, len(comp_toc), len(toc), 1)
    return hdr + comp_toc + prefix + payload


class MSCPkgTests(unittest.TestCase):
    def extract(self, xar):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / "msc.pkg"
            pkg.write_bytes(xar)
            return msc_pkg.extract_from_pkg(pkg)

    def test_extract_gzip_odc_pkg(self):
        dylib = _fake_macho(platform=2)
        payload = gzip.compress(_odc_cpio([
            ("./usr/local/lib/libmetalirconverter.dylib", _fake_macho(platform=1)),
            ("./usr/local/lib_iOS/libmetalirconverter.dylib", dylib),
        ]))
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / "msc.pkg"
            pkg.write_bytes(_make_xar(payload))
            dest = Path(tmp) / "out/libmetalirconverter.dylib"
            got = msc_pkg.stage_dylib(pkg, dest)
            self.assertEqual(got, dylib)
            self.assertEqual(dest.read_bytes(), dylib)

    def test_extract_pbzx_newc_pkg(self):
        dylib = _fake_macho(platform=2)
        cpio = _newc_cpio([("./usr/local/lib_iOS/libmetalirconverter.dylib", dylib)])
        self.assertEqual(self.extract(_make_xar(_pbzx((cpio, True)))), dylib)

    def test_pbzx_mixed_chunks_cross_cpio_boundaries(self):
        dylib = _fake_macho() + bytes(range(256)) * 5000
        for make_cpio in (_odc_cpio, _newc_cpio):
            with self.subTest(format=make_cpio.__name__):
                cpio = make_cpio([("skip", b"abc"), ("./" + msc_pkg.TARGET_SUFFIX, dylib)])
                name = cpio.index(b"./usr/")
                body = cpio.index(dylib)
                cuts = [0, 3, 28, cpio.index(b"abc") + 2, name + 6, body - 1, body + 13, len(cpio)]
                pieces = [cpio[a:b] for a, b in zip(cuts, cuts[1:])]
                payload = _pbzx(*[(piece, i % 2 == 0) for i, piece in enumerate(pieces)])
                self.assertEqual(self.extract(_make_xar(payload, b"other data")), dylib)

    def test_pbzx_crc_dylib_spans_16_mib_chunk_boundary(self):
        size = 1 << 24
        dylib = _fake_macho()
        cpio = _newc_cpio([("skip", bytes(size - 4096)), (msc_pkg.TARGET_SUFFIX, dylib)], crc=True)
        self.assertLess(cpio.index(dylib), size)
        self.assertGreater(cpio.index(dylib) + len(dylib), size)
        payload = _pbzx((cpio[:size], True), (cpio[size:], False))
        self.assertEqual(self.extract(_make_xar(payload)), dylib)

    def test_gzip_stops_after_target_but_checks_declared_extent(self):
        dylib = _fake_macho()
        cpio = _newc_cpio([(msc_pkg.TARGET_SUFFIX, dylib), ("unused", bytes(2 << 20))])
        xar = _make_xar(gzip.compress(cpio, compresslevel=0))
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / "msc.pkg"
            pkg.write_bytes(xar)
            with pkg.open("rb") as src, patch.object(Path, "open", return_value=nullcontext(src)):
                self.assertEqual(msc_pkg.extract_from_pkg(pkg), dylib)
                self.assertLess(src.tell(), len(xar) // 2)
        with self.assertRaisesRegex(ValueError, "Payload 截断"):
            self.extract(xar[:-1])

    def test_no_read_past_payload_into_next_xar_entry(self):
        cpio = _odc_cpio([(msc_pkg.TARGET_SUFFIX, _fake_macho())])
        gzip_data = gzip.compress(cpio, compresslevel=0)
        pbzx_data = _pbzx((cpio, True))
        for data, error in ((gzip_data, EOFError), (pbzx_data, ValueError)):
            with self.subTest(magic=data[:4]), self.assertRaises(error):
                self.extract(_make_xar(data[:100]) + data[100:])

    def test_pbzx_still_validates_later_chunks(self):
        cpio = _newc_cpio([(msc_pkg.TARGET_SUFFIX, _fake_macho())])
        payload = _pbzx((cpio, False))
        with self.assertRaisesRegex(ValueError, "Truncated pbzx chunk"):
            self.extract(_make_xar(payload + struct.pack(">QQ", 5, 5) + b"x"))
        with self.assertRaisesRegex(ValueError, "Unsupported pbzx chunk compression"):
            self.extract(_make_xar(payload + struct.pack(">QQ", 5, 1) + b"x"))
        truncated = lzma.compress(bytes(4096))[:-1]
        with self.assertRaises(lzma.LZMAError):
            self.extract(_make_xar(payload + struct.pack(">QQ", 4096, len(truncated)) + truncated))

    def test_cpio_errors_in_both_encodings(self):
        dylib = _fake_macho()
        cpio = _newc_cpio([(msc_pkg.TARGET_SUFFIX, dylib)])
        for raw, message in (
            (_newc_cpio([("other", dylib)]), "未在安装包中找到"),
            (cpio[:37], "Truncated newc CPIO header"),
            (cpio[:cpio.index(dylib) + 99], "Truncated dylib payload"),
            (_odc_cpio([("other", dylib)])[:100], "Unexpected EOF skipping"),
            (_odc_cpio([(msc_pkg.TARGET_SUFFIX, _fake_macho(platform=1))]), "PLATFORM_IOS"),
        ):
            for payload in (gzip.compress(raw), _pbzx((raw, True))):
                with self.subTest(message=message, magic=payload[:4]), self.assertRaisesRegex(ValueError, message):
                    self.extract(_make_xar(payload))

    def test_truncated_cpio_does_not_request_entire_declared_size(self):
        cpio = _newc_cpio([(msc_pkg.TARGET_SUFFIX, b"x")])
        # newc filesize is at byte 54. Only a few bytes of the claimed 64 MiB exist.
        stream = io.BytesIO(cpio[:54] + b"04000000" + cpio[62:])
        with patch.object(stream, "read", wraps=stream.read) as read:
            with self.assertRaisesRegex(ValueError, "Truncated dylib payload"):
                msc_pkg._extract_from_cpio(stream)
            self.assertTrue(all(0 <= call.args[0] <= 1 << 20 for call in read.call_args_list))

    def test_reject_macos_slice(self):
        with self.assertRaisesRegex(ValueError, "PLATFORM_IOS"):
            msc_pkg.validate_ios_dylib(_fake_macho(platform=1))

    def test_deploy_publish_fallback_and_dylib_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src.ipa"
            dst = root / "dst.ipa"
            src.write_bytes(b"payload")
            with patch.object(os, "link", side_effect=OSError("cross-device")):
                deploy._publish(src, dst)
            self.assertEqual(dst.read_bytes(), b"payload")

            # Verify zip_payload gives newly added .dylib 0o755
            orig = root / "orig.ipa"
            with zipfile.ZipFile(orig, "w") as z:
                z.writestr("Payload/Madeira.app/Info.plist", b"plist")
            stage = root / "stage"
            (stage / "Payload/Madeira.app/d3d12").mkdir(parents=True)
            (stage / "Payload/Madeira.app/Info.plist").write_bytes(b"plist")
            (stage / "Payload/Madeira.app/d3d12/libmetalirconverter.dylib").write_bytes(b"macho")
            deploy.zip_payload(orig, stage)
            with zipfile.ZipFile(stage / "local.ipa") as z:
                info = z.getinfo("Payload/Madeira.app/d3d12/libmetalirconverter.dylib")
                self.assertEqual((info.external_attr >> 16) & 0o777, 0o755)
