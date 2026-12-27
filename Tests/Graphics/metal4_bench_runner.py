#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

"""Anti-optimism multi-process ABBA/BAAB benchmark runner for DeckMetal4Bench.

Enforces >=8 fresh processes per arm (default --pairs 4), full tail metrics
(p50/p95/p99/max/sum/over100/near4s), cold-start frame0/init/drain/process wall,
per-frame pixel checksum verification, GPU feedback integrity (done/timed/untimed),
admission & wasted-work telemetry, and zero survivorship bias on failures/timeouts.
"""
import argparse
from array import array
import csv
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import time

STALL_MS = 2000.0
NEAR4S_MS = 3500.0


def dist_stats(samples):
    ordered = sorted(samples)
    if not ordered:
        return {
            "p50_ms": None, "p95_ms": None, "p99_ms": None, "max_ms": None,
            "sum_ms": None, "over100": 0, "near4s": 0, "stalled_frames": 0,
        }
    n = len(ordered)
    return {
        "p50_ms": ordered[math.ceil(0.50 * n) - 1],
        "p95_ms": ordered[math.ceil(0.95 * n) - 1],
        "p99_ms": ordered[math.ceil(0.99 * n) - 1],
        "max_ms": ordered[-1],
        "sum_ms": sum(ordered),
        "over100": sum(x > 100.0 for x in ordered),
        "near4s": sum(x >= NEAR4S_MS for x in ordered),
        "stalled_frames": sum(x >= STALL_MS for x in ordered),
    }


def fmt(val, digits=3):
    if val is None:
        return "NA"
    if isinstance(val, int):
        return str(val)
    return f"{val:.{digits}f}"


def compile_bench(repo_root, winemetal_inc, out_bin, mrc=True, opt="-O2", asan=False):
    bench_src = Path(__file__).resolve().parent / "DeckMetal4Bench.m"
    env = dict(os.environ)
    if not env.get("DEVELOPER_DIR") and Path("/Applications/Xcode27.app/Contents/Developer").is_dir():
        env["DEVELOPER_DIR"] = "/Applications/Xcode27.app/Contents/Developer"
    cmd = [
        "xcrun", "--sdk", "macosx", "clang",
        "-mmacosx-version-min=27.0",
        "-fno-objc-arc" if mrc else "-fobjc-arc",
        opt, "-Wall", "-Wextra", "-Werror",
        "-Wno-unused-function", "-Wno-deprecated-declarations",
        f"-I{repo_root / 'Runtime/Graphics'}",
        f"-I{winemetal_inc}",
        str(bench_src),
        "-framework", "Foundation", "-framework", "Metal",
        "-o", str(out_bin),
    ]
    if asan:
        cmd[6:6] = ["-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=all"]
    t0 = time.monotonic()
    subprocess.run(cmd, check=True, env=env)
    return time.monotonic() - t0


def parse_bench_log(log_path):
    meta = {}
    series = array("d")
    series_ok = True
    for line in log_path.read_text(errors="replace").splitlines():
        if line.startswith("BENCH_RESULT "):
            for tok in line.split()[1:]:
                if "=" in tok:
                    k, v = tok.split("=", 1)
                    meta[k] = v
        elif line.startswith("SERIES "):
            fields = line.split()
            try:
                off = int(fields[1])
                if off != len(series):
                    series_ok = False
                    continue
                vals = [float(x) for x in fields[2:]]
                if not all(math.isfinite(x) and x >= 0.0 for x in vals):
                    series_ok = False
                    continue
                series.extend(vals)
            except (ValueError, IndexError):
                series_ok = False
    return meta, series, series_ok


def parse_arm_spec(spec):
    """Parse --arm NAME=REPO_OR_BIN[:ENV1=VAL1,ENV2=VAL2] or NAME=bin:/path[:ENV...]."""
    if "=" not in spec:
        raise ValueError(f"bad --arm {spec!r}; expected NAME=REPO_OR_BIN[:ENV1=VAL1,...]")
    name, rest = spec.split("=", 1)
    if not name:
        raise ValueError(f"empty arm name in {spec!r}")
    is_explicit_bin = False
    if rest.startswith("bin:"):
        is_explicit_bin = True
        rest = rest[4:]
    env_overrides = {}
    path_part = rest
    if ":" in rest:
        cand_path, cand_env = rest.rsplit(":", 1)
        if cand_env and all("=" in kv for kv in cand_env.split(",")):
            path_part = cand_path
            for kv in cand_env.split(","):
                ek, ev = kv.split("=", 1)
                if not ek or any(ch.isspace() for ch in ek):
                    raise ValueError(f"invalid env key {ek!r} in --arm {spec!r}")
                env_overrides[ek] = ev
    if not path_part:
        raise ValueError(f"empty path in --arm {spec!r}")
    return name, is_explicit_bin, Path(path_part), env_overrides


