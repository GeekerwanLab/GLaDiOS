# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Build the interpreter tables for the Mono runtime embedded by Godot 3.

Use the matching public Godot SDK for both the core library and its compiler.
No game directory, PCK, saved credential or local Mono installation is an input.
"""
from __future__ import annotations

from pathlib import Path
import subprocess
import tempfile
import zipfile

from game import sha256

RELEASE = "https://github.com/godotengine/godot-mono-builds/releases/download/release-ae49eba"
MONO = "0cbf0e290c31adb476f9de0fa44b1d8829affa40"
SDK = "godot-mono-ae49eba-osx-arm64.zip"
BCL = "godot-mono-ae49eba-bcl-desktop.zip"
LICENSE = "mono-0cbf0e29-LICENSE.txt"
SOURCES = {
    SDK: (f"{RELEASE}/osx-arm64.zip", "23070a5d94db62dd4971bbe063ebcc46aeabdb29271bb5901a47eea69dc382e3"),
    BCL: (f"{RELEASE}/bcl-desktop.zip", "c9ee3043a62eee5634c95b5b6319b35d0182cb5e39a52f4ba9e32bb80d5149b3"),
    LICENSE: (f"https://raw.githubusercontent.com/mono/mono/{MONO}/LICENSE",
              "923c7053ad0d430cd9b0b69a0ccf3abb7170a1ce50ecbf01915b565a35823d10"),
}


def build(cache: Path, source: Path, notices: Path) -> Path:
    for name, (_, digest) in SOURCES.items():
        path = cache / name
        if path.is_symlink() or not path.is_file() or sha256(path) != digest:
            raise ValueError(f"Godot Mono input changed: {name}")
    obj = source.resolve() / "GodotCorlib.o"
    with tempfile.TemporaryDirectory(dir=source, prefix="godot-mono-") as tmp:
        work = Path(tmp).resolve()
        compiler = work / "mono-sgen"
        with zipfile.ZipFile(cache / SDK) as archive:
            compiler.write_bytes(archive.read("desktop-osx-arm64-release/bin/mono-sgen"))
        compiler.chmod(0o700)
        with zipfile.ZipFile(cache / BCL) as archive:
            (work / "mscorlib.dll").write_bytes(archive.read("desktop-bcl/net_4_x/mscorlib.dll"))

        # The stock compiler emits generic dispatch tables with full,interp.
        # This produces only static code for the public framework. Godot loads
        # its own scripts through its existing assembly loader in the interpreter.
        env = {"PATH": "/usr/bin:/bin", "HOME": str(work), "TMPDIR": str(work), "MONO_PATH": str(work)}
        options = ("mtriple=arm64-ios,static,asmonly,full,interp,no-direct-calls,"
                   "ntrampolines=8192,nrgctx-trampolines=16384,outfile=core.s")
        subprocess.run([compiler, "-O=gsharedvt,float32", "--aot=" + options, "mscorlib.dll"],
                       cwd=work, env=env, check=True)
        # Keep the exact IL metadata with the corresponding compiled module.
        # Never substitute a game's mscorlib or share the separate Unity BCL.
        with (work / "core.s").open("a", encoding="ascii") as out:
            out.write("""
.section __TEXT,__const
.p2align 4
.globl _DeckGodotCorlib, _DeckGodotCorlibSize
_DeckGodotCorlib:
.incbin "mscorlib.dll"
_DeckGodotCorlibSize:
.long . - _DeckGodotCorlib
""")
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios18.0",
                        "-x", "assembler", "-c", "core.s", "-o", obj], cwd=work, check=True)
    with notices.open("ab") as stream:
        stream.write(f"\n\nMono mscorlib for Godot 3 (Mono {MONO})\n{RELEASE}/bcl-desktop.zip\n".encode())
        stream.write((cache / LICENSE).read_bytes())
    return obj
