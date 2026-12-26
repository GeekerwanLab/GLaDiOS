#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare a trusted GLaDiOS IPA with verified source and an optional older IPA."""
from __future__ import annotations

import argparse
from collections import defaultdict
import csv
import hashlib
import json
import os
from pathlib import Path
import stat
import zipfile

PREFIX = "Payload/Madeira.app/"


def digest(stream):
    result = hashlib.sha256()
    while block := stream.read(1 << 20):
        result.update(block)
    return result.hexdigest()


def payload(ipa: Path):
    """Hash regular bundle files in place. Never unpack the IPA or follow links."""
    entries = {}
    seen = set()
    with zipfile.ZipFile(ipa) as archive:
        for item in archive.infolist():
            if not item.filename.startswith(PREFIX) or item.is_dir():
                continue
            name = item.filename[len(PREFIX):]
            if (name in seen or any(part in ("", ".", "..") for part in name.split("/"))
                    or "\\" in name or item.orig_filename != item.filename):
                raise ValueError("IPA 内路径无效或重复。")
            seen.add(name)
            kind = stat.S_IFMT(item.external_attr >> 16)
            if kind == stat.S_IFLNK:
                continue
            if kind not in (0, stat.S_IFREG):
                raise ValueError("IPA 内含特殊文件。")
            with archive.open(item) as stream:
                entries[name] = (item.file_size, digest(stream))
    if not entries:
        raise ValueError("IPA 内没有 Madeira.app 的普通文件。")
    return entries


def index_stock(stock: Path, wanted: set):
    """Read matching sizes only. Skip links, empty files and special files."""
    if stock.is_symlink() or not (stock / "app/Madeira").is_dir():
        raise ValueError("需要已校验的 BCD 原始源码目录。")
    result = defaultdict(list)
    sizes = {size for size, _ in wanted if size}

    def fail(error):
        raise error

    for folder, _, files in os.walk(stock, onerror=fail, followlinks=False):
        for name in files:
            path = Path(folder) / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_size not in sizes:
                continue
            with path.open("rb") as stream:
                key = (info.st_size, digest(stream))
            if key in wanted:
                result[key].append(path.relative_to(stock).as_posix())
    return result


def inventory(ipa: Path, stock: Path, previous: Path | None = None):
    current = payload(ipa)
    original = index_stock(stock, set(current.values()))
    old = defaultdict(list)
    if previous:
        for name, key in payload(previous).items():
            if key[0]:
                old[key].append(name)
    for name, key in sorted(current.items()):
        yield name, *key, sorted(original[key]), sorted(old[key])


def write_report(path: Path, rows):
    with path.open("x", encoding="utf-8-sig", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(("IPA 内路径", "字节", "SHA-256", "原始源码中内容相同的路径", "对照 IPA 中内容相同的路径"))
        for name, size, sha, source, prior in rows:
            # Quote spreadsheet formulas. JSON arrays preserve multiple matches.
            if name.lstrip().startswith(("=", "+", "-", "@")):
                name = "'" + name
            writer.writerow((name, size, sha, json.dumps(source, ensure_ascii=False),
                             json.dumps(prior, ensure_ascii=False)))


def main():
    parser = argparse.ArgumentParser(description="逐文件核对 GLaDiOS 的 IPA，包含嵌入扩展及资源。")
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--stock", required=True, type=Path, help="已校验的 BCD 原始源码目录")
    parser.add_argument("--previous", type=Path, help="可选的对照版 IPA")
    parser.add_argument("--csv", type=Path, help="将明细保存到新文件")
    args = parser.parse_args()
    rows = list(inventory(args.ipa, args.stock, args.previous))
    print(f"安装包普通文件 {len(rows)} 个，内容与原始源码目录一致的有 {sum(bool(r[3]) for r in rows)} 个。")
    if args.previous:
        print(f"内容与对照 IPA 一致的有 {sum(bool(r[4]) for r in rows)} 个。")
    if args.csv:
        write_report(args.csv, rows)
    print("按大小和 SHA-256 匹配，排除链接，空文件不参与匹配。结果不能判定权属或排除改写、重签和静态链接。")


if __name__ == "__main__":
    main()
