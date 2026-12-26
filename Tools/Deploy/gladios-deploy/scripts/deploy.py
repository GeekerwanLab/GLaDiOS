#!/usr/bin/env python3
"""用 auto 为 GLaDiOS 选择本机签名路线。不会读取账号密码，注册 App ID 须显式选择。"""

import argparse
import hashlib
import json
import os
import plistlib
import re
import secrets
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath

import device_check as dc
import windows_sign as win
from device_check import Problem, require

WINDOWS = sys.platform == "win32"
BASE = "org.ideck.games"
KIT = "GLaDiOSKit"
LEGACY_KIT = "iDeckKit"
TUNNEL = "IDeckJITTunnel.appex"
EXTENSIONS = {
    "MadeiraJITHelper.appex": ".JITHelper",
    "MadeiraMemoryHost.appex": ".MemoryHost",
    TUNNEL: ".IDeckJIT",
}
VPN = "com.apple.developer.networking.networkextension"
PACKET = "packet-tunnel-provider"
MEMORY = (
    "com.apple.developer.kernel.increased-memory-limit",
    "com.apple.developer.kernel.extended-virtual-addressing",
    "com.apple.developer.kernel.increased-debugging-memory-limit",
)
PERSONAL_REQUEST = "personal-memory-v1"


def profile_type(payload, caps):
    """Identify a provisioning *configuration*, never infer a user's subscription from days left."""
    if payload.get("LocalProvision") is True:
        return "personal", "local-provision"
    if any(caps.get(k) is True for k in MEMORY[1:]) or PACKET in (caps.get(VPN) or []):
        return "developer", "advanced-grants"
    # Only use the original issuance interval as a hint. A short-lived
    # development profile may just be tied to a soon-to-expire certificate.
    start, end = payload.get("CreationDate"), payload.get("ExpirationDate")
    if isinstance(start, datetime) and isinstance(end, datetime) and (end - start).days > 7:
        return "developer", "long-lived-profile"
    if type(payload.get("TimeToLive")) is int and payload["TimeToLive"] > 7:
        return "developer", "long-lived-profile"
    return "unknown", "grants-only"


def _publish(src: Path, dst: Path) -> None:
    try:
        os.link(src, dst)
    except OSError:
        with src.open("rb") as reader, dst.open("xb") as writer:
            shutil.copyfileobj(reader, writer, 1024 * 1024)


def digest(file):
    h = hashlib.sha256()
    with file.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def call(*args):
    r = subprocess.run(args, capture_output=True, check=False)
    require(r.returncode == 0, str(args[0]) + " failed. Check local signing identity, inputs and permissions.")
    return r.stdout


def read(p):
    return plistlib.loads(p.read_bytes())


def save(p, d):
    p.write_bytes(plistlib.dumps(d, fmt=plistlib.FMT_BINARY))


def signed(p):
    return plistlib.loads(call("codesign", "-d", "--entitlements", ":-", p))


@dataclass(frozen=True)
class Profile:
    path: Path
    team: str
    prefix: str
    bundle: str
    expiry: datetime
    identities: frozenset
    caps: dict
    account: str = "unknown"
    evidence: str = "grants-only"

    @classmethod
    def from_payload(cls, p, d, device, identities):
        caps = d.get("Entitlements", {})
        team = d["TeamIdentifier"][0]
        prefix = d["ApplicationIdentifierPrefix"][0]
        app = caps.get("application-identifier", "")
        if not app.startswith(prefix + ".") or caps.get("com.apple.developer.team-identifier") != team:
            return None
        if caps.get("get-task-allow") is not True or device.lower() not in {
            v.lower() for v in d.get("ProvisionedDevices", [])
        }:
            return None
        expires = d["ExpirationDate"].replace(tzinfo=timezone.utc)
        if expires <= datetime.now(timezone.utc):
            return None
        ids = frozenset(hashlib.sha1(c).hexdigest().upper() for c in d["DeveloperCertificates"]) & identities
        if not ids:
            return None
        return cls(p, team, prefix, app[len(prefix) + 1 :], expires, ids, caps, *profile_type(d, caps))

    def match(self, bid):
        return self.bundle == bid or (self.bundle.endswith("*") and bid.startswith(self.bundle[:-1]))

    def network(self, bid):
        return self.account != "personal" and self.bundle == bid and PACKET in self.caps.get(VPN, ())

    def memory(self):
        return tuple(self.caps.get(k) is True and (i == 0 or self.account != "personal")
                     for i, k in enumerate(MEMORY))

    def keychain(self, bid):
        return any(
            s in (self.prefix + ".*", self.prefix + "." + bid)
            for s in self.caps.get("keychain-access-groups", [])
        )

    def grants(self, bid, provider=False, main=False):
        require(self.match(bid), "描述文件的应用标识不符。")
        dest = self.prefix + "." + bid
        e = {
            "application-identifier": dest,
            "com.apple.developer.team-identifier": self.team,
            "get-task-allow": True,
        }
        if (main or not provider) and self.keychain(bid):
            e["keychain-access-groups"] = [dest]
        if main:
            require(self.keychain(bid), "缺少原应用的钥匙串访问组。")
            for k, granted in zip(MEMORY, self.memory()):
                if granted:
                    e[k] = True
        if provider:
            require(self.network(bid), "缺少内置 VPN 的 packet-tunnel-provider 授权。")
            e[VPN] = [PACKET]
        return e


@dataclass
class Plan:
    native: bool
    cert: str
    profiles: dict

    def report(self):
        host = self.profiles[""]
        memory, extended, debug = host.memory()
        return {
            "accountType": host.account,
            "accountEvidence": host.evidence,
            "signingProfile": "developer" if self.native or extended or debug or host.account == "developer" else "personal",
            "transport": "embedded" if self.native else "companion",
            "extensions": len(self.profiles) - 1,
            "memoryLimit": memory,
            "extendedVA": extended,
            "debugMemory": debug,
            "memoryStatus": "granted" if memory else "standard-limit",
            "validThroughUTC": min(p.expiry for p in self.profiles.values()).isoformat(timespec="seconds"),
        }


def choose(profiles, bid, mode="auto", team=None, previous=None):
    """Only a common development identity and a matching pair of grants qualifies."""
    require(dc.valid_bundle(bid), "无效的应用标识。")
    eligible = [p for p in profiles if (not team or p.team == team) and p.match(bid) and p.keychain(bid)]
    require(eligible, "未找到同时匹配主程序、目标设备和本机证书的有效开发描述文件。请核对授权和有效期。")
    require(
        len({p.team for p in eligible}) == 1,
        "有多个团队可用，请用 --team 指定原应用所属团队。",
    )

    def score(p):
        return (not p.bundle.endswith("*"), p.expiry)

    previous = previous or {}
    choices = []
    for host in eligible:
        for cert in sorted(host.identities):
            for native in (True, False) if mode == "auto" else (mode == "embedded",):
                if native and not host.network(bid):
                    continue
                chosen = {"": host}
                for filename, suffix in EXTENSIONS.items():
                    if not native and filename == TUNNEL:
                        continue
                    matches = [
                        p
                        for p in profiles
                        if p.team == host.team
                        and p.prefix == host.prefix
                        and cert in p.identities
                        and p.match(bid + suffix)
                        and (filename != TUNNEL or p.network(bid + suffix))
                    ]
                    if not matches:
                        break
                    chosen[suffix] = max(matches, key=score)
                else:
                    # Avoid breaking an existing install for a new optional
                    # feature. Among safe candidates, prefer the real memory limit.
                    preserves = (not previous or (
                        previous.get("application-identifier") == host.prefix + "." + bid
                        and (native or PACKET not in (previous.get(VPN) or ()))
                        and all(allowed or previous.get(k) is not True
                                for k, allowed in zip(MEMORY, host.memory()))
                    ))
                    key = (
                        preserves,
                        host.memory(),
                        native,
                        score(host),
                        min(p.expiry for p in chosen.values()),
                    )
                    choices.append((key, Plan(native, cert, chosen)))
    require(choices, "主程序与助手不能用同一身份签名。核对两个必要扩展、目标设备、证书和所选 VPN 通道。")
    return max(choices, key=lambda p: p[0])[1]


