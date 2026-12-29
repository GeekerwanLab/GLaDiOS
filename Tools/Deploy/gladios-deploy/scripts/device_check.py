"""Scoped local device discovery. Never expose device identifiers in routine output."""

from __future__ import annotations

import asyncio
import json
import math
import re
import secrets
import subprocess
import sys
import tempfile
import time
from contextlib import suppress
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import unquote, urlsplit


# Device inventory and rollback checks must also recognize pre-rename installations.
DISPLAY_NAMES = ("GLaDiOS", "iDeck")


class Problem(Exception):
    pass


class LaunchSecurityError(Problem):
    """The OS refused the launch. The app may already be installed correctly."""


LAUNCH_DENIED = (
    "iOS 拒绝启动。请解锁设备，在「设置 › 通用 › VPN 与设备管理 › 开发者 App」核对并信任自己的签名，"
    "按系统提示完成验证后解锁设备。只重试 verify，仍被拒绝时检查签名和授权，不要重复安装。"
)


def require(value, why):
    if not value:
        raise Problem(why)


def control(*args, timeout=15):
    """CoreDevice diagnostics and JSON can contain personal identifiers."""
    with tempfile.TemporaryDirectory() as folder:
        dst = Path(folder) / "result.json"
        try:
            # Keep options before the bundle ID. A process launch can forward
            # arguments after the ID verbatim to the application.
            split = 2 if args[0] == "list" else 3
            result = subprocess.run(
                [
                    "xcrun",
                    "devicectl",
                    *args[:split],
                    "--timeout",
                    str(timeout),
                    "--json-output",
                    dst,
                    *args[split:],
                ],
                capture_output=True,
                timeout=timeout + 10,
                check=False,
            )
        except subprocess.TimeoutExpired:
            raise Problem("Xcode 设备服务超时。若刚执行安装，先检查设备上的实际版本，避免重复安装。") from None
        if result.returncode and args[:3] == ("device", "process", "launch"):
            # iOS uses this same denial for several causes. Do not report
            # "untrusted" as certain or leak the device, account, or app ID.
            detail = (result.stdout + result.stderr).lower()
            if (b"profile has not been explicitly trusted" in detail or
                    b"fbsopenapplicationerrordomain" in detail and b"for reason: security" in detail):
                raise LaunchSecurityError(LAUNCH_DENIED)
        require(
            result.returncode == 0 and dst.is_file(),
            "Xcode 设备服务无法完成操作。检查连接、解锁、信任、开发者模式和 Xcode 的设备支持。",
        )
        data = json.loads(dst.read_bytes())
        require(isinstance(data.get("result"), dict) and not data.get("error"), "Xcode 没有返回可验证的结果。")
        return data["result"]


def require_idle(identifier):
    """CoreDevice exposes NSURL objects to predicates but strings in JSON."""
    rows = control("device", "info", "processes", "--device", identifier).get("runningProcesses")
    unknown = "无法核实 GLaDiOS 是否已退出。请检查设备连接与锁屏状态。"
    require(isinstance(rows, list) and rows, unknown)
    for row in rows:
        path = row.get("executable") if isinstance(row, dict) else None
        require(isinstance(path, str) and path.startswith(("/", "file:/")), unknown)
        try:
            path = unquote(urlsplit(path).path)
        except ValueError:
            raise Problem(unknown) from None
        require(path.startswith("/") and bool(path.rstrip("/")), unknown)
        require(
            not path.rstrip("/").endswith("/Madeira.app/Madeira"),
            "检测到 GLaDiOS 正在运行。请先保护游戏、下载和同步，待退出后再试。",
        )


@dataclass(frozen=True)
class Target:
    identifier: str = field(repr=False)
    udid: str = field(repr=False)
    product: str
    os_version: str
    transport: str
    paired: bool
    developer: str

    def summary(self):
        return {
            "product": self.product,
            "system": self.os_version,
            "connection": self.transport,
            "paired": self.paired,
            "developerMode": self.developer,
        }


