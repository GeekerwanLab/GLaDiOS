"""Rebuild the app's own Windows Start menu tools, without touching a game
or changing program names, registry paths, mutexes or transport identifiers.
"""
import os
import re
import shutil
import subprocess

import media_audio
from media_bridge import digest

# These are the utilities that actually display the app's name. No edits to
# the Wine drivers or device names used for matching controller profiles.
BOTH = ("gl-test", "sound-test", "video-test", "vulkan-test", "bcd-systest")
PROGRAMS = {
    "arm64ec-windows": [s + "-x64.exe" for s in BOTH + ("d3d9-cube", "d3d10-cube", "d3d11-cube",
        "d3d12-cube", "controller-test", "frametime-test", "input-test", "resolution-test", "bcd-runtimes")],
    "i386-windows": [s + "-x86.exe" for s in BOTH + ("d3d8-test", "d3d9-test", "ddraw-test")],
}
LITERAL = re.compile(r'"(?:\\.|[^"\\])*"')
WORD = re.compile(r'(?<![A-Za-z0-9_./\\-])BCD(?![A-Za-z0-9_-])')


def display(match):
    # An escaped newline is a word boundary in a C literal.
    return r'\n'.join(WORD.sub("GLaDiOS", p) for p in match.group().split(r'\n'))


def prepare(native):
    dx = native / "tests/dxtests"
    sources = [native / name for name in ("bcd-runtimes/core.h", "bcd-runtimes/runtimes.c",
               "tests/systests/systest.c", "madeira-d3d12/tests/windows/cube_window.c")]
    sources += [dx / "bcdtest.h", dx / "dxtest.h", *dx.glob("*_cube.c"), *dx.glob("*_test.c")]
    for file in sources:
        text = file.read_text()
        lines = [line if line.lstrip().startswith(("//", "/*", "*")) else LITERAL.sub(display, line)
                 for line in text.splitlines(keepends=True)]
        labelled = "".join(lines).replace(
            r"The downloads are kept in C:\\ProgramData\\BCD\\Runtimes (Files app > GLaDiOS > wine > drive_c > ProgramData) only until the install worked.",
            "GLaDiOS removes cached downloads after the runtime installs successfully.")
        if text != labelled:
            file.write_text("// Modified for GLaDiOS: Windows tool captions and help text.\n" + labelled)


def stage(native, tools, work, app):
    """Only copy checked results from an empty staging area. The upstream
    scripts merely warn when a build is missing, so require every output."""
    out = work / "desktop-tools"
    out.mkdir()
    for arch in PROGRAMS:
        (out / arch).mkdir()
    win64, win32 = out / "arm64ec-windows", out / "i386-windows"
    env = dict(os.environ, MINGW=str(tools), SHIP_DIR=str(win64),
               SHIP_DIR32=str(win32), SHIP32_DIR=str(win32), WINE_INC=str(native / "wine/include"))
    for script in ("build-bcd-runtimes.sh", "build-systests.sh", "build-dx-tests.sh"):
        subprocess.run(["bash", native / "tools" / script], cwd=native, env=env, check=True)
    test = native / "madeira-d3d12/tests/windows"
    subprocess.run([tools / "x86_64-w64-mingw32-clang", "-O2", "-Wall", "-mwindows",
                    "-Wl,--no-insert-timestamp", "-o", win64 / "d3d12-cube-x64.exe",
                    test / "cube_window.c", "-I", test, "-luuid", "-lole32"], check=True)
    result = {}
    for arch, programs in PROGRAMS.items():
        for name in programs:
            src = out / arch / name
            dest = app / arch / name
            if any(f.is_symlink() or not f.is_file() for f in (src, dest)):
                raise ValueError("Missing Windows utility: " + name)
            if b"GLaDiOS" not in src.read_bytes():
                raise ValueError("Missing Windows utility label: " + name)
            if media_audio.imports(tools / "llvm-readobj", src) != media_audio.imports(tools / "llvm-readobj", dest):
                raise ValueError("Windows utility imports changed: " + name)
            shutil.copyfile(src, dest)
            result[str(dest.relative_to(app))] = digest(dest)
    return result