def fmt_env(env_overrides):
    if not env_overrides:
        return ""
    return ",".join(f"{k}={env_overrides[k]}" for k in sorted(env_overrides))


def get_loadavg_1m():
    try:
        return os.getloadavg()[0]
    except OSError:
        return 0.0


def wait_for_quiet(max_load, timeout_s, label):
    load1 = get_loadavg_1m()
    if max_load is None or load1 <= max_load:
        return load1, 0.0, False
    t0 = time.monotonic()
    print(f"[quiet] {label}: loadavg_1m={load1:.2f} > {max_load:.2f}; waiting up to {timeout_s:.0f}s...",
          file=sys.stderr, flush=True)
    while load1 > max_load:
        elapsed = time.monotonic() - t0
        if elapsed >= timeout_s:
            print(f"[quiet-timeout] {label}: proceeding under contention loadavg_1m={load1:.2f} > {max_load:.2f} after {elapsed:.1f}s",
                  file=sys.stderr, flush=True)
            return load1, elapsed, True
        time.sleep(min(2.0, max(0.2, timeout_s - elapsed)))
        load1 = get_loadavg_1m()
    elapsed = time.monotonic() - t0
    print(f"[quiet] {label}: settled to loadavg_1m={load1:.2f} <= {max_load:.2f} after {elapsed:.1f}s",
          file=sys.stderr, flush=True)
    return load1, elapsed, False