def discover(dirs, bid, device, *, optional=False):
    if WINDOWS:
        identities = win.identities()
        if optional and not identities:
            return []
        require(identities, "Windows 当前用户未找到可用的 Apple Development 身份。普通账号请使用 prepare。")
        win.openssl()
    else:
        idtext = call("security", "find-identity", "-v", "-p", "codesigning").decode()
        identities = frozenset(re.findall(r'\b([A-F0-9]{40}) "Apple Development:', idtext))
        if optional and not identities:
            return []
        require(identities, "未发现本机可用的 Apple Development 开发签名。")
    profiles = []
    for directory in dirs:
        if not directory.is_dir():
            continue
        for p in sorted(directory.glob("*.mobileprovision")):
            if p.is_symlink() or p.stat().st_size > 4000000:
                continue
            raw = p.read_bytes()
            if bid and bid.encode() not in raw and b".*" not in raw:
                continue
            try:
                d = win.profile(p) if WINDOWS else plistlib.loads(call("security", "cms", "-D", "-i", p))
                entry = Profile.from_payload(p, d, device, identities)
                if entry:
                    profiles.append(entry)
            except (Problem, KeyError, IndexError, TypeError, ValueError, plistlib.InvalidFileException):
                continue
    return profiles


def safe_member(m, seen):
    name = m.filename.removesuffix("/")
    kind = stat.S_IFDIR if m.is_dir() else stat.S_IFREG
    require(
        m.orig_filename == m.filename and stat.S_IFMT(m.external_attr >> 16) in (0, kind),
        "Unexpected link, device or filename",
    )
    path = PurePosixPath(name)
    require(
        not path.is_absolute() and ".." not in path.parts and str(path) == name and "\\" not in name,
        "安装包中有不安全的路径。",
    )
    require(
        not re.search(r'[:<>"|?*\x00-\x1f]', name)
        and all(
            not part.endswith((" ", "."))
            and not re.match(r"(?i)^(?:CON|PRN|AUX|NUL|(?:COM|LPT)[1-9¹²³])(?: *\.|$)", part)
            for part in path.parts
        ),
        "IPA 包含 Windows 不支持的文件名。",
    )
    require(name.casefold() not in seen, "安装包含有重名文件。")
    seen.add(name.casefold())
    return path


def kit_root(archive):
    """Allow either generation of the package, never a mixture of both."""
    roots = {name.split("/", 1)[0] for name in archive.namelist()
             if name.startswith((KIT + "/", LEGACY_KIT + "/"))}
    require(len(roots) <= 1, "不能混用两代部署工具。")
    return next(iter(roots), KIT)


def unpack(archive, workspace, native):
    """Only stage fixed package members. Never execute a script from the IPA."""
    root = "Payload/Madeira.app/"
    with zipfile.ZipFile(archive) as z:
        kit = kit_root(z)
        optional = kit + "/Optional/" + TUNNEL + "/"
        seen = set()
        total = 0
        for m in z.infolist():
            name = m.filename
            if not (name.startswith(root) or (native and name.startswith(optional))):
                continue
            if m.is_dir():
                continue
            total += m.file_size
            require(total < 3 * 1024**3 and len(seen) < 16000, "Unexpected package size")
            path = safe_member(m, seen)
            if name.startswith(optional):
                path = Path(KIT, *path.parts[1:])
            dest = workspace / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            with dest.open("xb") as out, z.open(m) as data:
                shutil.copyfileobj(data, out)
            dest.chmod(0o755 if m.external_attr >> 16 & 0o111 else 0o644)
    return workspace / root


def extract(archive, workspace, native):
    app = unpack(archive, workspace, native)
    require(read(app / "Info.plist")["CFBundleIdentifier"] == BASE, "此文件不属于 GLaDiOS 通用 IPA。")
    require(not list(app.rglob("embedded.mobileprovision")), "请使用不含个人描述文件的通用 IPA。")
    existing = {p.name for p in (app / "PlugIns").glob("*.appex")}
    require(existing == set(EXTENSIONS) - {TUNNEL}, "基础扩展缺失或包中已有额外扩展。")
    if native:
        folder = workspace / KIT / "Optional" / TUNNEL
        require((folder / "IDeckJITTunnel").is_file(), "通用包缺少可选网络扩展。")
        folder.rename(app / "PlugIns" / TUNNEL)
    return app


def rename(d, old, new):
    require(d["CFBundleIdentifier"] == old, "应用或助手的标识与预期不符。")
    d["CFBundleIdentifier"] = new
    for url in d.get("CFBundleURLTypes", []):
        if url.get("CFBundleURLName") == old:
            url["CFBundleURLName"] = new
    key = "BGTaskSchedulerPermittedIdentifiers"
    if key in d:
        d[key] = [new + i[len(old) :] if i.startswith(old + ".") else i for i in d[key]]
    return d


def sign(path, identity, grants=None):
    if grants:
        with tempfile.NamedTemporaryFile(suffix=".entitlements") as f:
            f.write(plistlib.dumps(grants))
            f.flush()
            call(
                "codesign",
                "-f",
                "-s",
                identity,
                "--timestamp=none",
                "--generate-entitlement-der",
                "--entitlements",
                f.name,
                path,
            )
        require(signed(path) == grants, "Signature lost an entitlement")
    else:
        call("codesign", "-f", "-s", identity, "--timestamp=none", path)


def sign_app(app, plan, bid, diagnostics):
    if not WINDOWS:
        for ext in ("*.dylib", "*.framework"):
            for child in sorted(app.rglob(ext), key=lambda p: len(p.parts), reverse=True):
                sign(child, plan.cert)
    rights = {}
    targets = [(app / "PlugIns" / f, s, False) for f, s in EXTENSIONS.items() if s in plan.profiles]
    for path, suffix, main in targets + [(app, "", True)]:
        p = plan.profiles[suffix]
        config = path / "Info.plist"
        data = rename(read(config), BASE + suffix, bid + suffix)
        if main:
            data.pop("IDeckSigningRequest", None)
            data["IDeckManagedJIT"] = plan.native
            data["IDeckJITDiagnostics"] = diagnostics
        save(config, data)
        shutil.copyfile(p.path, path / "embedded.mobileprovision")
        grants = p.grants(bid + suffix, provider=plan.native and (main or path.name == TUNNEL), main=main)
        rights[path] = grants
    if WINDOWS:
        win.sign(app, plan.cert, rights)
    else:
        for path, grants in rights.items():
            sign(path, plan.cert, grants)
        call("codesign", "--verify", "--strict", "--deep", app)
        require(
            signed(app)["application-identifier"] == plan.profiles[""].prefix + "." + bid, "Host ID changed"
        )
    require((app / "PlugIns" / TUNNEL).exists() == plan.native, "Unexpected tunnel placement")