def targets(rows, *, include_paired_network=False):
    connected = []
    for row in rows:
        hw = row.get("hardwareProperties", {})
        link = row.get("connectionProperties", {})
        os_info = row.get("deviceProperties", {})
        if hw.get("reality") != "physical" or hw.get("deviceType") not in ("iPhone", "iPad"):
            continue
        kind = link.get("transportType")
        reconnect = include_paired_network and kind == "localNetwork" and link.get("pairingState") == "paired"
        if kind != "wired" and not reconnect and (not kind or link.get("tunnelState") != "connected"):
            continue
        connected.append(
            Target(
                row.get("identifier", ""),
                hw.get("udid", ""),
                hw.get("marketingName") or hw.get("productType", "unknown"),
                os_info.get("osVersionNumber", ""),
                kind,
                link.get("pairingState") == "paired",
                os_info.get("developerModeStatus", "unknown"),
            )
        )
    return connected


def connected():
    if sys.platform == "win32":
        return usb_run(usb_targets)
    return targets(control("list", "devices")["devices"])


async def usb_targets():
    """Enumerate only physical USB links. Do not select the Wi-Fi copy or pair implicitly."""
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.usbmux import list_devices

    found = {}
    for link in await list_devices():
        if link.connection_type != "USB" or not link.serial or link.serial in found:
            continue
        async with await create_using_usbmux(
            serial=link.serial, connection_type="USB", autopair=False
        ) as client:
            product = client.product_type or ""
            if not re.fullmatch(r"(iPad|iPhone)\d+,\d+", product):
                continue
            developer = "unknown"
            if client.paired:
                with suppress(*usb_errors()):
                    enabled = await client.get_value(
                        domain="com.apple.security.mac.amfi", key="DeveloperModeStatus"
                    )
                    if type(enabled) is bool:
                        developer = "enabled" if enabled else "disabled"
            found[link.serial] = Target(
                link.serial, link.serial, product, client.product_version, "wired", client.paired, developer
            )
    return list(found.values())


def select(items, selector):
    require(items, "未发现 iPhone 或 iPad。请用支持数据传输的线缆连接设备，解锁并确认信任。")
    if selector == "auto":
        matches = [d for d in items if d.transport == "wired"]
    else:
        matches = [
            d for d in items if selector and selector.casefold() in (d.udid.casefold(), d.identifier.casefold())
        ]
    require(len(matches) == 1, "需要唯一目标。只连接一台 USB 真机，或在本机用 --device 指定目标 UDID。")
    device = matches[0]
    require(
        device.identifier and device.udid and device.paired, "请解锁目标设备，在本机完成信任配对，再重新检查。"
    )
    return device


def paired_target():
    """Ask CoreDevice to refresh one known physical device, never to create a new pairing."""
    rows = control("list", "devices")["devices"]
    candidates = targets(rows, include_paired_network=True)
    require(len(candidates) == 1, "没有唯一可用的已配对真机。请用数据线连接目标，再用默认方式检查。")
    candidate = candidates[0]
    require(candidate.paired and candidate.udid and candidate.identifier
            and candidate.transport in ("wired", "localNetwork"), "请先用数据线连接并确认信任。")
    details = control("device", "info", "details", "--device", candidate.identifier, timeout=12)
    target = select(targets([details]), candidate.udid)
    require(target.identifier == candidate.identifier and target.udid == candidate.udid,
            "重连后设备身份有变化，请检查目标。")
    return target


def select_target(selector, wait=0):
    if selector == "paired":
        return paired_target()
    deadline = time.monotonic() + wait
    while True:
        items = connected()
        if not wait:
            return select(items, selector)
        wired = [d for d in items if d.transport == "wired"]
        require(len(wired) <= 1, "有多台接线真机，请仅保留目标设备。")
        if wired and wired[0].paired:
            return select(wired, "auto")
        remaining = deadline - time.monotonic()
        require(remaining > 0, "尚未检测到唯一受信任的 USB 真机，请解锁设备、接线并确认信任。")
        time.sleep(min(2, remaining))


@dataclass
class Installed:
    bundle: str = field(repr=False)
    name: str
    build: str = ""
    entitlements: dict = field(default_factory=dict, repr=False)
    embedded: bool | None = None
    profile_validated: bool | None = field(default=None, compare=False)


