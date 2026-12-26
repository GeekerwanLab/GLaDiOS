#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Inventory the restored host's compile sources, not a licence determination."""
from __future__ import annotations

import argparse
from collections import Counter
import csv
import hashlib
import json
from pathlib import Path
import re
import subprocess

MATERIAL = "BCD Material: additional terms under GPL-3.0 section 7 apply; see LICENSE-BCD.md."


def evidence(data: bytes) -> str:
    # "Not BCD Material" appears in upstream files. A prefix, a Swift type
    # named BCD... or an attribution elsewhere is not the actual marker.
    header = data[:16384].decode("utf-8-sig", errors="replace").splitlines()[:65]
    if any(line.strip(" \t/*") == MATERIAL for line in header):
        return "BCD Material"
    if any(re.search(r"modified by (?:BCD\b|thebcd69\b)", line, re.I) for line in header):
        return "BCD 修改标注"
    if any(re.search(r"thebcd69|copyright .{0,45}\bBCD\b", line, re.I) for line in header):
        return "作者或仓库标识"
    return "未检出上述标记"


def sources(project: dict) -> list[Path]:
    objects = project["objects"]
    root = objects[project["rootObject"]]["mainGroup"]
    target, = (t for t in objects.values() if t["isa"] == "PBXNativeTarget" and t["name"] == "Madeira")
    phase, = (objects[k] for k in target["buildPhases"] if objects[k]["isa"] == "PBXSourcesBuildPhase")
    parents = {}
    for key, group in objects.items():
        if group["isa"] == "PBXGroup":
            for item in group["children"]:
                parents.setdefault(item, set()).add(key)

    result = set()
    for entry in phase["files"]:
        ref = objects[entry]["fileRef"]
        path = Path()
        visited = set()
        while ref != root:
            node = objects[ref]
            if ref in visited or node["sourceTree"] != "<group>" or len(parents.get(ref, ())) != 1:
                raise ValueError("无法唯一定位编译源文件，检查 Xcode 分组。")
            visited.add(ref)
            part = Path(node.get("path", ""))
            if part.is_absolute() or ".." in part.parts:
                raise ValueError("编译源文件超出工程范围。")
            path = part / path
            ref, = parents[ref]
        result.add(path)
    if not result:
        raise ValueError("主目标没有编译源文件。")
    return sorted(result)


def inventory(project: dict, app: Path, stock: Path | None = None) -> list[tuple[str, ...]]:
    rows = []
    for path in sources(project):
        current = app / path
        if not current.resolve().is_relative_to(app.resolve()) or not current.is_file():
            raise ValueError(f"缺失或越界的编译源文件 {path}")
        data = current.read_bytes()
        status = "未比较"
        if stock is not None:
            old = stock / path
            if not old.resolve().is_relative_to(stock.resolve()):
                raise ValueError(f"基线文件超出范围 {path}")
            if not old.exists():
                status = "基线无同路径文件"
            else:
                status = "内容相同" if old.read_bytes() == data else "内容已变更"
        rows.append((path.as_posix(), evidence(data), status, hashlib.sha256(data).hexdigest()))
    return rows


def main():
    parser = argparse.ArgumentParser(description="按还原后 Xcode 主目标的编译清单核对源文件标记。")
    parser.add_argument("native", type=Path, help="restore.py 输出目录")
    parser.add_argument("--stock", type=Path, help="可选的、已核验的 BCD 基线目录")
    parser.add_argument("--csv", type=Path, help="将明细保存到新文件")
    args = parser.parse_args()
    app = args.native / "app"
    if args.stock and not (args.stock / "app/Madeira").is_dir():
        parser.error("基线目录中没有 app/Madeira。")
    pbx = app / "Madeira.xcodeproj/project.pbxproj"
    project = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(pbx)]))
    rows = inventory(project, app, args.stock / "app" if args.stock else None)
    print(f"主目标编译清单共 {len(rows)} 个不同路径。")
    for label, count in Counter(r[1] for r in rows).most_common():
        print(f"{label}  {count}")
    if args.stock:
        for label, count in Counter(r[2] for r in rows).most_common():
            print(f"{label}  {count}")
    if args.csv:
        with args.csv.open("x", encoding="utf-8-sig", newline="") as file:
            out = csv.writer(file)
            out.writerow(("工程路径", "文件头标记", "与同路径基线比较", "SHA-256"))
            out.writerows(rows)
    print("仅统计主目标源文件。无标记不能证明来源独立，静态库、扩展与打包资源需单独核对。")


if __name__ == "__main__":
    main()
