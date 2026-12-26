"""Summarize recent GLaDiOS JIT events on one trusted USB device. Read-only.

Run only with the owner's permission. Never return raw log text or identifiers.
These events describe past attempts, not the current state of the process.
"""
import argparse
import asyncio
import json
import logging
import re


LIMIT = 256 * 1024
ENTRY = re.compile(rb"^\[\d\d:\d\d:\d\d\.\d{3}\] \[(INFO|OK|ERR)\] (.*)$")


def summarize(tail):
    """Only recognize GLaDiOS events. A newer check supersedes an older success."""
    method = loopback = helper = jit = "unknown"
    for line in tail.splitlines():
        match = ENTRY.fullmatch(line)
        if not match:
            continue
        level, msg = match.groups()
        if msg.startswith(b"[bcd-settings] JIT method="):
            method = {b"builtIn": "builtIn", b"stikDebug": "stikDebug",
                      b"automatic": "automatic"}.get(msg.split(b"=", 1)[1], "unknown")
            loopback = helper = jit = "unknown"
        elif msg.startswith(b"[jit-wg] setting on="):
            loopback = helper = jit = "unknown"
        elif msg.startswith((b"[jit-loopback] ", b"[bcd-settings] JIT loopback reachable=")):
            loopback = helper = jit = "unknown"
            result = re.match(rb"\[jit-loopback\] (?:after the shortcut: )?(reachable|unreachable) ", msg)
            manual = re.match(rb"\[bcd-settings\] JIT loopback reachable=([01])(?: |$)", msg)
            if result:
                loopback = "reachable" if result[1] == b"reachable" else "unreachable"
            elif manual:
                loopback = "reachable" if manual[1] == b"1" else "unreachable"
        elif msg.startswith(b"[jit-helper] enable: started"):
            helper, jit = "started", "unknown"
        elif msg == b"[jit-helper] enable: finished success=1":
            helper = "finished"
        elif (msg == b"[jit-helper] enable: finished success=0"
              or (level == b"ERR" and msg.startswith((b"[jit-built-in]", b"[jit-helper]")))):
            helper, jit = "failed", "unknown"
        elif msg.startswith((b"[jit-wg] could not start", b"[jit-wg] stopped")):
            loopback = helper = jit = "unknown"
        elif msg.startswith((b"[jit-helper] prepare: started", b"[jit-helper] reset: started",
                             b"[jit-debugger] a debugger attached and left", b"[jit] Automatic:")):
            helper = jit = "unknown"
        elif level == b"OK" and msg == b"JIT enabled and debugger attached.":
            jit = "attached"
        elif level == b"OK" and msg.startswith(b"JIT enabled: CS_DEBUGGED is set and "):
            jit = "enabled"
    if jit != "unknown":
        action = "confirm-in-app"
    elif loopback == "unreachable":
        action = "check-connection"
    elif method == "stikDebug" and helper == "unknown":
        action = "check-method"
    elif helper != "unknown":
        action = "check-helper"
    elif loopback == "reachable":
        action = "check-jit"
    else:
        action = "read-in-app"
    return dict(scope="recent-events", method=method, loopback=loopback,
                helper=helper, jitEvidence=jit, next=action)


async def read_tail(box):
    path = "/Documents/bcd-log.txt"
    info = await box.stat(path)
    size = int(info["st_size"])
    if info["st_ifmt"] != "S_IFREG" or size <= 0:
        return b""
    handle = await box.fopen(path, "r")
    try:
        if size > LIMIT:
            await box.fseek(handle, size - LIMIT)
        data = await box.fread(handle, min(size, LIMIT))
    finally:
        await box.fclose(handle)
    # Ignore incomplete records at either end, including a concurrent write.
    if size > LIMIT:
        data = data.partition(b"\n")[2]
    return data.rpartition(b"\n")[0]


async def inspect_usb():
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.house_arrest import HouseArrestService
    from pymobiledevice3.services.installation_proxy import InstallationProxyService
    from pymobiledevice3.usbmux import list_devices

    targets = [link.serial for link in await list_devices() if link.connection_type == "USB"]
    if len(targets) != 1 or not targets[0]:
        return {"next": "single-usb"}
    async with await create_using_usbmux(serial=targets.pop(), connection_type="USB", autopair=False) as client:
        if not client.paired:
            return {"next": "trust-on-device"}
        async with InstallationProxyService(client) as service:
            fields = ["CFBundleDisplayName", "CFBundleExecutable", "IDeckBuild"]
            apps = await service.lookup({"ApplicationType": "User", "ReturnAttributes": fields})
            candidates = [key for key, info in apps.items() if info.get("CFBundleDisplayName") in ("GLaDiOS", "iDeck")]
            if len(candidates) != 1:
                return {"next": "check-install"}
            bundle = candidates[0]
            app = apps[bundle]
            if (not app.get("IDeckBuild") or app.get("CFBundleExecutable") != "Madeira"
                    or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle)):
                return {"next": "check-install"}
        async with await HouseArrestService.create(client, bundle, documents_only=True) as box:
            return summarize(await read_tail(box))


def check():
    # Third-party exception strings and log messages can include device IDs.
    logging.disable(logging.CRITICAL)
    try:
        return asyncio.run(asyncio.wait_for(inspect_usb(), timeout=20))
    except ImportError:
        return {"next": "usb-dependency"}
    except Exception:
        return {"next": "read-in-app"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--usb", action="store_true", required=True,
                        help="read only the last 256 KiB of the current GLaDiOS log over paired USB")
    parser.parse_args()
    print(json.dumps(check(), sort_keys=True))