def default_suite(fast=False):
    """Canonical G10/G11 benchmark matrix covering W1, W2, W3, W4, W5."""
    if fast:
        return [
            {"id": "W1_d256",  "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "32", "--draws", "256", "--depth", "1", "--working-set", "640"]},
            {"id": "W1_d1024", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "32", "--draws", "1024", "--depth", "1", "--working-set", "640"]},
            {"id": "W1_d1024_ws1536", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "32", "--draws", "1024", "--depth", "1", "--unique-buffers", "1536"]},
            {"id": "W1_d1024_ws1536_autores", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "16", "--draws", "1024", "--depth", "1", "--unique-buffers", "1536", "--auto-res"]},
            {"id": "W2_d4",    "workload": "w2", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "32", "--depth", "4", "--rounds", "8"]},
            {"id": "W3_cpu_open", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
             "args": ["--frames", "32", "--schedule", "cpu_open"]},
            {"id": "W3_cpu_open_r8", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
             "args": ["--frames", "32", "--schedule", "cpu_open", "--rounds", "8"]},
            {"id": "W3_cpu_open_r16", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
             "args": ["--frames", "24", "--schedule", "cpu_open", "--rounds", "16"]},
            {"id": "W3_cpu_open_heavy", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
             "args": ["--frames", "16", "--schedule", "cpu_open", "--rounds", "40", "--draws", "4"]},
            {"id": "W3_gpu_busy", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
             "args": ["--frames", "32", "--schedule", "gpu_busy"]},
            {"id": "W4_cold", "workload": "w4", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "16", "--depth", "4", "--rounds", "4", "--cold-ref"]},
            {"id": "W4_sustained", "workload": "w4", "variants": ["m3", "m4_op58"],
             "args": ["--frames", "128", "--depth", "8", "--rounds", "4"]},
            {"id": "W5_blit_burst", "workload": "w5", "variants": ["m3", "m4_op58", "m4_split"],
             "args": ["--frames", "32", "--depth", "4", "--rounds", "4"]},
        ]
    return [
        {"id": "W1_d256",  "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--draws", "256", "--depth", "1", "--working-set", "640"]},
        {"id": "W1_d1024", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--draws", "1024", "--depth", "1", "--working-set", "640"]},
        {"id": "W1_d1024_ws1536", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--draws", "1024", "--depth", "1", "--unique-buffers", "1536"]},
        {"id": "W1_d1024_ws1536_autores", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--draws", "1024", "--depth", "1", "--unique-buffers", "1536", "--auto-res"]},
        {"id": "W1_d4096", "workload": "w1", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "64", "--draws", "4096", "--depth", "1", "--working-set", "640"]},
        {"id": "W2_d1",    "workload": "w2", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--depth", "1", "--rounds", "8"]},
        {"id": "W2_d4",    "workload": "w2", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--depth", "4", "--rounds", "8"]},
        {"id": "W2_d8",    "workload": "w2", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--depth", "8", "--rounds", "8"]},
        {"id": "W3_cpu_open",       "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "256", "--schedule", "cpu_open"]},
        {"id": "W3_cpu_open_r8",    "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "128", "--schedule", "cpu_open", "--rounds", "8"]},
        {"id": "W3_cpu_open_r16",   "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "96", "--schedule", "cpu_open", "--rounds", "16"]},
        {"id": "W3_cpu_open_heavy", "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "64", "--schedule", "cpu_open", "--rounds", "40", "--draws", "4"]},
        {"id": "W3_gpu_busy",       "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "128", "--schedule", "gpu_busy"]},
        {"id": "W3_gap16_in",       "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "256", "--schedule", "gap16_inphase"]},
        {"id": "W3_gap16_out",      "workload": "w3", "variants": ["direct_m3", "g10_guard", "pega_gate"],
         "args": ["--frames", "256", "--schedule", "gap16_outphase"]},
        {"id": "W4_cold",           "workload": "w4", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "64", "--depth", "4", "--rounds", "4", "--cold-ref"]},
        {"id": "W4_sustained",      "workload": "w4", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "2048", "--depth", "8", "--rounds", "4"]},
        {"id": "W5_blit_burst",     "workload": "w5", "variants": ["m3", "m4_op58", "m4_split"],
         "args": ["--frames", "128", "--depth", "4", "--rounds", "8"]},
    ]


def build_abba_baab(items, pairs):
    sched = []
    for p in range(pairs):
        if p % 2 == 0:
            sched.extend(items)
            sched.extend(reversed(items))
        else:
            sched.extend(reversed(items))
            sched.extend(items)
    return sched


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("out_dir", type=Path, help="new output directory for logs, CSV, JSON")
    ap.add_argument("--src", type=Path, required=True, help="restored BCD/DXMT src directory (for winemetal.h)")
    ap.add_argument("--arm", action="append", metavar="NAME=REPO_OR_BIN[:ENV1=VAL1,...]",
                    help="arm spec: NAME=/path/to/repo[:K=V,...] or NAME=[bin:]/path/to/exec[:K=V,...]; repeatable")
    ap.add_argument("--pairs", type=int, default=4,
                    help="ABBA/BAAB pairs per case (2*pairs fresh processes; default 4 => 8 procs)")
    ap.add_argument("--only", nargs="+", help="filter case IDs (e.g. W1_d1024 W3_cpu_open W5_blit_burst)")
    ap.add_argument("--variants", nargs="+", help="filter variants within selected cases (e.g. m3 m4_op58)")
    ap.add_argument("--pega-min-score", type=int, default=None,
                    help="override W3 PEGA cost-model minimum work score (passed as --pega-min-score)")
    ap.add_argument("--pega-crossover", action="store_true",
                    help="preset W3 crossover sweep: expand repo into s0/s64/s128 (BENCH_PEGA_MIN_SCORE=0,64,128)")
    ap.add_argument("--wait-quiet", type=float, default=None, metavar="MAX_LOAD",
                    help="wait before cases until 1m host loadavg <= MAX_LOAD (always logged & labeled)")
    ap.add_argument("--wait-quiet-timeout", type=float, default=120.0,
                    help="max seconds to wait per check for --wait-quiet before proceeding labeled contended")
    ap.add_argument("--validate", action="store_true",
                    help="run correctness validation pass with MTL_DEBUG_LAYER=1 (smaller frames, 1 pair)")
    ap.add_argument("--asan", action="store_true", help="compile binaries with ASan/UBSan")
    ap.add_argument("--arc", action="store_true", help="compile with ARC instead of production MRC")
    ap.add_argument("--timeout", type=float, default=180.0, help="per-process timeout seconds")
    args = ap.parse_args()

    if args.pairs < 1:
        ap.error("--pairs must be >= 1")
    if args.wait_quiet is not None and args.wait_quiet <= 0.0:
        ap.error("--wait-quiet must be > 0")
    winemetal_inc = args.src.resolve() / "dxmt/src/winemetal"
    if not (winemetal_inc / "winemetal.h").is_file():
        ap.error(f"missing {winemetal_inc / 'winemetal.h'}")

    args.out_dir.mkdir(parents=True, exist_ok=False)
    bin_dir = args.out_dir / "bin"
    bin_dir.mkdir()

    default_repo = Path(__file__).resolve().parents[2]
    if args.pega_crossover and not args.arm:
        arm_specs = [
            f"s0={default_repo}:BENCH_PEGA_MIN_SCORE=0",
            f"s64={default_repo}:BENCH_PEGA_MIN_SCORE=64",
            f"s128={default_repo}:BENCH_PEGA_MIN_SCORE=128",
        ]
    else:
        arm_specs = args.arm or [f"local={default_repo}"]
    arms = []
    arm_meta = []
    seen = set()
    compiled_by_repo = {}
    for spec in arm_specs:
        try:
            name, is_explicit_bin, raw_path, env_overrides = parse_arm_spec(spec)
        except ValueError as exc:
            ap.error(str(exc))
        if name in seen:
            ap.error(f"duplicate arm {name!r}")
        seen.add(name)
        resolved = raw_path.resolve()
        if is_explicit_bin or resolved.is_file():
            if not resolved.is_file():
                ap.error(f"missing binary {resolved}")
            exe = resolved
            src_repo = None
        else:
            if not (resolved / "Runtime/Graphics").is_dir():
                ap.error(f"invalid repo or binary path {resolved} for arm {name!r}")
            src_repo = str(resolved)
            if resolved in compiled_by_repo:
                exe = compiled_by_repo[resolved]
                print(f"[build] arm={name} reusing compiled binary -> {exe} env={fmt_env(env_overrides) or 'none'}", flush=True)
            else:
                exe = bin_dir / f"bench-{name}"
                dt = compile_bench(resolved, winemetal_inc, exe, mrc=not args.arc,
                                   opt="-O1" if args.asan else "-O2", asan=args.asan)
                compiled_by_repo[resolved] = exe
                print(f"[build] arm={name} mrc={int(not args.arc)} asan={int(args.asan)} compiled in {dt:.3f}s -> {exe} env={fmt_env(env_overrides) or 'none'}", flush=True)
        arms.append((name, exe, env_overrides))
        arm_meta.append({
            "name": name, "binary": str(exe), "source_repo": src_repo,
            "env": env_overrides, "env_str": fmt_env(env_overrides),
        })

    cases = default_suite(fast=args.validate)
    if args.pega_crossover and not args.only:
        args.only = ["W3_cpu_open", "W3_cpu_open_r8", "W3_cpu_open_r16", "W3_cpu_open_heavy", "W3_gpu_busy"]
    if args.only:
        want = set(args.only)
        cases = [c for c in cases if c["id"] in want]
        if not cases:
            ap.error(f"no cases matched --only {args.only}")
    if args.variants:
        want_v = set(args.variants)
        filtered = []
        for c in cases:
            vs = [v for v in c["variants"] if v in want_v]
            if vs:
                filtered.append({**c, "variants": vs})
        cases = filtered
        if not cases:
            ap.error(f"no cases/variants matched --variants {args.variants}")

    pairs = 1 if args.validate else args.pairs
    base_env = dict(os.environ)
    base_env["MTL_DEBUG_LAYER"] = "1" if args.validate else "0"
    load_threshold = args.wait_quiet if args.wait_quiet is not None else 4.0

    run_cols = [
        "seq", "case_id", "arm", "arm_env", "workload", "variant", "schedule", "rc", "ok",
        "n", "target", "bad_frames", "gpu_errors", "faulted",
        "m4_done", "m4_timed", "m4_untimed", "raw_fb_stalls", "stalled_frames",
        "process_ms", "init_ms", "frame0_ms", "loop_ms", "drain_ms", "peak_rss_kb", "cold_ref",
        "loadavg_before", "loadavg_after", "loadavg_1m", "host_state",
        "cpu_encode_sum_ms", "gpu_sum_ms", "alloc_waits", "alloc_resets",
        "intra_barriers", "queue_barriers",
        "candidates", "m4_admitted", "m3_replayed", "precheck_reject", "pega_cost_reject", "lock_reject",
        "wasted_prepares", "prepare_cancels", "work_score", "pega_min_score",
        "p50_ms", "p95_ms", "p99_ms", "max_ms", "sum_ms", "over100", "near4s",
    ]
    summary_cols = [
        "case_id", "arm", "arm_env", "variant", "procs", "procs_ok", "failed", "timeouts", "faulted",
        "n", "target_total", "bad_frames", "gpu_errors",
        "m4_done", "m4_timed", "m4_untimed", "raw_fb_stalls", "stalled_frames",
        "process_ms", "init_p50_ms", "frame0_p50_ms", "frame0_max_ms",
        "loop_ms", "drain_ms", "rss_p50_kb", "rss_max_kb", "cold_ref",
        "cpu_encode_sum_ms", "gpu_sum_ms", "effective_fps",
        "max_loadavg", "contended_procs", "host_state",
        "p50_ms", "p95_ms", "p99_ms", "max_ms", "sum_ms", "over100", "near4s",
        "alloc_waits", "alloc_resets", "intra_barriers", "queue_barriers",
        "candidates", "m4_admitted", "admit_pct", "m3_replayed", "precheck_reject", "pega_cost_reject",
        "lock_reject", "wasted_prepares", "prepare_cancels", "work_score", "pega_min_score",
    ]

    seq_num = 0
    all_summary = []
    any_fail = 0
    total_contended = 0
    total_procs = 0

    with (args.out_dir / "runs.csv").open("x", newline="") as rf:
        rw = csv.writer(rf)
        rw.writerow(run_cols)

        for case in cases:
            cid = case["id"]
            wl = case["workload"]
            wait_for_quiet(args.wait_quiet, args.wait_quiet_timeout, cid)
            items = [(arm_name, exe, arm_env, var)
                     for var in case["variants"]
                     for arm_name, exe, arm_env in arms]
            schedule = build_abba_baab(items, pairs)
            buckets = {}
            for arm_name, _, arm_env, var in items:
                buckets[(arm_name, var)] = {
                    "arm_env": fmt_env(arm_env),
                    "series": array("d"), "init_ms": array("d"), "frame0_ms": array("d"),
                    "peak_rss_kb": array("d"), "cold_ref": 0,
                    "procs": 0, "procs_ok": 0, "failed": 0, "timeouts": 0, "faulted": 0,
                    "target_total": 0, "verified_frames": 0,
                    "bad_frames": 0, "gpu_errors": 0,
                    "m4_done": 0, "m4_timed": 0, "m4_untimed": 0,
                    "raw_fb_stalls": 0, "stalled_frames": 0,
                    "process_ms": 0.0, "loop_ms": 0.0, "drain_ms": 0.0,
                    "max_loadavg": 0.0, "contended_procs": 0,
                    "cpu_encode_sum_ms": 0.0, "gpu_sum_ms": 0.0,
                    "alloc_waits": 0, "alloc_resets": 0,
                    "intra_barriers": 0, "queue_barriers": 0,
                    "candidates": 0, "m4_admitted": 0, "m3_replayed": 0,
                    "precheck_reject": 0, "pega_cost_reject": 0, "lock_reject": 0,
                    "wasted_prepares": 0, "prepare_cancels": 0,
                    "work_score": 0, "pega_min_score": 0,
                }

            for arm_name, exe, arm_env, var in schedule:
                cmd = [str(exe), "--workload", wl, "--variant", var, *case["args"], "--series"]
                if wl == "w3" and args.pega_min_score is not None:
                    cmd.extend(["--pega-min-score", str(args.pega_min_score)])
                proc_env = dict(base_env)
                proc_env.update(arm_env)
                log = args.out_dir / f"{seq_num:04d}-{cid}-{arm_name}-{var}.log"
                load_before = get_loadavg_1m()
                with log.open("xb") as stream:
                    t0 = time.monotonic_ns()
                    try:
                        rc = subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT,
                                            timeout=args.timeout, env=proc_env).returncode
                    except subprocess.TimeoutExpired:
                        rc = "timeout"
                    proc_ms = (time.monotonic_ns() - t0) / 1e6
                load_after = get_loadavg_1m()
                load1 = max(load_before, load_after)
                is_contended = load1 > load_threshold
                host_state = "contended" if is_contended else "quiet"
                total_procs += 1
                total_contended += int(is_contended)

                meta, ser, ser_ok = parse_bench_log(log)
                target = int(meta.get("target", case["args"][case["args"].index("--frames") + 1]))
                n_obs = int(meta["n"]) if "n" in meta else len(ser)
                bad = int(meta.get("bad_frames", 0))
                gerr = int(meta.get("gpu_errors", 0))
                flt = int(meta.get("faulted", 0))
                ok = (rc == 0 and bool(meta) and ser_ok and len(ser) == target and n_obs == target
                      and bad == 0 and gerr == 0 and flt == 0)
                if not ok:
                    any_fail += 1

                d = dist_stats(ser)
                b = buckets[(arm_name, var)]
                b["procs"] += 1
                b["procs_ok"] += int(ok)
                b["failed"] += int(not ok)
                b["timeouts"] += int(rc == "timeout")
                b["faulted"] += int(flt != 0)
                b["target_total"] += target
                b["series"].extend(ser)
                if ok:
                    b["verified_frames"] += n_obs
                else:
                    b["verified_frames"] += max(0, n_obs - bad)
                b["bad_frames"] += bad
                b["gpu_errors"] += gerr
                b["m4_done"] += int(meta.get("m4_done", 0))
                b["m4_timed"] += int(meta.get("m4_timed", 0))
                b["m4_untimed"] += int(meta.get("m4_untimed", 0))
                b["raw_fb_stalls"] += int(meta.get("raw_fb_stalls", 0))
                st_f = max(d["stalled_frames"], int(meta.get("stalled_frames", 0)))
                b["stalled_frames"] += st_f
                b["process_ms"] += proc_ms
                if load1 > b["max_loadavg"]:
                    b["max_loadavg"] = load1
                b["contended_procs"] += int(is_contended)
                if "init_ms" in meta:
                    b["init_ms"].append(float(meta["init_ms"]))
                if "frame0_ms" in meta:
                    b["frame0_ms"].append(float(meta["frame0_ms"]))
                if "peak_rss_kb" in meta:
                    b["peak_rss_kb"].append(float(meta["peak_rss_kb"]))
                if "cold_ref" in meta:
                    b["cold_ref"] = int(meta["cold_ref"])
                b["loop_ms"] += float(meta.get("loop_ms", 0.0))
                b["drain_ms"] += float(meta.get("drain_ms", 0.0))
                b["cpu_encode_sum_ms"] += float(meta.get("cpu_encode_sum_ms", 0.0))
                b["gpu_sum_ms"] += float(meta.get("gpu_sum_ms", 0.0))
                b["alloc_waits"] += int(meta.get("alloc_waits", 0))
                b["alloc_resets"] += int(meta.get("alloc_resets", 0))
                b["intra_barriers"] += int(meta.get("intra_barriers", 0))
                b["queue_barriers"] += int(meta.get("queue_barriers", 0))
                b["candidates"] += int(meta.get("candidates", 0))
                b["m4_admitted"] += int(meta.get("m4_admitted", 0))
                b["m3_replayed"] += int(meta.get("m3_replayed", 0))
                b["precheck_reject"] += int(meta.get("precheck_reject", 0))
                b["pega_cost_reject"] += int(meta.get("pega_cost_reject", 0))
                b["lock_reject"] += int(meta.get("lock_reject", 0))
                b["wasted_prepares"] += int(meta.get("wasted_prepares", 0))
                b["prepare_cancels"] += int(meta.get("prepare_cancels", 0))
                if "work_score" in meta:
                    b["work_score"] = int(meta["work_score"])
                if "pega_min_score" in meta:
                    b["pega_min_score"] = int(meta["pega_min_score"])

                rw.writerow([
                    seq_num, cid, arm_name, b["arm_env"], wl, var, meta.get("schedule", ""), rc, int(ok),
                    len(ser), target, bad, gerr, flt,
                    meta.get("m4_done", ""), meta.get("m4_timed", ""), meta.get("m4_untimed", ""),
                    meta.get("raw_fb_stalls", ""), st_f,
                    f"{proc_ms:.3f}", meta.get("init_ms", ""), meta.get("frame0_ms", ""),
                    meta.get("loop_ms", ""), meta.get("drain_ms", ""),
                    meta.get("peak_rss_kb", ""), meta.get("cold_ref", ""),
                    f"{load_before:.2f}", f"{load_after:.2f}", f"{load1:.2f}", host_state,
                    meta.get("cpu_encode_sum_ms", ""), meta.get("gpu_sum_ms", ""),
                    meta.get("alloc_waits", ""), meta.get("alloc_resets", ""),
                    meta.get("intra_barriers", ""), meta.get("queue_barriers", ""),
                    meta.get("candidates", ""), meta.get("m4_admitted", ""), meta.get("m3_replayed", ""),
                    meta.get("precheck_reject", ""), meta.get("pega_cost_reject", ""), meta.get("lock_reject", ""),
                    meta.get("wasted_prepares", ""), meta.get("prepare_cancels", ""),
                    meta.get("work_score", ""), meta.get("pega_min_score", ""),
                    fmt(d["p50_ms"], 6), fmt(d["p95_ms"], 6), fmt(d["p99_ms"], 6),
                    fmt(d["max_ms"], 6), fmt(d["sum_ms"], 6), d["over100"], d["near4s"],
                ])
                rf.flush()
                seq_num += 1

            for arm_name, _, _, var in items:
                b = buckets[(arm_name, var)]
                d = dist_stats(b["series"])
                di = dist_stats(b["init_ms"])
                df0 = dist_stats(b["frame0_ms"])
                drss = dist_stats(b["peak_rss_kb"])
                eff_fps = b["verified_frames"] / (b["process_ms"] / 1000.0) if b["process_ms"] > 0 else 0.0
                admit_pct = (100.0 * b["m4_admitted"] / b["candidates"]) if b["candidates"] > 0 else 0.0
                b_host_state = "quiet" if b["contended_procs"] == 0 else "contended"
                row = {
                    "case_id": cid, "arm": arm_name, "arm_env": b["arm_env"], "variant": var,
                    "procs": b["procs"], "procs_ok": b["procs_ok"], "failed": b["failed"],
                    "timeouts": b["timeouts"], "faulted": b["faulted"],
                    "n": len(b["series"]), "target_total": b["target_total"],
                    "bad_frames": b["bad_frames"], "gpu_errors": b["gpu_errors"],
                    "m4_done": b["m4_done"], "m4_timed": b["m4_timed"], "m4_untimed": b["m4_untimed"],
                    "raw_fb_stalls": b["raw_fb_stalls"], "stalled_frames": b["stalled_frames"],
                    "process_ms": round(b["process_ms"], 3),
                    "init_p50_ms": round(di["p50_ms"], 3) if di["p50_ms"] is not None else None,
                    "frame0_p50_ms": round(df0["p50_ms"], 3) if df0["p50_ms"] is not None else None,
                    "frame0_max_ms": round(df0["max_ms"], 3) if df0["max_ms"] is not None else None,
                    "loop_ms": round(b["loop_ms"], 3), "drain_ms": round(b["drain_ms"], 3),
                    "rss_p50_kb": int(round(drss["p50_ms"])) if drss["p50_ms"] is not None else None,
                    "rss_max_kb": int(round(drss["max_ms"])) if drss["max_ms"] is not None else None,
                    "cold_ref": b["cold_ref"],
                    "cpu_encode_sum_ms": round(b["cpu_encode_sum_ms"], 3),
                    "gpu_sum_ms": round(b["gpu_sum_ms"], 3),
                    "effective_fps": round(eff_fps, 2),
                    "max_loadavg": round(b["max_loadavg"], 2),
                    "contended_procs": b["contended_procs"],
                    "host_state": b_host_state,
                    "p50_ms": round(d["p50_ms"], 4) if d["p50_ms"] is not None else None,
                    "p95_ms": round(d["p95_ms"], 4) if d["p95_ms"] is not None else None,
                    "p99_ms": round(d["p99_ms"], 4) if d["p99_ms"] is not None else None,
                    "max_ms": round(d["max_ms"], 4) if d["max_ms"] is not None else None,
                    "sum_ms": round(d["sum_ms"], 3) if d["sum_ms"] is not None else None,
                    "over100": d["over100"], "near4s": d["near4s"],
                    "alloc_waits": b["alloc_waits"], "alloc_resets": b["alloc_resets"],
                    "intra_barriers": b["intra_barriers"], "queue_barriers": b["queue_barriers"],
                    "candidates": b["candidates"], "m4_admitted": b["m4_admitted"],
                    "admit_pct": round(admit_pct, 2), "m3_replayed": b["m3_replayed"],
                    "precheck_reject": b["precheck_reject"], "pega_cost_reject": b["pega_cost_reject"],
                    "lock_reject": b["lock_reject"],
                    "wasted_prepares": b["wasted_prepares"], "prepare_cancels": b["prepare_cancels"],
                    "work_score": b["work_score"], "pega_min_score": b["pega_min_score"],
                }
                all_summary.append(row)

    with (args.out_dir / "summary.csv").open("x", newline="") as sf:
        sw = csv.DictWriter(sf, fieldnames=summary_cols)
        sw.writeheader()
        sw.writerows(all_summary)

    peak_load = max((r["max_loadavg"] for r in all_summary), default=0.0)
    suite_host_state = "quiet" if total_contended == 0 else "contended"
    if not args.validate and total_contended > 0:
        print(f"[warn] host 1m loadavg exceeded {load_threshold:.2f} (peak={peak_load:.2f}, contended={total_contended}/{total_procs}); timing results labeled CONTENDED",
              file=sys.stderr)
    (args.out_dir / "summary.json").write_text(json.dumps({
        "validate": args.validate,
        "mrc": not args.arc,
        "asan": args.asan,
        "pairs": pairs,
        "procs_per_variant": 2 * pairs,
        "arms": arm_meta,
        "wait_quiet": args.wait_quiet,
        "load_threshold": load_threshold,
        "max_loadavg": round(peak_load, 2),
        "contended_procs": total_contended,
        "total_procs": total_procs,
        "host_state": suite_host_state,
        "any_fail": any_fail,
        "rows": all_summary,
    }, indent=2) + "\n")

    print(f"\n[host] state={suite_host_state.upper()} max_loadavg={peak_load:.2f} threshold={load_threshold:.2f} contended_procs={total_contended}/{total_procs}")
    print("\n| Case | Arm | Variant | Procs OK | n/target | bad/err | p50 | p95 | p99 | max | >100 | >=3.5s | init | f0_p50 | loop_ms | drain_ms | proc_ms | eff_fps | cpu_enc | gpu_ms | timed/done | admit% | ibar | rss_kb | load |")
    print("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for r in all_summary:
        load_tag = f"{r['max_loadavg']:.1f}{'*' if r['contended_procs'] else ''}"
        print(
            f"| {r['case_id']} | {r['arm']} | {r['variant']} | {r['procs_ok']}/{r['procs']} | "
            f"{r['n']}/{r['target_total']} | {r['bad_frames']}/{r['gpu_errors']} | "
            f"{fmt(r['p50_ms'])} | {fmt(r['p95_ms'])} | {fmt(r['p99_ms'])} | {fmt(r['max_ms'])} | "
            f"{r['over100']} | {r['near4s']} | {fmt(r['init_p50_ms'], 1)} | {fmt(r['frame0_p50_ms'])} | "
            f"{fmt(r['loop_ms'], 1)} | {fmt(r['drain_ms'], 1)} | {fmt(r['process_ms'], 1)} | "
            f"{fmt(r['effective_fps'], 1)} | {fmt(r['cpu_encode_sum_ms'], 1)} | {fmt(r['gpu_sum_ms'], 1)} | "
            f"{r['m4_timed']}/{r['m4_done']} | {fmt(r['admit_pct'], 1)}% | {r['intra_barriers']} | "
            f"{fmt(r['rss_p50_kb'])} | {load_tag} |"
        )
    return int(any_fail != 0)


if __name__ == "__main__":
    raise SystemExit(main())