def zip_payload(archive, root):
    """Keep the original Unix executable bits even on NTFS."""
    prefix = "Payload/Madeira.app/PlugIns/" + TUNNEL + "/"
    with (
        zipfile.ZipFile(archive) as original,
        zipfile.ZipFile(root / "local.ipa", "x", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as out,
    ):
        kit = kit_root(original)
        for file in sorted((root / "Payload").rglob("*")):
            if file.is_dir():
                continue
            require(file.is_file() and not file.is_symlink(), "Unexpected signed file")
            name = file.relative_to(root).as_posix()
            source = name.replace(prefix, kit + "/Optional/" + TUNNEL + "/", 1)
            old = original.NameToInfo.get(source)
            mode = ((old.external_attr >> 16) & 0o777) if old else (0o755 if name.endswith(".dylib") else 0o644)
            item = zipfile.ZipInfo(name)
            item.create_system = 3
            item.external_attr = (stat.S_IFREG | mode) << 16
            item.compress_type = zipfile.ZIP_DEFLATED
            with file.open("rb") as stream, out.open(item, "w") as dest:
                shutil.copyfileobj(stream, dest, 1024 * 1024)


def ipa_plan(archive, plan, bid, out, diagnostics=False):
    require(
        not out.exists() and not out.is_symlink() and out.suffix == ".ipa", "请指定尚未使用的 .ipa 输出路径。"
    )
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
        root = Path(tmp)
        app = extract(archive, root, plan.native)
        sign_app(app, plan, bid, diagnostics)
        if WINDOWS:
            zip_payload(archive, root)
        else:
            subprocess.run(["/usr/bin/zip", "-qry6", "local.ipa", "Payload"], cwd=root, check=True)
        with zipfile.ZipFile(root / "local.ipa") as z:
            require(z.testzip() is None, "ZIP CRC error")
            require(all(x.startswith("Payload/") for x in z.namelist()), "Extra packaging data in signed IPA")
            require(
                sum(x.endswith("/embedded.mobileprovision") for x in z.namelist()) == len(plan.profiles),
                "Profile count mismatch",
            )
        (root / "local.ipa").chmod(0o600)
        _publish(root / "local.ipa", out)


def package_info(archive, expected, device=None):
    require(
        archive and archive.is_file() and expected and re.fullmatch("[a-fA-F0-9]{64}", expected),
        "请提供本机 IPA 和可信的 64 位 SHA-256。",
    )
    require(digest(archive) == expected.lower(), "IPA 校验值不同，已停止。")
    with zipfile.ZipFile(archive) as z:
        key = "Payload/Madeira.app/Info.plist"
        require(z.namelist().count(key) == 1 and z.getinfo(key).file_size < 1 << 20, "不支持的 IPA 布局。")
        data = plistlib.loads(z.read(key))
        require(
            data.get("CFBundleDisplayName") in dc.DISPLAY_NAMES
            and data.get("CFBundleExecutable") == "Madeira"
            and re.fullmatch("[a-z][a-z0-9]{1,11}", data.get("IDeckBuild", "")),
            "无法确认 GLaDiOS 版本。",
        )
        if device:
            require(
                dc.version(device.os_version) >= dc.version(data.get("MinimumOSVersion", "")),
                "设备系统版本低于 IPA 的最低要求。",
            )
        size = sum(f.file_size for f in z.infolist() if f.filename.startswith("Payload/"))
    return data, (size + 1048575) >> 20


def inspect_universal(archive, expected, device=None):
    data, size = package_info(archive, expected, device)
    require(
        data["CFBundleIdentifier"] == BASE and data.get("IDeckManagedJIT") is False,
        "请使用未分配给个人账号的 GLaDiOS 通用 IPA。",
    )
    base = "Payload/Madeira.app/"
    helpers = {key for key in EXTENSIONS if key != TUNNEL}
    minimum = dc.version(data["MinimumOSVersion"])
    with zipfile.ZipFile(archive) as z:
        seen = set()
        require(size <= 3072 and len(z.infolist()) < 16000, "通用包大小或条目数异常。")
        found = set()
        kit = kit_root(z)
        require(kit == (LEGACY_KIT if data["CFBundleDisplayName"] == "iDeck" else KIT),
                "安装包与部署工具版本不匹配。")
        for item in z.infolist():
            path = safe_member(item, seen)
            require(not item.flag_bits & 1, "通用包不能加密。")
            require(
                item.filename == "Payload/" or item.filename.startswith((base, kit + "/")),
                "通用包中有额外的安装目标。",
            )
            if item.is_dir():
                continue
            require(not path.name.lower().endswith(".mobileprovision"), "包中包含个人描述文件。")
            if item.filename.startswith(kit + "/"):
                continue
            if path.parts[2] == "PlugIns":
                require(len(path.parts) > 4, "扩展目录异常。")
                found.add(path.parts[3])
        require(found == helpers and base + "Madeira" in z.namelist(), "主程序或两个必要助手不完整。")
        for helper in helpers:
            folder = base + "PlugIns/" + helper + "/"
            key = folder + "Info.plist"
            require(key in z.namelist() and z.getinfo(key).file_size < 1 << 20, "助手缺少配置。")
            info = plistlib.loads(z.read(key))
            executable = helper.split(".")[0]
            require(
                info["CFBundleIdentifier"] == BASE + EXTENSIONS[helper]
                and info.get("CFBundleExecutable") == executable
                and folder + executable in z.namelist()
                and z.getinfo(folder + executable).file_size > 0,
                "助手标识或可执行文件异常。",
            )
            minimum = max(minimum, dc.version(info["MinimumOSVersion"]))
    return data, size, minimum


def companion_copy(archive, output):
    """Project the original contiguous Payload ZIP without unpacking or recompressing it.

    universal.py appends the kit after a complete Payload. Keep the local
    records and directory entries exactly, and update the ZIP32 end record.
    This produces the same bytes as the offline browser assistant.
    """
    error = "请使用原始 GLaDiOS 通用包。待签副本或重新压缩的包不能再次准备。"
    with archive.open("rb") as src, zipfile.ZipFile(src) as z:
        entries = z.infolist()
        payload = [f for f in entries if f.filename.startswith("Payload/")]
        n = len(payload)
        require(0 < n < len(entries) < 16000 and entries[:n] == payload and not z.comment, error)
        offsets = [m.header_offset for m in entries]
        require(offsets[0] == 0 and offsets == sorted(set(offsets)), error)
        boundary = offsets[n]
        src.seek(-22, os.SEEK_END)
        end = bytearray(src.read(22))
        directory_size, directory = struct.unpack_from("<II", end, 12)
        require(
            end[:8] == b"PK\x05\x06\0\0\0\0"
            and directory_size <= 16 << 20
            and directory + directory_size + 22 == src.tell()
            and boundary < directory,
            error,
        )
        src.seek(directory)
        records = src.read(directory_size)
        pos = 0
        for member in payload:
            require(pos + 46 <= len(records) and records[pos : pos + 4] == b"PK\x01\x02", error)
            require(struct.unpack_from("<I", records, pos + 42)[0] == member.header_offset, error)
            pos += 46 + sum(struct.unpack_from("<HHH", records, pos + 28))
        require(records[pos : pos + 4] == b"PK\x01\x02", error)
        struct.pack_into("<HHII", end, 8, n, n, pos, boundary)
        src.seek(0)
        with output.open("xb") as dest:
            left = boundary
            while left:
                block = src.read(min(1 << 20, left))
                require(block, error)
                dest.write(block)
                left -= len(block)
            dest.write(records[:pos])
            dest.write(end)
    with zipfile.ZipFile(output) as copy:
        require(copy.namelist() == [m.filename for m in payload] and copy.testzip() is None, error)


def prepare(args, snapshot=None, checked=None):
    """Stage a neutral Payload for an interactive signer. Never install or collect credentials."""
    require(
        not args.offline or (args.device == args.bundle == "auto" and not args.upgrade),
        "离线准备不会检查设备或执行升级，请移除设备和升级参数。",
    )
    result = {
        "transport": "companion",
        "extensions": 2,
        "appIDs": 3,
        "deviceChecked": not args.offline,
        "signed": False,
        "installed": False,
    }
    device = None
    if not args.offline:
        device = snapshot.target if snapshot else dc.select_target(args.device)
        snap = snapshot or dc.inspect_device(device, args.bundle, args.usb)
        result.update(snap.summary())
        if result["iDeckInstalls"]:
            require(args.upgrade, "已有 GLaDiOS，请先执行 probe 核对原账号、安装通道和备份，续签时加 --upgrade。")
            _, existing = snap.resolve(args.bundle)
            require(existing and existing.entitlements, "当前安装身份无法核实，请保留原安装。")
            require(
                not existing.embedded and PACKET not in existing.entitlements.get(VPN, []),
                "原版使用内置 VPN。图形签名会失去该通道，请沿用原开发签名路线。",
            )
            require(
                not any(existing.entitlements.get(k) for k in MEMORY) or args.allow_reduced,
                "第三方签名无法预先保证原有内存权限。保留原签名，或在确认影响后使用 --allow-reduced。",
            )
            dc.paired_request(device, dc.paired_process, existing.bundle)
            result["originalSignerRequired"] = True
        else:
            require(not args.upgrade and args.bundle == "auto", "未找到原安装，请检查设备。")
    data, size, minimum = checked or inspect_universal(args.source, args.sha256, device)
    requested = data.get("IDeckSigningRequest") == PERSONAL_REQUEST
    result.update(
        accountType="unknown",
        signingProfile="personal" if requested else "legacy",
        memoryLimitRequested=requested,
        memoryStatus="requested" if requested else "not-declared",
        packageBuild=data["IDeckBuild"],
        payloadMiB=size,
        minimumOS=data["MinimumOSVersion"],
        allHelpersMinimumOS=".".join(map(str, minimum)),
        next="keep-both-extensions",
    )
    if device:
        require(snap.available is None or size << 20 <= snap.available, "设备空间小于应用解压大小。")
        result["helpersMeetOS"] = dc.version(device.os_version) >= minimum
    if args.out:
        out = args.out
        require(
            out.suffix.lower() == ".ipa" and not out.exists() and not out.is_symlink(),
            "请指定未使用的本地 .ipa 输出路径。",
        )
        out.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
            copy = Path(tmp) / "local.ipa"
            companion_copy(args.source, copy)
            result["preparedSHA256"] = digest(copy)
            _publish(copy, out)
    return result


def validate_upgrade(old, new, embedded, allow_reduced=False):
    require(
        old.get("application-identifier")
        and old.get("com.apple.developer.team-identifier")
        and old.get("keychain-access-groups"),
        "缺少原应用的身份信息。请用 --previous-app 提供原签名应用副本。",
    )
    for key in ("application-identifier", "com.apple.developer.team-identifier", "keychain-access-groups"):
        require(old.get(key) == new.get(key), "签名团队、应用标识前缀或钥匙串组发生变化，已停止。")
    lost = [k for k in MEMORY if old.get(k) is True and new.get(k) is not True]
    if PACKET in old.get(VPN, []) and not embedded:
        lost.append(VPN)
    require(
        not lost or allow_reduced,
        "升级会失去内存或内置 VPN 权限。保留原授权，或经用户确认后显式添加 --allow-reduced。",
    )
    return lost


def require_memory(granted, allow_reduced):
    require(granted is True or allow_reduced,
            "主程序未获提高内存上限的权限。请先用原团队申请并保留 Increased Memory Limit。"
            "只有本人明确同意使用系统默认上限时才可加 --allow-reduced。")


def previous_grants(existing, previous):
    if previous:
        require(existing is not None, "未在目标设备找到要核对的原安装。请用 probe 确认目标。")
        require(previous.is_dir() and previous.suffix == ".app", "需要原签名 .app 目录。")
        if not WINDOWS:
            call("codesign", "--verify", "--deep", "--strict", previous)
        data = read(previous / "Info.plist")
        require(
            data.get("CFBundleIdentifier") == existing.bundle
            and data.get("CFBundleDisplayName") in dc.DISPLAY_NAMES
            and (not existing.build or data.get("IDeckBuild") == existing.build),
            "回退包与现有应用不匹配。",
        )
        backup = win.signed(previous)[0] if WINDOWS else signed(previous)
        if existing.entitlements:
            validate_upgrade(existing.entitlements, backup, PACKET in backup.get(VPN, []))
        return backup
    return existing.entitlements if existing else {}


def signing_certificate(path):
    """Match the public leaf certificate actually used, even on multi-user teams."""
    with tempfile.TemporaryDirectory() as tmp:
        call("codesign", "-d", "--extract-certificates=" + str(Path(tmp) / "cert"), path)
        leaf = Path(tmp) / "cert0"
        require(leaf.is_file(), "签名中缺少开发证书。")
        return hashlib.sha1(leaf.read_bytes()).hexdigest().upper()


def prepared(app, device, bid):
    """Verify the locally signed package, including each helper's device coverage."""
    if not WINDOWS:
        call("codesign", "--verify", "--deep", "--strict", app)
    meta = read(app / "Info.plist")
    require(meta["CFBundleIdentifier"] == bid and bid != BASE, "安装包必须先按本人的 Bundle ID 签名。")
    native = meta.get("IDeckManagedJIT") is True
    expected = {f for f in EXTENSIONS if f != TUNNEL or native}
    require({p.name for p in (app / "PlugIns").glob("*.appex")} == expected, "扩展列表与签名方案不符。")
    team = None
    host_grants = None
    cert = None
    for path, suffix in [(app, "")] + [(app / "PlugIns" / f, EXTENSIONS[f]) for f in sorted(expected)]:
        target = bid + suffix
        require(read(path / "Info.plist").get("CFBundleIdentifier") == target, "扩展标识不匹配。")
        profile_path = path / "embedded.mobileprovision"
        if WINDOWS:
            grant, key = win.signed(path)
            payload = win.profile(profile_path)
        else:
            grant = signed(path)
            key = signing_certificate(path)
            payload = plistlib.loads(call("security", "cms", "-D", "-i", profile_path))
        require(cert is None or cert == key, "主程序和扩展使用的开发证书不同。")
        cert = key
        if not suffix:
            host_grants = grant
        profile = Profile.from_payload(path, payload, device.udid, {key})
        require(profile and profile.match(target), "描述文件无效、过期或不包含目标设备。")
        if team is None:
            team = (profile.team, profile.prefix)
        require((profile.team, profile.prefix) == team, "主应用和扩展的签名团队或前缀不一致。")
        expected_grants = profile.grants(
            target, provider=native and (not suffix or path.name == TUNNEL), main=not suffix
        )
        require(grant == expected_grants, "签名权限与本机部署方案不符。请使用 sign 的本地输出。")
    return host_grants, native


def installation_result(previous, current, build):
    require(
        current and (not current.build or current.build == build),
        "安装后未能核实目标，请先 probe 检查，不要重复安装。",
    )
    # Xcode may only provide the upstream CFBundleVersion, identical for
    # successive GLaDiOS builds. An old app already satisfied that query.
    changed = bool(current.build and (not previous or (previous.build and previous.build != build)))
    return {
        "commandCompleted": True,
        "installed": True if changed else None,
        "upgrade": bool(previous),
        "packageBuild": build,
        "installedBuild": current.build or None,
        "buildChangeVerified": changed,
        "launchChecked": False,
        "next": "verify",
    }


def install(args, snap, bid, existing):
    device = snap.target
    require(bool(existing) == args.upgrade, "覆盖安装必须明确指定 --upgrade。新装请移除该参数。")
    require(device.developer == "enabled", "请在设备上启用开发者模式并完成系统提示。")
    require(
        existing or not any(a.name in dc.DISPLAY_NAMES for a in snap.apps),
        "已存在不同标识的 GLaDiOS。请核实原安装，不要无意中新建空容器。",
    )
    old = previous_grants(existing, args.previous_app)
    require(args.source and args.source.is_file() and args.sha256, "安装需要本地签名 IPA 和对应 SHA-256。")
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        archive = folder / "local.ipa"
        shutil.copyfile(args.source, archive)
        meta, size = package_info(archive, args.sha256, device)
        require(snap.available is None or (size << 20) <= snap.available, "设备空间小于应用解压大小。")
        with zipfile.ZipFile(archive) as z:
            require(
                all(
                    f.filename == "Payload/" or f.filename.startswith("Payload/Madeira.app/")
                    for f in z.infolist()
                ),
                "请用 sign 生成的本机签名 IPA。",
            )
        app = unpack(archive, folder, False)
        grants, native = prepared(app, device, bid)
        require_memory(grants.get(MEMORY[0]), args.allow_reduced)
        if existing:
            validate_upgrade(old, grants, native, args.allow_reduced)
        latest = dc.inspect_device(device, bid, args.usb)
        require(latest.resolve(bid)[1] == existing, "目标安装已变化，重新检查。")
        if existing and args.usb:
            dc.paired_request(device, dc.paired_process, bid)
        elif existing:
            dc.require_idle(device.identifier)
        if args.usb:
            dc.paired_request(device, dc.paired_install, archive, timeout=220)
        else:
            dc.control("device", "install", "app", "--device", device.identifier, app, timeout=210)
        current = dc.inspect_device(device, bid, args.usb).resolve(bid)[1]
        return installation_result(existing, current, meta["IDeckBuild"])


def compare_report(runtime, expected):
    require(
        isinstance(expected, dict)
        and expected.get("action") == "sign"
        and isinstance(expected.get("signedSHA256"), str)
        and re.fullmatch("[0-9a-f]{64}", expected["signedSHA256"]),
        "需要本次 sign 输出的 JSON 文件。",
    )
    require(runtime["build"] == expected.get("packageBuild"), "新回执的构建号与本次签名不一致。")
    for key in ("transport", "memoryLimit", "extendedVA", "debugMemory"):
        if key == "debugMemory" and (key not in expected or key not in runtime and not expected[key]):
            continue
        require(runtime.get(key) == expected.get(key), "回读的签名能力不匹配，检查 " + key + "。")
    require(runtime.get("usbPanelMatches") is not False, "回读与 USB 面板数据不同，请检查目标显示器。")
    if expected.get("panel"):
        require(runtime["panel"] == expected["panel"], "签名与验收时的面板数据不同，请核实目标。")


def profile_dirs(args):
    if args.profiles:
        return args.profiles
    if WINDOWS:
        return [Path(os.environ[k]) / name for k, name in (
            ("LOCALAPPDATA", "GLaDiOS/Profiles"), ("LOCALAPPDATA", "iDeck/Profiles"), ("APPDATA", "Apple Computer/MobileDevice/Provisioning Profiles"),
        ) if os.environ.get(k) and Path(os.environ[k]).is_absolute()]
    return [Path.home() / where for where in (
        "Library/Developer/Xcode/UserData/Provisioning Profiles", "Library/MobileDevice/Provisioning Profiles",
    )]


def auto_bundle(profiles, team):
    # Never assume that an unrelated wildcard, or a random profile in
    # Xcode's cache, belongs to GLaDiOS. Match both explicit helper IDs.
    pairs = set()
    for p in profiles:
        if (team and p.team != team) or not p.bundle.endswith(".JITHelper"):
            continue
        bid = p.bundle.removesuffix(".JITHelper")
        if bid == BASE or not dc.valid_bundle(bid):
            continue
        if any(q.bundle == bid + ".MemoryHost" and q.team == p.team and q.prefix == p.prefix
               and p.identities & q.identities for q in profiles):
            pairs.add((bid, p.team))
    require(len(pairs) <= 1, "找到多套 GLaDiOS 标识。请在本机用 --team 或 --bundle 指定目标。")
    return next(iter(pairs), (None, team))


def personal_profiles(profiles, team):
    """A companion configuration alone is not evidence of a Personal Team."""
    candidates = set()
    paid = {p.team for p in profiles if p.account == "developer"}
    if not WINDOWS:
        import xcode_profiles
        candidates, other = xcode_profiles.team_hints()
        paid.update(other)
    require(not team or team not in paid, "该团队已有开发者授权记录。要求普通账号时不能使用这个团队。")
    personal = [p for p in profiles if p.account == "personal" and p.team not in paid
                and (not team or p.team == team)]
    verified = {p.team for p in personal}
    candidates = (candidates | verified) - paid
    teams = verified or candidates
    if not team and len(teams) == 1:
        team = next(iter(teams))
    return personal, team, candidates


def personal_next(bid, team, candidates, existing, old, upgrade):
    if existing and not old:
        return "provide-previous-app"
    if WINDOWS:
        return "use-original-signer" if existing else "use-personal-signer"
    if team not in candidates:
        return "use-original-signer" if existing else "select-personal-team"
    import xcode_profiles
    if bid and bid != xcode_profiles.managed_bundle(team):
        return "use-original-signer"
    if existing and not upgrade:
        return "confirm-upgrade-and-backup"
    return "provision-personal"


def verification(runtime, requested):
    result = {
        "runtime": runtime,
        "helpersPresent": True if runtime.get("jitHelper") and runtime.get("memoryHost") else None,
        "memoryStatus": "granted" if runtime["memoryLimit"] else (
            "request-not-granted" if requested else "standard-limit"
        ),
        "next": "check-jit" if runtime["memoryLimit"] else "review-memory-signing",
    }
    if not runtime["memoryLimit"]:
        result["memoryAction"] = {
            True: "描述文件已允许提高内存上限。请检查原签名工具是否给主程序保留了该权限。",
            False: "描述文件没有提高内存上限的权限。请用原团队为主程序申请新的描述文件。",
            None: "无法确定描述文件授权。请分别核对主程序的描述文件和实际签名。",
        }[runtime.get("profileMemoryLimit")]
    return result


def existing_memory_plan(profiles, bid, team, old, mode):
    """Reuse a matching local set before asking Xcode to touch any ID."""
    try:
        plan = choose(profiles, bid, mode, team, previous=old)
        host = plan.profiles[""]
        if old:
            validate_upgrade(old, host.grants(bid, provider=plan.native, main=True), plan.native)
        return plan if host.memory()[0] else None
    except Problem:
        return None


def interactive_install(args, snap, checked):
    """Prepare once and bind the follow-up verification to this first install."""
    ready = argparse.Namespace(**vars(args), offline=False,
                               out=args.stage / "GLaDiOS-for-signing.ipa" if args.stage else None)
    if args.stage:
        args.stage.mkdir(mode=0o700, parents=True)
    info = prepare(ready, snap, checked)
    if args.personal_only:
        info["requiredAccount"] = "personal"
    if args.stage:
        save_report(args.stage, {"action": "prepare", **info}, snap.target)
    return dict(info, route="external", next="interactive-sign" if args.stage else "prepare",
                canProvisionWithXcode=not WINDOWS)


def wait_for_new_install(target, args, snap):
    """Wait for a first install by another signer on this one device. Never repeat a write."""
    require(1 <= args.wait <= 900 and args.prepared_report and not args.manual and args.bundle == "auto",
            "--wait 仅用于首次交互签名，需传入 --prepared-report，等待 1 至 900 秒。")
    ref = json.loads(args.prepared_report.read_bytes())
    require(isinstance(ref, dict) and ref.get("action") == "prepare" and ref.get("deviceChecked") is True
            and ref.get("iDeckInstalls") == 0 and ref.get("packageBuild")
            and ref.get("product") == target.product and ref.get("system") == target.os_version
            and ref.get("targetCheck") == target_check(target, ref.get("salt", "")),
            "需要同一设备首次安装的 auto 接线准备报告。")
    deadline = time.monotonic() + args.wait
    while not snap.summary()["iDeckInstalls"]:
        remaining = deadline - time.monotonic()
        require(remaining > 0, "尚未检测到 GLaDiOS。请完成签名或稍后只重试 verify。")
        time.sleep(min(3, remaining))
        snap = dc.inspect_device(target, "auto", args.usb)
    _, installed = snap.resolve("auto")
    require(not installed.build or installed.build == ref["packageBuild"], "检测到不同版本，未启动。")
    return snap


def automatic(args, workspace):
    """Resolve one device and one matching identity, then reuse the strict sign/install paths."""
    require(not args.install or args.stage, "自动安装需要新的 --stage 目录。")
    require(not args.provision or (not WINDOWS and args.stage), "仅 Mac 可在指定 --stage 后使用 Xcode 申请描述文件。")
    require(not args.stage or not os.path.lexists(args.stage), "请使用尚不存在的私有 --stage 目录。")
    require(args.wait_device is None or (1 <= args.wait_device <= 900 and args.device == "auto" and not args.stage),
            "--wait-device 仅用于只读预检，请使用默认 USB 选择，等待 1 至 900 秒。")
    require(not args.personal_only or args.mode != "embedded", "普通团队不能使用内置 VPN 通道。")
    require(not args.repair_memory or not args.allow_reduced, "修复内存权限不能使用 --allow-reduced。")
    data, size, minimum = inspect_universal(args.source, args.sha256)
    device = dc.select_target(args.device, args.wait_device or 0)
    snap = dc.inspect_device(device, args.bundle, args.usb)
    result = dict(snap.summary(), packageBuild=data["IDeckBuild"], payloadMiB=size,
                  minimumOS=data["MinimumOSVersion"], allHelpersMinimumOS=".".join(map(str, minimum)),
                  helpersMeetOS=dc.version(device.os_version) >= minimum, signed=False, installed=False)
    require(dc.version(device.os_version) >= dc.version(data["MinimumOSVersion"]), "设备系统版本低于 IPA 的最低要求。")
    require(snap.available is None or (size << 20) <= snap.available, "设备空间小于应用解压大小。")
    existing, bid = None, None
    if result["iDeckInstalls"] or args.bundle != "auto":
        bid, existing = snap.resolve(args.bundle)
        require(existing or not result["iDeckInstalls"], "已有不同标识的 GLaDiOS，请核实原安装。")
        if existing and existing.build:
            result["sameBuild"] = existing.build == data["IDeckBuild"]
    if args.repair_memory:
        require(existing, "内存修复只适用于已有的 GLaDiOS，不会执行首次安装。")
        if not existing.entitlements or not existing.build:
            return dict(result, next="inspect-installed-signature",
                        memoryAction="请用已配对的 USB 环境读取原签名和构建号，不会覆盖未知安装。")
        if existing.entitlements.get(MEMORY[0]) is True:
            return dict(result, next="verify-installed", memoryStatus="installed-grant",
                        memoryAction="当前安装已有内存授权。只需验收，无需重签。")
        require(result["sameBuild"], "内存修复需要原安装同一构建的通用包，请勿用其他版本覆盖。")
        require(not args.previous_app, "内存修复以设备实际签名为准，请移除 --previous-app。")
        native = PACKET in (existing.entitlements.get(VPN) or ())
        require(existing.embedded is None or existing.embedded == native, "原安装的 VPN 配置与签名不符。")
        mode = "embedded" if native else "companion"
        require(args.mode in ("auto", mode), "修复内存权限时请保留原 VPN 通道。")
        args.mode = mode
    if existing and not args.upgrade and args.stage:
        return dict(result, next="confirm-upgrade-and-backup")
    require(not args.upgrade or existing, "无法确认原安装，停止升级。")
    # A first-time interactive signer may need to install before iOS offers
    # Developer Mode. Only gate actions that use developer services here.
    if args.provision:
        require(device.developer == "enabled", "请先在设备上开启开发者模式并完成信任，再申请签名。")
    old = previous_grants(existing, args.previous_app)
    team = args.team or old.get("com.apple.developer.team-identifier")
    require(not team or not old or team == old.get("com.apple.developer.team-identifier"), "请使用原签名团队。")
    dirs = profile_dirs(args)
    has_files = any(folder.is_dir() and any(folder.glob("*.mobileprovision")) for folder in dirs)
    profiles = discover(dirs, None if args.personal_only else bid, device.udid, optional=True) if has_files else []
    if args.personal_only:
        result["requiredAccount"] = "personal"
        require(not any(old.get(k) is True for k in MEMORY[1:]) and PACKET not in (old.get(VPN) or ()),
                "原安装含开发者专属能力，普通账号不能覆盖这个安装。")
        profiles, team, personal_teams = personal_profiles(profiles, team)
    if not bid:
        bid, team = auto_bundle(profiles, team)
    selected = None
    # Permission to register during first setup does not require a network
    # request if a complete personal grant is already available locally.
    if args.provision and args.personal_only and not existing and bid and not args.profiles:
        selected = existing_memory_plan(profiles, bid, team, old, args.mode)
    if args.repair_memory:
        require(team and old.get("application-identifier") and old.get("keychain-access-groups"),
                "原安装身份不完整，无法确认同一签名团队和钥匙串组。")
        selected = existing_memory_plan(profiles, bid, team, old, args.mode)
        if not selected:
            import xcode_profiles
            managed = (not WINDOWS and not args.profiles and bid == xcode_profiles.managed_bundle(team)
                       and old["application-identifier"] == team + "." + bid
                       and old["keychain-access-groups"] == [team + "." + bid])
            if not managed:
                return dict(result, next="use-original-signer", canProvisionWithXcode=False,
                            memoryAction="请用原签名工具核对主程序授权和两个助手，保留原安装。")
            if not args.provision:
                return dict(result, next="refresh-memory-profile", canProvisionWithXcode=True,
                            memoryAction="请确认备份并取得授权，用 --upgrade --stage 和 --provision 补齐原团队授权。")
    if args.provision and not selected:
        import xcode_profiles
        require(not args.profiles, "Xcode 自动申请与指定描述文件目录不能同时使用。")
        require(not existing or old, "无法核对原签名，不能自动更新描述文件。")
        require(args.mode != "companion" or PACKET not in (old.get(VPN) or ()),
                "不能通过自动申请降低原版内置 VPN 权限。")
        if args.personal_only:
            require(team in personal_teams,
                    "缺少个人团队依据。请在 Xcode 选定 Personal Team 后重新预检，不会使用默认开发团队。")
        bid, team, profiles = xcode_profiles.obtain(workspace, args.mode, device, bid, team, profiles, old,
                                                   discover, personal_only=args.personal_only,
                                                   repair_memory=args.repair_memory)
    if args.personal_only and (not bid or not all(
            any(p.match(bid + suffix) for p in profiles) for suffix in ("", ".JITHelper", ".MemoryHost"))):
        step = personal_next(bid, team, personal_teams, existing, old, args.upgrade)
        if (step == "use-personal-signer" and args.stage and not args.team and not args.profiles
                and args.bundle == "auto" and data.get("IDeckSigningRequest") == PERSONAL_REQUEST):
            return interactive_install(args, snap, (data, size, minimum))
        return dict(result, accountType="unknown", accountEvidence="no-matching-personal-profile",
                    canProvisionWithXcode=not WINDOWS, appIDs=3, next=step)
    if not bid or not profiles:
        require(not (args.profiles or args.team or args.previous_app or args.mode == "embedded"
                     or args.bundle != "auto" or args.provision),
                "指定签名材料无法匹配，核对团队、设备及两个助手。未切换签名工具。")
        if existing:
            return dict(result, next="use-original-signer", accountType="unknown")
        return interactive_install(args, snap, (data, size, minimum))
    require(bid != BASE, "不能使用通用包的占位标识。")
    if not existing:
        # USB auto discovery filters on display name. Requery the exact ID
        # before signing, including newly provisioned IDs.
        snap = dc.inspect_device(device, bid, args.usb)
        require(not snap.resolve(bid)[1] and not snap.summary()["iDeckInstalls"], "安装状态变化，请重新检查。")
    selected = selected or choose(profiles, bid, args.mode, team, previous=old)
    require(not args.personal_only or all(p.account == "personal" for p in selected.profiles.values()),
            "主程序或助手缺少个人团队签发证据，未签名。")
    result.update(selected.report(), route="windows-store" if WINDOWS else "xcode")
    if existing:
        if not old:
            return dict(result, next="provide-previous-app")
        new = selected.profiles[""].grants(bid, provider=selected.native, main=True)
        result["capabilitiesLost"] = validate_upgrade(old, new, selected.native, allow_reduced=True)
        if result["capabilitiesLost"] and not args.allow_reduced:
            return dict(result, next="review-capabilities-lost")
    if not result["memoryLimit"] and not args.allow_reduced:
        import xcode_profiles
        managed = (not WINDOWS and not args.profiles
                   and bid == xcode_profiles.managed_bundle(selected.profiles[""].team))
        return dict(result, next="refresh-memory-profile", canProvisionWithXcode=managed,
                    memoryAction=("请在本人授权后用原团队和 --provision 申请主程序提高内存上限。"
                                  if managed else "请在原签名工具中为主程序申请并保留 Increased Memory Limit。"))
    if args.install and device.developer != "enabled":
        return dict(result, next="enable-developer-mode")
    if not args.stage:
        return dict(result, next="confirm-upgrade-and-backup" if existing and not args.upgrade else "sign")
    args.stage.mkdir(mode=0o700, parents=True)
    output = args.stage / "GLaDiOS-signed.ipa"
    ipa_plan(args.source, selected, bid, output)
    result.update(signed=True, signedSHA256=digest(output), next="install")
    report = {"action": "sign", **result}
    save_report(args.stage, report, device)
    if not args.install:
        return result
    local = argparse.Namespace(**{**vars(args), "source": output, "sha256": result["signedSHA256"]})
    result.update(install(local, snap, bid, existing))
    try:
        updated = dc.inspect_device(device, bid, args.usb)
        app = updated.resolve(bid)[1]
        require(app, "暂未找到目标应用。")
        runtime = dc.verify(updated, app, args.usb, wait_trust=args.wait_trust)
        compare_report(runtime, report)
        result.update(verification(runtime, result["memoryLimit"]), installed=True, signedSettingsMatch=True,
                      launchChecked=True)
    except Problem as error:
        # The write may already have succeeded. Never install twice on a failed receipt.
        result.update(next="verify-only", verificationError=str(error), signedSettingsMatch=None,
                      memoryStatus="verification-pending")
        if isinstance(error, dc.LaunchSecurityError):
            result["verificationIssue"] = "trust-or-signature"
    return result


def target_check(device, salt):
    return hashlib.sha256((salt + ":" + device.udid.lower()).encode()).hexdigest()


def save_report(stage, report, device):
    salt = secrets.token_hex(16)
    with (stage / "report.json").open("x", encoding="utf-8") as file:
        json.dump(dict(report, salt=salt, targetCheck=target_check(device, salt)), file, ensure_ascii=False, indent=2)


def run(args):
    if args.action == "devices":
        return {"devices": [d.summary() for d in dc.connected()]}
    if WINDOWS or (args.action == "verify" and args.manual):
        args.usb = True
    if args.action in ("auto", "verify") and args.wait_trust is not None:
        require(1 <= args.wait_trust <= 900 and
                (args.install if args.action == "auto" else not args.manual),
                "--wait-trust 仅用于 auto --install 或自动启动的 verify，等待 1 至 900 秒。")
    require(args.device != "paired" or not args.usb, "--device paired 仅适用于 Mac 的 Xcode 通道，USB 模式请用 auto。")
    if args.action == "auto":
        with tempfile.TemporaryDirectory() as folder:
            return automatic(args, Path(folder))
    if args.action == "prepare":
        return prepare(args)
    snap = None
    existing = None
    bid = args.bundle
    udid = args.device
    result = {}
    live = (
        args.action in ("probe", "install", "verify")
        or args.device in ("auto", "paired")
        or bid == "auto"
        or args.usb
        or args.connected
        or args.previous_app
    )
    if live:
        target = dc.select_target(args.device)
        snap = dc.inspect_device(target, bid, args.usb)
        if args.action == "verify" and args.wait is not None:
            snap = wait_for_new_install(target, args, snap)
        udid = target.udid
        result.update(snap.summary())
        if args.action == "probe" and bid == "auto" and result["iDeckInstalls"] != 1:
            result["next"] = "specify-bundle" if not result["iDeckInstalls"] else "select-existing-bundle"
            return result
        bid, existing = snap.resolve(bid)
        result["existing"] = existing is not None
        if existing and existing.build and re.fullmatch("[a-z][a-z0-9]{1,11}", existing.build):
            result["installedBuild"] = existing.build
        if args.action == "probe":
            result["next"] = "review-existing" if existing else "plan-new"
            if existing and existing.profile_validated is not None:
                result["profileValidated"] = existing.profile_validated
            if existing and not result.get("installedBuild"):
                result["buildStatus"] = "unknown"
            if existing and type(existing.embedded) is bool:
                result["installedTransport"] = "embedded" if existing.embedded else "companion"
            if existing and existing.entitlements:
                caps = existing.entitlements
                result["installedGrants"] = {
                    "memoryLimit": caps.get(MEMORY[0]) is True,
                    "extendedVA": caps.get(MEMORY[1]) is True,
                    "debugMemory": caps.get(MEMORY[2]) is True,
                    "packetTunnel": PACKET in caps.get(VPN, []),
                    "development": caps.get("get-task-allow") is True,
                }
            return result
        if args.action == "verify":
            require(existing, "未找到目标 GLaDiOS。")
            path = args.signed_report or args.prepared_report
            expected = json.loads(path.read_bytes()) if path else None
            if path:
                require(isinstance(expected, dict), "验收报告格式异常。")
                if "targetCheck" in expected:
                    require(expected["targetCheck"] == target_check(target, expected.get("salt", "")),
                            "目标设备与准备或签名时不同，未启动。")
            result["runtime"] = dc.verify(snap, existing, args.usb, manual=args.manual, wait_trust=args.wait_trust)
            result["verification"] = "self-check" if args.manual else "launch"
            if args.signed_report:
                compare_report(result["runtime"], expected)
                result["signedSettingsMatch"] = True
            requested = bool(expected and expected.get("memoryLimit"))
            if args.prepared_report:
                ref = expected
                actual = result["runtime"]
                require(
                    ref.get("action") == "prepare"
                    and ref.get("packageBuild") == actual["build"]
                    and actual["transport"] == "companion",
                    "第三方安装后的构建号或通道与准备记录不同。",
                )
                require(
                    actual.get("usbPanelMatches") is not False
                    and (not ref.get("panel") or ref["panel"] == actual["panel"]),
                    "两次检查的设备面板不一致。",
                )
                requested = ref.get("memoryLimitRequested") is True
                result["preparedSettingsMatch"] = not requested or actual["memoryLimit"]
            result.update(verification(result["runtime"], requested))
            return result
        if args.action == "install":
            result.update(install(args, snap, bid, existing))
            return result
    require(dc.valid_bundle(bid), "无效的 Bundle ID。")
    old = previous_grants(existing, args.previous_app)
    team = args.team or old.get("com.apple.developer.team-identifier")
    dirs = profile_dirs(args)
    selected = choose(discover(dirs, bid, udid), bid, args.mode, team, previous=old)
    result.update(selected.report())
    if old:
        new = selected.profiles[""].grants(bid, provider=selected.native, main=True)
        lost = validate_upgrade(old, new, selected.native, allow_reduced=True)
        result["capabilitiesLost"] = lost
        require(not lost or args.action == "plan" or args.allow_reduced, "签名将减少已有权限，请先检查 plan。")
    elif existing:
        result["previousIdentity"] = "needs-previous-app-before-upgrade"
    if args.source or args.sha256 or args.action == "sign":
        data, size, minimum = inspect_universal(args.source, args.sha256, snap.target if snap else None)
        result["allHelpersMinimumOS"] = ".".join(map(str, minimum))
        if snap:
            result["helpersMeetOS"] = dc.version(snap.target.os_version) >= minimum
        result.update(packageBuild=data["IDeckBuild"], payloadMiB=size, minimumOS=data["MinimumOSVersion"])
        if snap and snap.available is not None:
            result["payloadFits"] = (size << 20) <= snap.available
    if args.action == "sign":
        require_memory(result["memoryLimit"], args.allow_reduced)
        require(args.out, "签名需要新的 --out 路径。")
        ipa_plan(args.source, selected, bid, args.out, args.diagnostics)
        result["signedSHA256"] = digest(args.out)
    return result


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for action, description in [
        ("auto", "自动匹配设备和签名。默认只读，--stage 生成文件，--install 安装并核验"),
        ("devices", "列出已连接的 iPhone、iPad，隐藏设备标识"),
        ("probe", "检查设备、已有 GLaDiOS 安装和可用授权"),
        ("prepare", "检查通用包，可选生成供第三方工具使用的待签 IPA"),
        ("plan", "核对开发签名方案，不执行安装"),
        ("sign", "用本机开发证书签名并回查，暂不安装"),
        ("install", "安装本机签名包，不启动或卸载应用"),
        ("verify", "冷启动回读，或用 --manual 验收本次自检"),
    ]:
        p = commands.add_parser(action, help=description)
        if action == "devices":
            continue
        p.add_argument(
            "--device",
            default="auto",
            help="auto 选择唯一有线设备。Mac 用 paired 重连唯一已配对真机，也可在本机指定硬件 UDID",
        )
        p.add_argument(
            "--bundle",
            default="auto",
            help="auto 沿用唯一安装。开发签名新装时指定团队持有的主程序标识",
        )
        p.add_argument("--usb", action="store_true", help="通过已配对的 USB 连接，Windows 默认启用")
        if action in ("auto", "verify"):
            p.add_argument("--wait-trust", type=int,
                           help="USB 检测到签名尚未验证时等待本人信任，单位秒，最多 900 秒")
        if action in ("auto", "prepare", "plan", "sign", "install"):
            p.add_argument(
                "--source",
                type=Path,
                required=action != "plan",
                help="install 使用已签名 IPA，其余命令使用原始通用 IPA",
            )
            p.add_argument("--sha256", required=action != "plan", help="来自可信来源的 SHA-256 校验值")
            if action != "prepare":
                p.add_argument("--previous-app", type=Path, help="升级时用于核对身份的原签名 .app 目录")
        if action in ("auto", "prepare", "sign", "install"):
            p.add_argument(
                "--allow-reduced",
                action="store_true",
                help="只在用户接受授权降低时使用",
            )
        if action in ("auto", "plan", "sign"):
            if action != "auto":
                p.add_argument("--connected", action="store_true", help="已指定设备与应用标识时仍执行真机检查")
            p.add_argument("--team")
            p.add_argument("--profiles", type=Path, action="append", help="开发描述文件目录，可多次指定")
            p.add_argument("--mode", choices=["auto", "embedded", "companion"], default="auto")
        if action == "auto":
            p.add_argument("--repair-memory", action="store_true",
                           help="只为同一构建、同一身份的已有安装补齐内存授权，保留原通道")
            p.add_argument("--wait-device", type=int, help="只读预检时等待 USB 连接及信任，单位秒，最多 900 秒")
            p.add_argument("--personal-only", action="store_true",
                           help="只接受个人团队签发的主程序和助手描述文件，不切换开发者团队")
            p.add_argument("--stage", type=Path, help="新的本机私有目录。省略时仅预检")
            p.add_argument("--install", action="store_true", help="授权安装本地签名结果并验证，不会卸载应用")
            p.add_argument("--upgrade", action="store_true", help="已核实备份，允许同身份覆盖升级")
            p.add_argument("--provision", action="store_true", help="已获授权，允许 Mac 上的 Xcode 创建或更新 App ID 和描述文件")
        if action == "sign":
            p.add_argument("--out", type=Path, required=True)
            p.add_argument("--diagnostics", action="store_true", help="记录限量的本机 JIT 诊断日志")
        if action == "prepare":
            p.add_argument("--out", type=Path, help="新的待签临时 IPA 路径，只保留主程序和两个必要助手")
            p.add_argument("--offline", action="store_true", help="仅核对和准备文件，不访问设备")
            p.add_argument("--upgrade", action="store_true", help="核实现有的外置通道版是否可续签")
        if action == "install":
            p.add_argument("--upgrade", action="store_true", help="明确要求覆盖已核对且已退出的原安装")
        if action == "verify":
            p.add_argument("--wait", type=int, help="第三方首次签名时等待安装并自动验收，单位秒，搭配 --prepared-report")
            p.add_argument(
                "--manual",
                action="store_true",
                help="通过 USB 等待「关于 GLaDiOS」中的安装自检，不重启应用",
            )
            report = p.add_mutually_exclusive_group()
            report.add_argument(
                "--signed-report",
                type=Path,
                help="与本次 sign 的 JSON 结果比对构建和权限",
            )
            report.add_argument(
                "--prepared-report", type=Path, help="与本次 prepare 的 JSON 结果核对构建和通道"
            )
    args = parser.parse_args()
    print(json.dumps({"action": args.action, **run(args)}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except Problem as ex:
        sys.exit("GLaDiOS: " + str(ex))
    except ImportError as ex:
        missing = getattr(ex, "name", None) or str(ex)
        sys.exit(f"GLaDiOS: 缺少部署依赖（{missing}）。请按部署技能检查当前 Python 环境。")
    except (
        OSError,
        KeyError,
        IndexError,
        TypeError,
        ValueError,
        zipfile.BadZipFile,
        plistlib.InvalidFileException,
        subprocess.CalledProcessError,
    ) as ex:
        sys.exit("GLaDiOS: " + type(ex).__name__ + " while checking the package, device or signing tools.")
