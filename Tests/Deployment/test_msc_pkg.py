"""Tests for pure-stdlib Metal Shader Converter .pkg extraction & deploy helpers."""
import gzip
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


def _newc_cpio(entries: list[tuple[str, bytes]]) -> bytes:
    out = bytearray()
    for name, body in [*entries, ("TRAILER!!!", b"")]:
        name_b = name.encode("utf-8") + b"\x00"
        hdr = (
            b"070701"
            + b"00000001" + b"000081ED" + b"00000000" + b"00000000"
            + b"00000001" + b"00000000"
            + f"{len(body):08X}".encode()
            + b"00000000" + b"00000000" + b"00000000" + b"00000000"
            + f"{len(name_b):08X}".encode()
            + b"00000000"
        )
        out.extend(hdr + name_b)
        pad = (4 - ((110 + len(name_b)) % 4)) % 4
        out.extend(b"\x00" * pad)
        out.extend(body)
        dpad = (4 - (len(body) % 4)) % 4
        out.extend(b"\x00" * dpad)
    return bytes(out)


def _make_xar(payload: bytes) -> bytes:
    toc = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<xar><toc><file id="1"><name>MetalShaderConverter.pkg</name><type>directory</type>'
        '<file id="2"><name>Payload</name><type>file</type>'
        f'<data><offset>0</offset><length>{len(payload)}</length><size>{len(payload)}</size></data>'
        '</file></file></toc></xar>'
    ).encode("utf-8")
    comp_toc = zlib.compress(toc)
    hdr = struct.pack(">4sHHQQI", b"xar!", 28, 1, len(comp_toc), len(toc), 1)
    return hdr + comp_toc + payload


class MSCPkgTests(unittest.TestCase):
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
        xz_chunk = lzma.compress(cpio)
        pbzx = b"pbzx" + struct.pack(">Q", 1 << 24) + struct.pack(">QQ", len(cpio), len(xz_chunk)) + xz_chunk
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / "msc-pbzx.pkg"
            pkg.write_bytes(_make_xar(pbzx))
            self.assertEqual(msc_pkg.extract_from_pkg(pkg), dylib)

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