@dataclass
class Snapshot:
    target: Target
    apps: list
    panel: tuple | None = None
    available: int | None = None

    def summary(self):
        summary = self.target.summary()
        summary["gladiosInstalls"] = sum(app.name in DISPLAY_NAMES for app in self.apps)
        summary["iDeckInstalls"] = summary["gladiosInstalls"]  # version 1 report field
        summary["displaySource"] = "paired-usb" if self.panel else "read-on-launch"
        if self.panel:
            w, h = self.panel
            divisor = math.gcd(w, h)
            summary.update(panel=f"{w}x{h}", aspect=f"{w // divisor}:{h // divisor}")
        if self.available is not None:
            summary["availableMiB"] = self.available >> 20
        return summary

    def resolve(self, bundle):
        if bundle == "auto":
            matches = [a for a in self.apps if a.name in DISPLAY_NAMES]
            require(len(matches) == 1, "未找到唯一的 GLaDiOS。新装请指定可用的 --bundle，升级请核实原标识。")
            bundle = matches[0].bundle
        require(valid_bundle(bundle), "请指定有效的 Bundle ID。")
        existing = [a for a in self.apps if a.bundle == bundle]
        require(
            len(existing) <= 1 and all(a.name in DISPLAY_NAMES for a in existing),
            "目标标识被其他应用占用，请在本机核实。",
        )
        return bundle, existing[0] if existing else None


