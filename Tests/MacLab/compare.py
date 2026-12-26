"""Compare a local GLaDiOS Lab startup log with Xcode's Mach-O counts."""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/MacLab"))
import bg3
import game


def classic_counts(binary):
    # Count the classic streams separately. dyld_info can terminate while
    # printing the long list of weak imports in the BG3 executable.
    cmd = ["xcrun", "llvm-objdump", "--macho", "--arch=arm64", "--rebase", "--bind",
           "--weak-bind", "--lazy-bind", str(binary)]
    tables = {b"Rebase table:", b"Bind table:", b"Weak bind table:", b"Lazy bind table:"}
    table = None
    headings = Counter()
    result = Counter()
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as process:
        for line in process.stdout:
            row = line.strip()
            if row.endswith(b" table:"):
                table = row
                headings[table] += 1
            elif row.startswith(b"__"):
                result[table] += 1
    if process.returncode or not result or headings != Counter(tables) or set(result) - tables:
        raise ValueError(f"无法读取 {binary.name} 的 ARM64 重定位和绑定表。")
    return result[b"Rebase table:"], sum(result.values()) - result[b"Rebase table:"]


def counts(binary):
    cmd = ["xcrun", "dyld_info", "-arch", "arm64", "-fixups", str(binary)]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as process:
        result = Counter()
        for line in process.stdout:
            fields = line.split(None, 4)
            if len(fields) >= 4 and fields[0].startswith(b"__"):
                result[fields[3]] += 1
    if process.returncode or not result or set(result) - {b"rebase", b"bind", b"lazy-bind"}:
        raise ValueError(f"无法读取 {binary.name} 的完整 ARM64 重定位列表。")
    return result[b"rebase"], result[b"bind"] + result[b"lazy-bind"]


def main():
    parser = argparse.ArgumentParser(description="本机核对重定位与符号绑定数量。")
    parser.add_argument("log", type=Path)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--game", choices=("2077", "bg3"), default="2077")
    args = parser.parse_args()
    use_bg3 = args.game == "bg3"
    folder = args.source or (bg3.DEFAULT if use_bg3 else game.DEFAULT)
    if use_bg3:
        bg3.inventory(folder)
        bg3.verify_install(folder)
        images = bg3.images()
    else:
        game.check_game(folder)
        images = [game.ORIGINAL] + [game.FRAMEWORKS / name for name in sorted(game.LIBRARIES)]
    log = args.log.read_text(errors="replace")
    for image in images:
        label = "resolved" if image == images[0] else r"\S*/" + re.escape(image.name)
        binary = folder / image
        classic = use_bg3 and b"LC_DYLD_INFO_ONLY" in subprocess.check_output(["otool", "-arch", "arm64", "-l", binary])
        expected = classic_counts(binary) if classic else counts(binary)
        found = re.findall(r"^\[native\] " + label + r" rebases=(\d+) binds=(\d+)$", log, re.M)
        if len(found) != 1 or tuple(map(int, found[0])) != expected:
            raise SystemExit(f"{image.name} 的重定位记录缺失、重复或与 Xcode 不一致。")
        print(f"{image.name}  {expected[0]} 项重定位，{expected[1]} 项绑定")


if __name__ == "__main__":
    main()
