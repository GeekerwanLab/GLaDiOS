"""Create a private GLaDiOS arm64 link cache from a trusted build, never a directory dump."""
import errno
import logging
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile
import zipfile

if __package__:
    from .engine_files import FILES
    from .exclusive_copy import copy_exclusive
else:
    from engine_files import FILES
    from exclusive_copy import copy_exclusive

MIB = 1024 * 1024


def sanitize(data: bytes, workspace: Path) -> bytes:
    """Normalize diagnostics without changing object offsets or Rust string lengths."""
    root = Path(workspace).resolve()
    prefix = os.fsencode(root) + b"/"
    if root == Path.home().resolve() or len(prefix) < 15:
        raise ValueError("Use a dedicated project workspace")
    replacement = b"/build/ideck/".ljust(len(prefix) - 1, b"_") + b"/"
    cleaned = data.replace(prefix, replacement)
    # Removing NULs for inspection also catches UTF-16 LE and BE path strings.
    scan = cleaned.replace(b"\x00", b"").lower()
    forbidden = (prefix[:-1].lower(), b"/us" b"ers/", b"\\users\\", b"/home/", b"/volumes/",
                 b"/private/var/", b"/var/folders/", b".mobileprovision", b".provisionprofile",
                 b".keychain-db", b".p12", b".pfx", b"<key>provisioneddevices</key>", b"<key>rootprivatekey</key>",
                 b"private key-----", b"authorization: bearer ", b"github_pat_")
    # Wine has empty certificate delimiter strings and redaction labels in its object code.
    if (any(marker in scan for marker in forbidden)
            or b"-----begin certificate-----" in scan and re.search(
                rb"-----begin certificate-----\s*[a-z0-9+/]{24}", scan)
            or (b"gh" in scan and re.search(rb"\bgh[pousr]_[a-z0-9]{25,}", scan))
            or (any(key in scan for key in (b"password=", b"secret=", b"token=", b"api_key="))
                and re.search(rb"(?:password|secret|token|api_key)=[A-Za-z0-9+/_-]{4,}", cleaned, re.I))):
        raise ValueError("Personal paths or sensitive data in engine input")
    return cleaned


def _safe_name(name):
    if (not name or name.startswith("/") or "\\" in name or ":" in name or "\0" in name
            or not re.fullmatch(r"[A-Za-z0-9._/-]+", name)
            or any(p in ("", ".", "..") for p in name.split("/"))):
        raise ValueError("Expected a relative archive path")


def write_entry(archive: zipfile.ZipFile, name: str, data: bytes) -> None:
    """Write a regular file with fixed timestamp, mode, platform, and compression."""
    _safe_name(name)
    if name in archive.NameToInfo:
        raise ValueError("Duplicate archive path")
    info = zipfile.ZipInfo(name)
    info.create_system = 3
    info.external_attr = 0o100600 << 16
    archive.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=6)


def _check_library(data):
    """Accept Apple's BSD ar format with arm64 iOS Mach-O object members."""
    error = "Expected an iOS arm64 static archive"
    if not data.startswith(b"!<arch>\n"):
        raise ValueError(error)
    members = []
    index, pos = 0, 8
    while pos < len(data):
        header = data[pos:pos + 60]
        if not header.startswith(b"#1/") or header[58:] != b"`\n":
            raise ValueError(error)
        start = pos + 60
        size, length = int(header[48:58]), int(header[3:16])
        end = start + size
        if not 0 < length < size or end > len(data):
            raise ValueError(error)
        name = data[start:start + length].rstrip(b"\0")
        start += length
        if index == 0:
            if name not in (b"__.SYMDEF SORTED", b"__.SYMDEF"):
                raise ValueError(error)
        else:
            if (not name.endswith(b".o") or b"/" in name or b"\\" in name
                    or b"\0" in name or start + 32 > end):
                raise ValueError(error)
            magic, cpu, _, kind, count, commands = struct.unpack_from("<6I", data, start)
            if (magic, cpu, kind) != (0xfeedfacf, 0x0100000c, 1):
                raise ValueError(error)
            cursor = start + 32
            limit = cursor + commands
            ios = False
            for _ in range(count):
                if cursor + 8 > limit or limit > end:
                    raise ValueError(error)
                cmd, length = struct.unpack_from("<II", data, cursor)
                if length < 8 or cursor + length > limit:
                    raise ValueError(error)
                # LC_VERSION_MIN_IPHONEOS or LC_BUILD_VERSION with PLATFORM_IOS.
                if cmd == 0x25 and length >= 16:
                    ios = True
                if cmd == 0x32 and length >= 24:
                    ios = struct.unpack_from("<I", data, cursor + 8)[0] == 2
                cursor += length
            if not ios or cursor != limit:
                raise ValueError(error)
            members.append((name, start, end))
        index += 1
        pos = end + (size % 2)
    if index < 2 or pos != len(data):
        raise ValueError(error)
    return members


