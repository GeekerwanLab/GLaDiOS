"""USB deployment for the dedicated debug target. Never address an GLaDiOS installation."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from game import GAME, ROOT, SECTIONS, enumerate_files, sha256
import xcode

sys.path.insert(0, str(ROOT / "Tools/Deploy/gladios-deploy/scripts"))
import device_check as dc


def check_bundle(bundle: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\.ideck\.(?:maclab|native-probe)-[A-Za-z0-9-]+", bundle):
        raise ValueError("请使用单独的测试标识，格式如 com.example.ideck.maclab-dev。")


def manifest_digest(files: dict) -> str:
    data = json.dumps(files, sort_keys=True, ensure_ascii=False).encode("utf-8")
    return hashlib.sha256(data).hexdigest()


def check_receipt(receipt: dict, files: dict, since: float) -> bool:
    return (receipt.get("source") == manifest_digest(files) and receipt.get("time", 0) > since and receipt.get("full") is True and
            receipt.get("sha") == receipt.get("size") == len(files) and
            receipt.get("bytes") == sum(item["size"] for item in files.values()))


class Phone:
    def __init__(self, selector: str, bundle: str):
        check_bundle(bundle)
        target = dc.select(dc.connected(), selector)
        if target.transport != "wired" or not target.paired or target.developer != "enabled":
            raise ValueError("需要已信任、已启用开发者模式的 USB 真机。")
        self.target = target
        self.bundle = bundle
        self.device = ["--device", target.identifier]
        self.container = [*self.device, "--domain-type", "appDataContainer", "--domain-identifier", bundle]

    def installed(self) -> bool:
        rows = dc.control("device", "info", "apps", *self.device, "--bundle-id", self.bundle)["apps"]
        if not rows:
            return False
        if (len(rows) != 1 or rows[0]["bundleIdentifier"] != self.bundle
                or rows[0]["name"] != xcode.display_name(self.bundle) or not rows[0].get("builtByDeveloper")):
            raise ValueError("设备上已有其他同标识应用，已保留原安装。")
        return True

    def require_install(self):
        if not self.installed():
            raise ValueError("真机上未找到独立测试应用。")

    def install(self, app: Path, team: str):
        xcode.verify_signature(app, team, self.bundle)
        self.installed()
        dc.control("device", "install", "app", *self.device, str(app), timeout=180)
        self.require_install()

    def launch(self, *flags: str, stopped=False) -> int:
        self.require_install()
        args = ["--terminate-existing"] + (["--start-stopped"] if stopped else [])
        result = dc.control("device", "process", "launch", *self.device, *args, self.bundle, *flags, timeout=60)
        return int(result["process"]["processIdentifier"])

    def upload(self, source: Path, name: str, timeout=120):
        dc.control("device", "copy", "to", *self.container, "--source", str(source),
                   "--destination", "Documents/" + name, timeout=timeout)

    def download(self, name: str, destination: Path):
        dc.control("device", "copy", "from", *self.container, "--source", "Documents/" + name,
                   "--destination", str(destination), timeout=90)

    def read_file(self, name: str) -> bytes:
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / name
            self.download(name, path)
            return path.read_bytes()

    def copy(self, folder: Path, files: dict):
        current = enumerate_files(folder)
        if current != {name: item["size"] for name, item in files.items()}:
            raise ValueError("源文件与本机构建时的清单不匹配。")
        self.launch()
        time.sleep(2)
        limits = json.loads(self.read_file("Capacity.json"))
        if sum(current.values()) > limits["free"]:
            raise ValueError("存储不足以完整写入游戏。已传输完的游戏可单独执行 verify。")
        for section in SECTIONS:
            print(f"正在传输 {section}", flush=True)
            dc.control("device", "copy", "to", *self.container, "--source", str(folder / section),
                       "--destination", f"Documents/{GAME}/{section}", timeout=14400)
        self.verify(files)

    def verify(self, files: dict):
        print("正在真机逐个校验已传输文件的 SHA-256。", flush=True)
        self.launch("--deck-verify")
        time.sleep(2)
        start = self.read_file("Session.log").decode(errors="replace")
        match = re.search(r"^\[deck\] start ([\d.]+) full=1 play=0", start, re.M)
        if not match:
            raise ValueError("未收到本轮真机校验启动记录。")
        deadline = time.monotonic() + 1800
        last = 0
        while time.monotonic() < deadline:
            log = self.read_file("Session.log").decode(errors="replace")
            if match[0] not in log:
                raise ValueError("真机校验被另一次启动中断。")
            if "SHA256 differs" in log or "file check failed" in log:
                raise ValueError("真机文件校验失败，检查 Session.log。")
            progress = re.findall(r"verified (\d+) of (\d+), (\d+) MiB", log)
            if progress and int(progress[-1][0]) != last:
                last = int(progress[-1][0])
                print("已验证 %s/%s 个文件，%s MiB。" % progress[-1], flush=True)
            if "[deck] verified sha=" in log:
                receipt = json.loads(self.read_file("Verified.json"))
                if not check_receipt(receipt, files, float(match[1])):
                    raise ValueError("真机校验结果与本次安装不一致。")
                print(f"真机已校验 {len(files)} 个本地文件的 SHA-256。", flush=True)
                return
            time.sleep(3)
        raise TimeoutError("真机文件校验超时。")

    def play(self, app: Path, source: Path, output: Path, diagnostic: bool, *, direct_bg3=False) -> int:
        # The standard Xcode debugger attaches only to our just-launched,
        # development-signed test host. It prepares the fresh guest arena
        # before the host reads any code into it, and detaches before main.
        flags = ["--deck-play", "--case-insensitive-files", "--metal-managed-storage",
                 "--appkit-event-monitors"]
        if diagnostic:
            flags.extend(["--sample-native", "--deck-diagnostic", "--window-input-diagnostics"])
        if direct_bg3:
            if ".ideck.maclab-bg3-" not in self.bundle or not (app / "Guest/BG3.json").is_file():
                raise ValueError("直启参数只供《博德之门 3》独立测试应用使用。")
            # An argument-domain preference understood by the Mac game.
            # It lasts for this process only and leaves saved settings intact.
            flags.extend(["-NoLauncher", "YES"])
        self.require_install()
        try:
            receipt = json.loads(self.read_file("Verified.json"))
        except dc.Problem as error:
            raise ValueError("找不到真机校验结果，请先执行 verify。") from error
        manifest = json.loads((app / "Guest/Source.json").read_bytes())
        if not check_receipt(receipt, manifest, 0):
            raise ValueError("需要先在手机上核验本次构建对应的安装。")
        binary = app / xcode.NAME
        helper = source / "tools/lldb_arena_publish.py"
        if sha256(helper) != "04a312ac125d43c89c6089fab6b2ae0545bb0fee818c4f1be7e4caa2990b4800":
            raise ValueError("调试脚本与锁定的源码版本不一致。")
        pid = self.launch(*flags, stopped=True)
        commands = [
            "device select " + self.target.identifier,
            "target create " + json.dumps(str(binary), ensure_ascii=False),
            "command script import " + json.dumps(str(helper), ensure_ascii=False),
            "breakpoint set --name host_debugger_publish_arena --one-shot true",
            f"device process attach --pid {pid}",
            # CoreDevice attach is asynchronous even in LLDB batch mode.
            "script import time; t = lldb.debugger.GetSelectedTarget(); "
            f"assert any((t.GetProcess().GetProcessID() == {pid} and "
            "t.GetProcess().GetState() == lldb.eStateStopped) or time.sleep(0.1) "
            "for _ in range(300)), 'test host did not stop'",
            "process status",
            "process continue",
            "script lldb_arena_publish.publish(lldb.debugger)",
            "process detach --keep-stopped false",
        ]
        args = ["xcrun", "lldb", "--no-lldbinit", "--batch"]
        for step in commands:
            args.extend(["-o", step])
        with output.open("wb") as log:
            result = subprocess.run(args, stdout=log, stderr=log, timeout=900)
        transcript = output.read_text(errors="replace")
        if (result.returncode or "ARENA_OK: initialized" not in transcript
                or f"Process {pid} detached" not in transcript):
            raise RuntimeError("Xcode 调试未完成，请检查本机 debugger.log 以及真机启动日志。")
        print("调试器已准备运行内存并退出。请单独核验游戏画面。", flush=True)
        return pid
