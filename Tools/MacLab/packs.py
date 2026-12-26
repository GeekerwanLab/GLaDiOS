"""Read-only, on-demand .pak data for the USB development host.

No listener on the Mac. The phone asks for two unsigned indices, never a path
or an arbitrary range. Both ends check the block against the same signed index.
"""
from __future__ import annotations

import asyncio
import base64
from contextlib import ExitStack
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import socket
import stat
import struct
import time

BLOCK = 1 << 20
MUX = "/var/run/usbmuxd"
DATA = "Baldur's Gate 3.app/Contents/Data/"
PACK = re.compile(re.escape(DATA) + r"(?:Localization/)?[A-Za-z0-9_ -]+\.pak")
REQUEST = struct.Struct("!II")
SESSION = "PackSession.json"


def record(path: Path, name: str) -> dict:
    if not PACK.fullmatch(name):
        raise ValueError("按需读取只允许游戏 Data 目录中的资源包。")
    with path.open("rb") as file:
        digest = bytearray()
        while block := file.read(BLOCK):
            digest.extend(hashlib.sha256(block).digest())
        return dict(name=name, size=file.tell(), hashes=base64.b64encode(digest).decode("ascii"))


def open_local(folder: Path, relative: str) -> int:
    """Open beneath the installation without following even a parent link."""
    with ExitStack() as close:
        parent = None
        path = Path(relative)
        if path.is_absolute() or ".." in path.parts or not path.name:
            raise ValueError("游戏文件路径不在安装目录下。")
        for directory in (folder, *path.parts[:-1]):
            parent = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            close.callback(os.close, parent)
        return os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)


class Reader(ExitStack):
    def __init__(self, folder: Path, items: list[dict]):
        super().__init__()
        files = []
        self.bytes = 0
        with ExitStack() as pending:
            for item in items:
                name, size = item["name"], item["size"]
                if not PACK.fullmatch(name) or size <= 0:
                    raise ValueError("资源包路径或大小有误。")
                fd = open_local(folder, name)
                pending.callback(os.close, fd)
                info = os.fstat(fd)
                hashes = base64.b64decode(item["hashes"], validate=True)
                if (not stat.S_ISREG(info.st_mode) or info.st_size != size
                        or len(hashes) != 32 * ((size + BLOCK - 1) // BLOCK)):
                    raise ValueError("资源包大小或摘要与构建清单不符，请重新构建。")
                files.append((fd, size, hashes))
            self.callback(pending.pop_all().close)
        self.files = files

    def block(self, index: int, number: int) -> bytes:
        if not 0 <= index < len(self.files):
            raise ValueError("请求的资源包不在本次构建清单内。")
        fd, size, hashes = self.files[index]
        offset = number * BLOCK
        if not 0 <= offset < size:
            raise ValueError("资源块越界。")
        length = min(size - offset, BLOCK)
        data = os.pread(fd, length, offset)
        digest = hashes[number * 32:(number + 1) * 32]
        if len(data) != length or hashlib.sha256(data).digest() != digest:
            raise ValueError("本机资源包内容已发生变化，停止传输。")
        self.bytes += length
        return data


def receive(link, length: int) -> bytes:
    data = bytearray()
    while len(data) < length:
        part = link.recv(length - len(data))
        if not part:
            if data:
                raise ConnectionError("USB 连接中断，收到的请求不完整。")
            break
        data.extend(part)
    return bytes(data)


def transfer(reader: Reader, link: socket.socket, ticket: bytes) -> None:
    link.settimeout(30)
    if len(ticket) != 64 or not hmac.compare_digest(receive(link, 32), ticket[:32]):
        raise ValueError("连接与本次真机调试不匹配。")
    link.sendall(ticket[32:])
    print("已连接真机。请保留 USB 连接和此终端，直到游戏退出。", flush=True)
    sent = 0
    try:
        while True:
            # Idle gameplay can last hours. Only time out partial messages
            # or a stalled send. Count a block once sendall completes.
            link.settimeout(None)
            first = link.recv(1)
            if not first:
                break
            link.settimeout(30)
            rest = receive(link, REQUEST.size - 1)
            if len(rest) != REQUEST.size - 1:
                raise ConnectionError("资源块请求不完整。")
            data = reader.block(*REQUEST.unpack(first + rest))
            link.sendall(data)
            sent += len(data)
    except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError) as exc:
        raise ConnectionError(f"USB 传输中断，已发送 {sent / 1e6:.1f} MB。请检查真机启动日志与 USB 连接。") from exc
    print(f"真机已断开，传输了 {sent / 1e6:.1f} MB 的游戏资源。")


def validate_session(info, pid, source):
    if (not isinstance(info, dict) or info.get("pid") != pid or info.get("source") != source
            or not isinstance(info.get("port"), int) or not 1024 <= info["port"] <= 65535
            or not isinstance(info.get("ticket"), str) or not re.fullmatch("[a-f0-9]{128}", info["ticket"])):
        raise ValueError("未取得本轮真机测试的资源请求。")
    return info["port"], bytes.fromhex(info["ticket"])


def require_usb():
    try:
        from pymobiledevice3 import usbmux
    except ImportError as exc:
        raise ValueError("请按 Mac 二进制测试指南在独立环境安装 USB 依赖。") from exc
    return usbmux


async def connect(udid: str, port: int):
    mux = require_usb()
    device = await mux.select_device(udid, connection_type="USB", usbmux_address=MUX)
    if not device or not device.is_usb or not device.matches_udid(udid):
        raise ValueError("原真机 USB 连接已断开。")
    return await device.connect(port, usbmux_address=MUX)


def serve(reader: Reader, target, pid: int, digest: str):
    from phone import dc
    for _ in range(12):
        try:
            data = json.loads(target.read_file(SESSION))
            port, ticket = validate_session(data, pid, digest)
            break
        except (dc.Problem, ValueError):
            time.sleep(0.5)
    else:
        raise RuntimeError("未取得本轮真机资源会话，请检查启动日志。")
    with asyncio.run(connect(target.target.udid, port)) as link:
        transfer(reader, link, ticket)