def _strip_virtual(data, members):
    keep = [entry for entry in members if entry[0] != b"virtual.o"]
    if len(keep) + 1 != len(members):
        raise ValueError("Expected one virtual.o")
    with tempfile.TemporaryDirectory() as tmp:
        lib = Path(tmp) / "libntdll_unix.a"
        lib.write_bytes(data)
        subprocess.run(["xcrun", "ar", "-d", lib, "virtual.o"], check=True,
                       env=dict(os.environ, ZERO_AR_DATE="1"))
        result = lib.read_bytes()
    remaining = _check_library(result)
    error = "Unexpected changes outside virtual.o"
    if len(remaining) != len(keep):
        raise ValueError(error)
    view = memoryview(data)
    for (name, start, end), (new_name, new_start, new_end) in zip(keep, remaining):
        # Equal lengths make the bounded prefix check an exact, copy-free comparison.
        if (name != new_name or end - start != new_end - new_start
                or not result.startswith(view[start:end], new_start, new_end)):
            raise ValueError(error)
    return result


def _read(native, workspace, name):
    _safe_name(name)
    path = native / name
    if name.startswith("FEX/") and (native / "FEX").is_symlink():
        expected = native.parents[1] / "r17/native/FEX"
        if (native.parts[-2:] != ("r18", "native") or not expected.is_relative_to(workspace)
                or (native / "FEX").readlink() != Path("../../r17/native/FEX")):
            raise ValueError("Unexpected FEX link")
        path = expected / name[4:]
    if path.is_symlink() or path.resolve() != path:
        raise ValueError(f"Unexpected link in {name}")
    limit = (64 if name.endswith(".a") else 1) * MIB
    st = path.stat()
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or not 0 < st.st_size <= limit:
        raise ValueError(f"Unexpected file type or size for {name}")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as stream:
        data = stream.read(st.st_size + 1)
        after = os.fstat(stream.fileno())
        if (len(data) != st.st_size or not os.path.samestat(after, st)
                or after.st_mtime_ns != st.st_mtime_ns or after.st_nlink != 1):
            raise ValueError(f"Engine input changed during read: {name}")
    return data


def pack(native: Path, dest: Path, workspace: Path, strip_virtual=False) -> None:
    """Write an exclusive ZIP using the same allowlist as the installer."""
    native, workspace, dest = Path(native).absolute(), Path(workspace).absolute(), Path(dest)
    if workspace.is_symlink() or not native.is_relative_to(workspace) or not native.is_dir():
        raise ValueError("Expected engine tree below workspace")
    native = workspace.resolve() / native.relative_to(workspace)
    workspace = workspace.resolve()
    if native.resolve() != native or workspace == native or dest.parent.is_symlink():
        raise ValueError("Unexpected native root")
    if dest.exists() or dest.is_symlink():
        raise FileExistsError(dest)
    total = 0
    fd, temp = tempfile.mkstemp(dir=dest.parent)
    try:
        with os.fdopen(fd, "wb") as fp, zipfile.ZipFile(fp, "w") as archive:
            for name in FILES:
                data = _read(native, workspace, name)
                total += len(data)
                if total > 128 * MIB:
                    raise ValueError("Engine cache too large")
                if name.endswith(".a"):
                    members = _check_library(data)
                    if strip_virtual and name == "app/Madeira/libntdll_unix.a":
                        data = _strip_virtual(data, members)
                    del members
                elif (Path(name).suffix not in {".h", ".hpp", ".inl", ".inc"}
                      or b"\0" in data or b"#" not in data):
                    raise ValueError(f"Expected generated header: {name}")
                else:
                    data.decode("utf-8")
                write_entry(archive, name, sanitize(data, workspace))

        # Publish the closed ZIP atomically without replacing a concurrent output.
        try:
            os.link(temp, dest)
            return
        except OSError as error:
            if error.errno not in (errno.ENOTSUP, errno.EOPNOTSUPP, errno.ENOSYS, errno.EPERM):
                raise

        copy_exclusive(temp, dest, mode=0o600)
    finally:
        try:
            os.unlink(temp)
        except FileNotFoundError:
            pass
        except OSError:
            # Neither hide the write error nor report an already published ZIP as failed.
            logging.getLogger(__name__).warning("Could not remove temporary ZIP %s", Path(temp).name)
