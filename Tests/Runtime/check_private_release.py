"""Compile the restored Wine release queue and its actual NtFreeVirtualMemory gate."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
source = (root / "build/ntdll-unix/virtual_ios.c").read_text()
winnt = (root / "wine/include/winnt.h").read_text()


def function(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2]


definitions = [line for line in winnt.splitlines() if line.startswith("#define ") and
               line.split()[1] in {"SEC_IMAGE", "SEC_FILE", "SEC_COMMIT", "SEC_RESERVE",
                                   "MEM_COMMIT", "MEM_RESERVE", "MEM_REPLACE_PLACEHOLDER", "MEM_RELEASE"}]
definitions.extend(line for line in source.splitlines() if line.startswith((
    "#define VPROT_", "#define IOS_VIEW_QUARANTINED ", "#define ROUND_ADDR(",
    "static const UINT_PTR page_mask =", "static const UINT_PTR granularity_mask =")))
queue = source[source.index("#define IOS_FD_N "):source.index("\n#endif", source.index("static int ios_fd_take("))]
gate = source.index("if (!ios_fd_bypass)", source.index("NTSTATUS WINAPI NtFreeVirtualMemory( HANDLE process"))

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    (tmp / "private_release.h").write_text("\n".join(definitions + [
        function("static inline int is_view_valloc("), function("static int ios_exe_name_in_list("), queue, ""]))
    (tmp / "release_gate.h").write_text(source[gate:source.index("\n#endif", gate)] + "\n")
    exe = tmp / "private-release"
    subprocess.run(["xcrun", "clang", "-std=c11", "-O2", "-Wall", "-Werror", "-pthread",
                    "-I", tmp, Path(__file__).with_name("PrivateRelease.c"), "-o", exe], check=True)
    # Wine caches these values on the first request. Each case needs a new process.
    env = dict(os.environ, MADEIRA_STEAM_HOST_APPID="4115450")
    for delay in (None, "0", "-1", "875"):
        env.pop("MADEIRA_FREE_DELAY_MS", None)
        if delay is not None:
            env["MADEIRA_FREE_DELAY_MS"] = delay
        for reuse in ("1", "0"):
            env["MADEIRA_FREE_DELAY_REUSE"] = reuse
            subprocess.run([exe], env=env, check=True)
print("PBZ private release timing, permissions, ownership, reuse and queue limits passed")
