#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

"""Run the restored DXMT DynamicBuffer implementation on the host."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def build(native, work, sanitizer, non_pe=False):
    src = native / "dxmt/src"
    impl = src / "dxmt"
    work.mkdir()
    for name in ("dxmt_dynamic.cpp", "dxmt_dynamic.hpp", "dxmt_mem_census.hpp", "dxmt_opt_policy.hpp",
                 "DeckDynamicReuse.hpp"):
        if (impl / name).exists():
            shutil.copyfile(impl / name, work / name)
    header = (impl / "dxmt_buffer.hpp").read_text()
    start = header.index("enum class BufferAllocationFlag")
    (work / "allocation_flags.hpp").write_text(header[start:header.index("};", start) + 2])
    (work / "log").mkdir()
    for name in ("Metal.hpp", "dxmt_buffer.hpp", "dxmt_texture.hpp", "log/log.hpp", "util_env.hpp"):
        (work / name).touch()
    exe = work / "dynamic"
    flags = ["-O3"] if not sanitizer else [
        "-O1", "-g", "-fno-omit-frame-pointer", "-fsanitize=" + sanitizer, "-fno-sanitize-recover=all"]
    if not non_pe and (work / "DeckDynamicReuse.hpp").is_file():
        flags.append("-DTEST_PERIODIC=1")
        if "uint32_t promote(" in (work / "DeckDynamicReuse.hpp").read_text():
            flags.append("-DTEST_SLICES=1")
    if non_pe:
        flags.append("-DTEST_NON_PE=1")
    subprocess.run(["xcrun", "--sdk", "macosx", "clang++", "-std=c++20", "-fobjc-arc",
                    "-Wall", "-Wextra", "-Werror", *flags, "-I", work, "-I", src / "util",
                    "-I", src / "winemetal", HERE / "DeckDynamicReuseTest.mm",
                    "-framework", "Metal", "-framework", "Foundation", "-o", exe], check=True)
    return exe


def run(exe, mode, keep=None, burst=None, kb=None, *args, slices=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("DXMT_DYN_")}
    for key, value in (("KEEP", keep), ("BURST", burst), ("KEEP_KB", kb), ("SLICES", slices)):
        if value is not None:
            env["DXMT_DYN_" + key] = str(value)
    env.pop("DXMT_REMOTE_METAL", None)
    if mode == "remote":
        env["DXMT_REMOTE_METAL"] = "1"
    if mode == "trace":
        env["DXMT_DYN_REUSE_TRACE"] = "1"
    if mode == "gpu":
        env["MTL_DEBUG_LAYER"] = "1"
    if mode in ("cpu", "metal", "upload"):
        return subprocess.check_output([exe, mode, *map(str, args)], env=env, text=True)
    subprocess.run([exe, mode, *map(str, args)], env=env, check=True)


def benchmark(args, root):
    """Alternate A/B ordering. Every process reads its own immutable options."""
    exe = build(args.native, root / "candidate", None)
    original = build(args.original, root / "original", None) if args.original else exe
    pairs = [("original" if args.original else "disabled", original, None if args.original else 0),
             ("patched", exe, None)]
    # A Present plus three completions increment the default poll counter four
    # times per frame. Use a 15-frame interval as a reproducible approximation.
    cases = [
        ("skew", 1, 4, 4096, None), ("jitter", 1, 7, 4096, None),
        ("scatter", 1, 7, 4096, None), ("interleaved", 1, 4, 4096, None),
        ("spikes", 1, 7, 4096, None), ("single", 1, 4, 4096, None),
        ("small", 1, 4, 4096, None), ("skew", 1, 4, 4096, 4096),
        ("skew", 1, 4, None, None), ("jitter", 1, 7, None, None),
        ("jitter", 0, 7, 4096, None), ("skew", 2, 4, 4096, None),
    ]
    with args.output.open("x", encoding="utf-8") as out:
        out.write("round,build,mode,keep,keep_kb,shape,tier,frames,bytes,lag,interval,requests,"
                  "hit_pct,fresh,alloc_drop,sweep_drop,live_max,live_mean,metal_peak_mib,metal_mean_mib,"
                  "mean_ms,p50_ms,p99_ms,mean_thread_ms\n")
        for k in range(args.rounds):
            for shape, tier, lag, keep, kb in cases:
                for name, program, burst in (pairs if k % 2 == 0 else reversed(pairs)):
                    result = run(program, args.benchmark, keep, burst, kb, shape, tier,
                                 args.frames, 7168, lag, 15 if tier else 0)
                    out.write(f"{k + 1},{name},{args.benchmark},{keep or ''},{kb or ''}," + result)
                    out.flush()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path)
    parser.add_argument("--tsan", action="store_true")
    parser.add_argument("--gpu", action="store_true", help="verify actual Metal blits with API validation")
    parser.add_argument("--benchmark", choices=["cpu", "metal", "upload"],
                        help="host-only A/B, with fake backing, Metal storage, or Metal storage plus memcpy")
    parser.add_argument("--original", type=Path, help="restored baseline, otherwise toggle DXMT_DYN_BURST")
    parser.add_argument("--output", type=Path, help="new CSV file for the benchmark")
    parser.add_argument("--frames", type=int, default=180)
    parser.add_argument("--rounds", type=int, default=5)
    args = parser.parse_args()
    if args.benchmark and (not args.output or args.frames < 1 or args.rounds < 1 or args.gpu or args.tsan):
        parser.error("--benchmark needs --output and positive counts. Run --gpu / --tsan separately.")
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        if args.benchmark:
            benchmark(args, root)
            return
        sanitizer = "thread" if args.tsan else "address,undefined"
        exe = build(args.native, root / "pe", sanitizer)
        run(exe, "legacy", 4096, 0)
        run(exe, "slices", 4096, slices=8)
        run(exe, "slices", slices=8)
        run(exe, "noslices", 4096, 0, slices=8)
        run(exe, "noslices", 4096, slices="8oops")
        run(exe, "noslices", 4096, slices=17)
        run(exe, "noslices", 0, slices=8)
        run(exe, "noslices", 4096, 1, 0, slices=8)
        run(exe, "burst", 4096)
        run(exe, "auto")
        run(exe, "trace", 4096, 0)
        run(exe, "remote", 4096)
        run(exe, "remote", 4096, slices=8)
        run(exe, "budget", 4096, 1, 4096)
        run(exe, "off", 0)
        run(exe, "off", 4096, 1, 0)
        run(exe, "off", 1)
        run(build(args.native, root / "other", sanitizer, non_pe=True), "legacy", 4096)
        if args.gpu:
            run(exe, "gpu", 4096, 0)
            run(exe, "gpu", 4096)
            run(exe, "gpu", 4096, slices=8)
        print("DXMT DynamicBuffer host regression passed (" + sanitizer + ")")


if __name__ == "__main__":
    main()
