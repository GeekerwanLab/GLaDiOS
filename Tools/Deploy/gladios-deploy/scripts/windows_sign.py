"""Windows developer signing. The key stays with the current user's certificate provider."""

from __future__ import annotations

import hashlib
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path, PureWindowsPath

from device_check import Problem, require

# Upstream apple-codesign/0.29.0, x86_64-pc-windows-msvc. Pin the extracted executable.
SIGNER_SHA256 = "4763d9e8a66a01a5cff91ad77071ec8a7032f2ebd103ba78fccddab397bb5dea"
ARCHIVE_SHA256 = "54bb500e2da7a8de02fcae0f331d1cac6e6d7173b4281042ff9c528ba3159aaa"
RELEASE = "apple-codesign-0.29.0-x86_64-pc-windows-msvc"
RELEASE_URL = "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0/"
# SHA-256 of Apple's public Root CA, G2 and G3 certificates. Only accept a root
# included in the CMS if it matches a known anchor. Never change the PC trust store.
ROOTS = {
    "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024",
    "c2b9b042dd57830e7d117dac55ac8ae19407d38e41d88f3215bc3a890444a050",
    "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179",
}


def command(args, error, *, folder=None, data=None):
    # Keep signing diagnostics, filesystem paths and certificate metadata local.
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("RCODESIGN_")}
    try:
        result = subprocess.run(
            args, input=data, capture_output=True, cwd=folder, env=env, timeout=240, check=False
        )
    except (OSError, subprocess.TimeoutExpired):
        raise Problem(error) from None
    require(result.returncode == 0, error)
    return result.stdout


def tools_dir():
    parent = Path(os.environ.get("LOCALAPPDATA", ""))
    require(parent.is_absolute(), "需要 Windows 当前用户的本地应用数据目录。")
    return parent / "GLaDiOS" / "Tools"


def signer():
    exe = tools_dir() / "rcodesign.exe"
    require(exe.is_file() and not exe.is_symlink(), "请按 Windows 部署说明准备 rcodesign 0.29.0 x64。")
    require(
        exe.stat().st_size < 32 << 20 and hashlib.sha256(exe.read_bytes()).hexdigest() == SIGNER_SHA256,
        "Windows 签名程序与核验过的版本不符，已停止。",
    )
    return exe


def install_tool():
    """Explicit one-time setup. No Apple account or device access."""
    import io
    import urllib.request
    import zipfile

    directory = tools_dir()
    directory.mkdir(parents=True, exist_ok=True)
    exe = directory / "rcodesign.exe"
    if not exe.exists() and not exe.is_symlink():
        with urllib.request.urlopen(RELEASE_URL + RELEASE + ".zip", timeout=60) as response:
            data = response.read(16 << 20)
        require(hashlib.sha256(data).hexdigest() == ARCHIVE_SHA256, "签名工具压缩包校验失败，已停止。")
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            entry = archive.getinfo(RELEASE + "/rcodesign.exe")
            require(entry.file_size < 32 << 20, "签名程序大小异常。")
            binary = archive.read(entry)
            require(hashlib.sha256(binary).hexdigest() == SIGNER_SHA256, "签名程序校验失败，已停止。")
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            staging = Path(tmp) / exe.name
            staging.write_bytes(binary)
            try:
                os.link(staging, exe)
            except OSError:
                with staging.open("rb") as reader, exe.open("xb") as writer:
                    shutil.copyfileobj(reader, writer, 1024 * 1024)
    signer()


def openssl():
    program_files = Path(os.environ.get("ProgramFiles", ""))
    require(program_files.is_absolute(), "找不到 Windows 程序目录。")
    for path in ("Git/ucrt64/bin", "Git/mingw64/bin", "OpenSSL-Win64/bin", "Git/usr/bin"):
        exe = program_files / path / "openssl.exe"
        if exe.is_file() and not exe.is_symlink():
            return exe
    raise Problem("请先准备带 OpenSSL 3 或更高版本的 64 位 Git for Windows，供本机校验描述文件。")


def identities():
    # Only the signing provider knows whether the Windows key handle is usable.
    # Use its public certificate inventory. Never export or request a private key.
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes

    with tempfile.TemporaryDirectory() as tmp:
        (Path(tmp) / "empty.toml").write_bytes(b"")
        public = command(
            [
                signer(),
                "--config-file",
                "empty.toml",
                "windows-store-print-certificates",
                "--windows-store-name",
                "user",
            ],
            "无法核对 Windows 当前用户的开发证书。没有本机证书时请使用 prepare。",
            folder=tmp,
        )
    if b"-----BEGIN CERTIFICATE-----" not in public:
        return frozenset()
    now = datetime.now(timezone.utc)
    return frozenset(
        cert.fingerprint(hashes.SHA1()).hex().upper()
        for cert in x509.load_pem_x509_certificates(public)
        if cert.not_valid_before_utc <= now < cert.not_valid_after_utc
        and any(
            cn.value.startswith("Apple Development:")
            for cn in cert.subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)
        )
    )