def valid_bundle(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", value))


def dimensions(w, h):
    if type(w) is not int or type(h) is not int:
        return None
    w, h = max(w, h), min(w, h)
    return (w, h) if 640 <= w <= 16384 and 360 <= h <= w <= 3 * h else None


def usb_errors():
    # Keep the optional package out of offline signing and host-only tests.
    errors = (OSError, asyncio.TimeoutError, ValueError, AttributeError, TypeError, ImportError)
    try:
        from pymobiledevice3.exceptions import PyMobileDevice3Exception
    except ImportError:
        return errors
    # DTX failures inherit directly from Exception in pymobiledevice3
    # 11.15.5. Their raw messages may include the user's signed bundle ID.
    errors += (PyMobileDevice3Exception,)
    try:
        from pymobiledevice3.dtx.exceptions import DTXNSCodingError, DTXNsError, DTXProtocolError
    except ImportError:
        return errors
    return (*errors, DTXNSCodingError, DTXNsError, DTXProtocolError)


async def paired_usb(device, bundle):
    # Windows and the optional Mac fast path use the same read-only inventory.
    # The device is selected by hardware ID. Do not initiate pairing here.
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.installation_proxy import InstallationProxyService

    async with await create_using_usbmux(serial=device.udid, connection_type="USB", autopair=False) as client:
        require(client.paired, "USB 设备还未信任这台电脑。")
        async with InstallationProxyService(client) as service:
            fields = ["CFBundleIdentifier", "CFBundleDisplayName"]
            result = await service.lookup({"ApplicationType": "User", "ReturnAttributes": fields})
            require(isinstance(result, dict), "无法核对已安装的应用。")
            candidates = [
                k for k, v in result.items() if v.get("CFBundleDisplayName") in DISPLAY_NAMES or k == bundle
            ]
            apps = []
            if candidates:
                info = await service.get_apps(bundle_identifiers=candidates)
                require(set(info) == set(candidates), "设备上的安装状态已变化，请重新检查。")
                for key, value in info.items():
                    apps.append(
                        Installed(
                            key,
                            value.get("CFBundleDisplayName", ""),
                            value.get("IDeckBuild", ""),
                            value.get("Entitlements", {}),
                            value.get("IDeckManagedJIT"),
                            value.get("ProfileValidated") if type(value.get("ProfileValidated")) is bool else None,
                        )
                    )
        snap = Snapshot(device, apps)
        # Independent optional fields. Missing screen metadata must not
        # hide the available space or prevent measurement at launch.
        with suppress(*usb_errors()):
            w = await client.get_value(domain="com.apple.mobile.iTunes", key="ScreenWidth")
            h = await client.get_value(domain="com.apple.mobile.iTunes", key="ScreenHeight")
            snap.panel = dimensions(w, h)
        with suppress(*usb_errors()):
            space = await client.get_value(domain="com.apple.disk_usage", key="AmountDataAvailable")
            if type(space) is int and space >= 0:
                snap.available = space
        return snap


def inspect_device(device, bundle, usb=False):
    require(bundle == "auto" or valid_bundle(bundle), "无效的 Bundle ID。")
    if usb:
        return paired_request(device, paired_usb, bundle)
    if device.transport == "wired":
        with suppress(*usb_errors()):
            return asyncio.run(asyncio.wait_for(paired_usb(device, bundle), 12))
    predicate = " OR ".join(f"name == '{name}'" for name in DISPLAY_NAMES)
    if bundle != "auto":
        predicate += " OR bundleIdentifier == '" + bundle + "'"
    rows = control("device", "info", "apps", "--device", device.identifier, "--filter", predicate)["apps"]
    apps = [Installed(row["bundleIdentifier"], row.get("name", "")) for row in rows]
    return Snapshot(device, apps)


def version(text):
    require(isinstance(text, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", text), "无法确认系统版本。")
    return tuple(int(n) for n in (text.split(".") + ["0", "0"])[:3])


def validate_report(data, nonce, expected_panel=None):
    require(data.get("schema") == 1 and data.get("check") == nonce, "设备回执与本次启动不匹配。")

    def read_size(key):
        value = data.get(key)
        require(
            isinstance(value, str) and re.fullmatch(r"\d{3,5}x\d{3,5}", value, re.ASCII),
            "设备回执缺少有效尺寸。",
        )
        return tuple(map(int, value.split("x")))

    panel = read_size("panel")
    require(dimensions(*panel) == panel, "设备回执面板尺寸异常。")
    w, h = read_size("newGameDefault")
    x, y = read_size("desktopBase")
    require(640 <= x <= 3840 and 360 <= y <= 2160, "桌面基础尺寸异常。")
    require(
        640 <= w <= min(3840, panel[0])
        and 360 <= h <= min(2160, panel[1])
        and w % 2 == h % 2 == 0
        and abs(w * panel[1] / (h * panel[0]) - 1) < 0.005,
        "默认分辨率与面板比例不符。",
    )
    require(
        data.get("transport") in ("embedded", "companion")
        and isinstance(data.get("build"), str)
        and re.fullmatch(r"[a-z][a-z0-9]{1,11}", data["build"]),
        "部署版本或 JIT 路径异常。",
    )
    for k in ("refreshHz", "memoryMiB"):
        require(type(data.get(k)) is int and 0 < data[k] <= 1048576, "缺少设备能力信息。")
    for k in ("memoryLimit", "extendedVA", "temporalFX", "spatialFX"):
        require(type(data.get(k)) is bool, "缺少授权或图形能力信息。")
    keys = (
        "build",
        "panel",
        "newGameDefault",
        "desktopBase",
        "refreshHz",
        "memoryMiB",
        "temporalFX",
        "spatialFX",
        "memoryLimit",
        "extendedVA",
        "transport",
    )
    result = {k: data[k] for k in keys}
    if "profileMemoryLimit" in data:
        require(type(data["profileMemoryLimit"]) is bool, "主程序描述文件内存授权回执异常。")
        result["profileMemoryLimit"] = data["profileMemoryLimit"]
    if "debugMemory" in data:
        require(type(data["debugMemory"]) is bool, "调试内存授权回执异常。")
        result["debugMemory"] = data["debugMemory"]
    if "processLimitMiB" in data:
        limit = data["processLimitMiB"]
        require(type(limit) is int and 0 < limit <= data["memoryMiB"], "进程内存上限回执异常。")
        result["processLimitMiB"] = limit
    if "frameGenerationFX" in data:
        require(type(data["frameGenerationFX"]) is bool, "MetalFX 帧生成回执异常。")
        result["frameGenerationFX"] = data["frameGenerationFX"]
    helpers = ("jitHelper", "memoryHost", "packetTunnel")
    if any(k in data for k in helpers):
        require(all(type(data.get(k)) is bool for k in helpers), "扩展回执不完整。")
        require(data["jitHelper"], "JIT 助手缺失或标识异常。重签时保留 MadeiraJITHelper 扩展。")
        require(data["memoryHost"], "内存助手缺失或标识异常。重签时保留 MadeiraMemoryHost 扩展。")
        require(data["packetTunnel"] == (data["transport"] == "embedded"), "网络扩展与安装通道不匹配。")
        result.update({k: data[k] for k in helpers})
    if expected_panel:
        result["usbPanelMatches"] = panel == expected_panel
    return result


def verify_core(snapshot, app):
    """Do not kill an existing process to obtain a new receipt."""
    nonce = secrets.token_hex(16)
    device = snapshot.target.identifier
    control(
        "device",
        "process",
        "launch",
        "--device",
        device,
        "--environment-variables",
        json.dumps({"IDECK_DEPLOY_CHECK": nonce}),
        app.bundle,
        timeout=35,
    )
    with tempfile.TemporaryDirectory() as folder:
        for attempt in range(4):
            path = Path(folder) / f"report-{attempt}.json"
            if attempt:
                time.sleep(0.4 * attempt)
            try:
                control(
                    "device",
                    "copy",
                    "from",
                    "--device",
                    device,
                    "--domain-type",
                    "appDataContainer",
                    "--domain-identifier",
                    app.bundle,
                    "--source",
                    "Library/Caches/iDeck-deploy.json",
                    "--destination",
                    path,
                    timeout=8,
                )
            except Problem:
                continue
            if not path.is_file() or path.stat().st_size > 4096:
                continue
            data = json.loads(path.read_bytes())
            if isinstance(data, dict) and data.get("check") == nonce:
                result = validate_report(data, nonce, snapshot.panel)
                return result
    raise Problem("没有本次启动的新回执。保留现有会话，待空闲后关闭应用再验证，并确认该版支持回读。")


def usb_run(operation, *args, timeout=20):
    try:
        return asyncio.run(asyncio.wait_for(operation(*args), timeout))
    except Problem:
        raise
    except ImportError:
        raise Problem("请在当前 Python 环境安装 pymobiledevice3 11.15.5，再用 devices 检查连接。") from None
    except usb_errors() as error:
        native = getattr(error, "error", None)
        if (operation is paired_verify and
                getattr(native, "domain", None) == "com.apple.dt.deviceprocesscontrolservice"
                and getattr(native, "code", None) == 2):
            # ProfileValidated can already be true before iOS permits
            # launching this developer's app. Never retry the installation.
            raise LaunchSecurityError(LAUNCH_DENIED) from None
        if (
            operation is usb_targets
            and type(error).__name__ == "ConnectionFailedToUsbmuxdError"
            and sys.platform == "win32"
        ):
            raise Problem(
                "无法连接 Apple Mobile Device 服务。请先在 iTunes 确认设备可见，检查 Apple 驱动和系统服务。"
                "若只需准备待签文件，可使用 prepare --offline。"
            ) from None
        raise Problem(
            f"USB 操作未确认完成 ({type(error).__name__})。检查 Apple 移动设备驱动、解锁和信任。"
            "如已尝试安装，先用 probe 核实当前状态。"
        ) from None


def paired_request(device, operation, *args, timeout=20):
    """Explicit USB transport. Never retry a write on another transport."""
    require(device.transport == "wired", "USB 路径需要连接已信任的数据线。")
    return usb_run(operation, device, *args, timeout=timeout)


def developer_tunnel(udid):
    if sys.platform == "win32":
        from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

        return UserspaceRsdTunnel(serial=udid, autopair=False, remotepairing_fallback=False)
    from pymobiledevice3.remote.native_tunnel import NativeRemotedTunnel

    return NativeRemotedTunnel(udid)


async def paired_process(device, bundle, nonce=None):
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

    async with developer_tunnel(device.udid) as service:
        require(service.udid == device.udid, "设备连接已切换，请重新检查。")
        async with DvtProvider(service) as provider, ProcessControl(provider) as process:
            require(
                not await process.process_identifier_for_bundle_identifier(bundle),
                "目标 GLaDiOS 正在运行。请先保护游戏、下载和同步，待退出后再试。",
            )
            if nonce:
                pid = await process.launch(
                    bundle, kill_existing=False, environment={"IDECK_DEPLOY_CHECK": nonce}
                )
                require(pid and pid > 0, "启动未确认，请检查设备提示。")


async def paired_install(device, archive):
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.installation_proxy import InstallationProxyService

    async with await create_using_usbmux(serial=device.udid, connection_type="USB", autopair=False) as client:
        require(client.paired, "请先在设备上完成本机配对。")
        async with InstallationProxyService(client) as proxy:
            await proxy.install_from_local(str(archive), developer=True)


async def paired_verify(device, bundle, panel):
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.house_arrest import HouseArrestService

    nonce = secrets.token_hex(16)
    await paired_process(device, bundle, nonce)
    path = "/Library/Caches/iDeck-deploy.json"
    client = await create_using_usbmux(serial=device.udid, connection_type="USB", autopair=False)
    async with client, await HouseArrestService.create(client, bundle, documents_only=False) as container:
        for _ in range(18):
            await asyncio.sleep(0.5)
            if not await container.exists(path):
                continue
            info = await container.stat(path)
            require(info.get("st_ifmt") == "S_IFREG" and info["st_size"] <= 4096, "无效的设备回执。")
            data = json.loads(await container.get_file_contents(path))
            if isinstance(data, dict) and data.get("check") == nonce:
                return validate_report(data, nonce, panel)
    raise Problem("本次启动未取得新回执。请确认版本和设备上的系统验证提示。")


async def wait_for_selfcheck(container, panel, attempts=90):
    """Observe a fresh tap, never accepting the result already on disk."""
    path = "/Library/Caches/iDeck-selfcheck.json"

    async def read():
        if not await container.exists(path):
            return {}
        info = await container.stat(path)
        require(info.get("st_ifmt") == "S_IFREG" and 0 < info["st_size"] <= 4096, "无效的安装自检回执。")
        data = json.loads(await container.get_file_contents(path))
        require(isinstance(data, dict), "安装自检回执格式异常。")
        return data

    previous = (await read()).get("check")
    print("请在设备「设置 › 支持 › 关于 GLaDiOS」点一次「安装自检」，90 秒内有效。\n"
          "On your device, open Settings › Support › About GLaDiOS and tap Installation Check within 90 seconds.",
          file=sys.stderr, flush=True)
    for _ in range(attempts):
        await asyncio.sleep(1)
        data = await read()
        nonce = data.get("check")
        if nonce and nonce != previous:
            require(
                data.get("manual") is True and isinstance(nonce, str) and re.fullmatch("[0-9a-f]{32}", nonce),
                "未检测到本次手动安装自检。",
            )
            result = validate_report(data, nonce, panel)
            require("jitHelper" in result, "自检没有返回助手状态。")
            return result
    raise Problem("没有读到新的安装自检。请确认使用支持自检的新版本，重新运行命令后再点一次。")


async def paired_selfcheck(device, bundle, panel):
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.house_arrest import HouseArrestService

    async with await create_using_usbmux(serial=device.udid, connection_type="USB", autopair=False) as client:
        require(client.paired, "USB 设备还未信任这台电脑。")
        async with await HouseArrestService.create(client, bundle, documents_only=False) as container:
            return await wait_for_selfcheck(container, panel)


def wait_for_trust(snapshot, app, seconds):
    """Poll only the same paired USB phone. Never retry a launch, signature or installation."""
    if app.profile_validated is not False:
        return
    prompt = (
        "iOS 尚未验证此签名。请在设备「设置 › 通用 › VPN 与设备管理 › 开发者 App」核对并信任自己的签名，"
        "按提示完成验证，重新解锁并接回 USB。"
    )
    if not seconds or snapshot.target.transport != "wired":
        raise LaunchSecurityError(prompt + "随后只重试 verify。")
    print(prompt + "等待设备确认，无需手动打开 GLaDiOS。", file=sys.stderr, flush=True)
    deadline = time.monotonic() + seconds
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise LaunchSecurityError(prompt + "等待超时，只重试 verify。")
        time.sleep(min(3, remaining))
        try:
            current = inspect_device(snapshot.target, app.bundle, usb=True)
        except Problem:
            # iOS may reboot after the user selects Allow & Restart.
            continue
        checked = current.resolve(app.bundle)[1]
        require(current.target.udid == snapshot.target.udid and checked == app,
                "等待信任时目标设备或安装已改变，未启动。请重新检查。")
        if checked.profile_validated is True:
            return


def verify(snapshot, app, usb=False, manual=False, wait_trust=0):
    if not manual:
        wait_for_trust(snapshot, app, wait_trust)
    if manual:
        result = paired_request(snapshot.target, paired_selfcheck, app.bundle, snapshot.panel, timeout=120)
    elif usb:
        result = paired_request(snapshot.target, paired_verify, app.bundle, snapshot.panel, timeout=40)
    else:
        result = verify_core(snapshot, app)
    if app.build:
        require(app.build == result["build"], "回执版本与目标应用不符。")
    if type(app.embedded) is bool:
        require(app.embedded == (result["transport"] == "embedded"), "回执通道与安装包不符。")
    if app.entitlements:
        network = app.entitlements.get("com.apple.developer.networking.networkextension", ())
        if result["transport"] == "embedded":
            require("packet-tunnel-provider" in network, "主程序缺少网络扩展授权。")
        for field_name, key in (
            ("memoryLimit", "increased-memory-limit"),
            ("extendedVA", "extended-virtual-addressing"),
            ("debugMemory", "increased-debugging-memory-limit"),
        ):
            if field_name not in result:
                continue
            granted = app.entitlements.get("com.apple.developer.kernel." + key) is True
            require(result[field_name] == granted, "签名和启动回执中的内存授权不一致。")
    return result