def profile(path):
    """Check the signed CMS and issuer before reading the profile's plist."""
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.serialization.pkcs7 import load_der_pkcs7_certificates

    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 4_000_000, "描述文件异常。")
    raw = path.read_bytes()
    try:
        roots = [
            cert
            for cert in load_der_pkcs7_certificates(raw)
            if cert.fingerprint(hashes.SHA256()).hex() in ROOTS
        ]
        require(len(roots) == 1, "无法核实描述文件的 Apple 证书链。")
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            (directory / "anchor.pem").write_bytes(roots[0].public_bytes(serialization.Encoding.PEM))
            content = command(
                [
                    openssl(),
                    "cms",
                    "-verify",
                    "-binary",
                    "-inform",
                    "DER",
                    "-CAfile",
                    "anchor.pem",
                    "-no-CApath",
                    "-no-CAstore",
                    "-signer",
                    "signer.pem",
                ],
                "Apple 描述文件签名或证书链无效，请检查系统时间和原始描述文件。",
                folder=directory,
                data=raw,
            )
            signers = x509.load_pem_x509_certificates((directory / "signer.pem").read_bytes())
            require(
                len(signers) == 1
                and signers[0].subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)[0].value
                == "Apple iPhone OS Provisioning Profile Signing",
                "无法确认描述文件签发方。",
            )
        return plistlib.loads(content)
    except (ValueError, IndexError, plistlib.InvalidFileException):
        raise Problem("无法读取已签名的 Apple 描述文件。") from None


def sign_command(exe, app, cert, entitlements):
    require(re.fullmatch("[A-F0-9]{40}", cert), "无效的 Windows 开发证书指纹。")
    args = [
        exe,
        "--config-file",
        "empty.toml",
        "sign",
        "--timestamp-url",
        "none",
        "--windows-store-name",
        "user",
        "--windows-store-sha1-fingerprint",
        cert,
    ]
    for bundle, file in entitlements.items():
        # rcodesign on Windows silently ignores forward-slash scopes for nested bundles.
        scope = "" if bundle == app else str(PureWindowsPath(bundle.relative_to(app))) + ":"
        args.extend(["--entitlements-xml-file", scope + file.name])
    return [*args, "Payload/Madeira.app"]


def sign(app, cert, targets):
    folder = app.parent.parent
    (folder / "empty.toml").write_bytes(b"")
    paths = {}
    for i, (bundle, grants) in enumerate(targets.items()):
        paths[bundle] = folder / f"rights-{i}.plist"
        paths[bundle].write_bytes(plistlib.dumps(grants))
    command(
        sign_command(signer(), app, cert, paths),
        "Windows 开发签名失败。核对当前用户证书的私钥可用性与证书授权提示。",
        folder=folder,
    )
    for bundle, expected in targets.items():
        actual, thumbprint = signed(bundle)
        require(actual == expected and thumbprint == cert, "重签后的主程序或助手证书、权限与方案不一致。")


def signed(bundle):
    """Inspect an Apple Development signature, including both entitlement encodings."""
    import yaml
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes

    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    name = info.get("CFBundleExecutable", "")
    require(re.fullmatch(r"[a-zA-Z0-9_-]+", name), "无效的签名目标。")
    binary = (bundle / name).absolute()
    exe = signer()
    reason = "Windows 签名回查未通过。请检查 Apple Development 证书、描述文件和签名工具。"
    with tempfile.TemporaryDirectory() as tmp:
        (Path(tmp) / "empty.toml").write_bytes(b"")

        def inspect(*args):
            return command([exe, "--config-file", "empty.toml", *args, binary], reason, folder=tmp)

        inspect("verify")
        try:
            report = yaml.safe_load(inspect("print-signature-info"))
            require(len(report) == 1, reason)
            signature = report[0]["entity"]["mach_o"]["signature"]
            require(signature["code_directory"]["identifier"] == info["CFBundleIdentifier"], reason)
            signers = signature["cms"]["signers"]
            require(len(signers) == 1 and signers[0]["signature_verifies"] is True, reason)
            certificates = signature["cms"]["certificates"]
            require(
                sum(
                    c.get("apple_certificate_profile") == "apple-development"
                    and c.get("chains_to_apple_root_ca") is True
                    for c in certificates
                )
                == 1,
                reason,
            )
            grants = plistlib.loads("\n".join(signature["entitlements_plist"]).encode())
            der = plistlib.loads("\n".join(signature["entitlements_der_plist"]).encode())
            require(grants == der, reason)
            # Apple signatures may use BER. Let OpenSSL read the CMS container
            # instead of assuming the entire container is canonical DER.
            certs = x509.load_pem_x509_certificates(
                command(
                    [openssl(), "pkcs7", "-inform", "DER", "-print_certs"],
                    reason,
                    data=inspect("extract", "cms-raw"),
                )
            )
            # The OS uses the certificate thumbprint as a store selector.
            leaves = [
                c for c in certs if not c.extensions.get_extension_for_class(x509.BasicConstraints).value.ca
            ]
            require(len(leaves) == 1, reason)
            return grants, leaves[0].fingerprint(hashes.SHA1()).hex().upper()
        except (
            yaml.YAMLError,
            x509.ExtensionNotFound,
            ValueError,
            TypeError,
            KeyError,
            IndexError,
            plistlib.InvalidFileException,
        ):
            raise Problem(reason) from None


if __name__ == "__main__":
    if sys.platform != "win32" or sys.argv[1:] != ["setup"]:
        sys.exit("Windows x64: py -3.12 -B scripts/windows_sign.py setup")
    try:
        install_tool()
        print("rcodesign 0.29.0 x64 OK")
    except Problem as error:
        sys.exit("GLaDiOS: " + str(error))
    except OSError:
        sys.exit("GLaDiOS: 无法下载或保存签名工具。请检查 GitHub 连接和本机目录。")
