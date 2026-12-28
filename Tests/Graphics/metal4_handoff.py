# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

"""Run independent offscreen handoffs in ABBA/BAAB fresh processes.

Keep every process, failure, crash/timeout sample, GPU timing gap, and tail.
Supports single-binary runs and multi-arm interleaved comparisons (--compare).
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

STALL_FRAME_MS = 2000.0
NEAR4S_MS = 3500.0


def distribution(samples):
    ordered = sorted(samples)
    if not ordered:
        return ("NA",) * 7
    n = len(ordered)
    p50 = ordered[math.ceil(0.50 * n) - 1]
    p95 = ordered[math.ceil(0.95 * n) - 1]
    p99 = ordered[math.ceil(0.99 * n) - 1]
    mx = ordered[-1]
    total = sum(ordered)
    over100 = sum(ms > 100.0 for ms in ordered)
    near4s = sum(ms >= NEAR4S_MS for ms in ordered)
    return (
        f"{p50:.6f}", f"{p95:.6f}", f"{p99:.6f}", f"{mx:.6f}",
        f"{total:.6f}", over100, near4s,
    )


def _kv_map(tokens):
    out = {}
    for tok in tokens:
        if "=" in tok:
            k, v = tok.split("=", 1)
            out[k] = v
    return out


def _as_int(meta, key, default=None):
    val = meta.get(key)
    if val is None or val == "":
        return default
    try:
        return int(val)
    except ValueError:
        return default


def _as_float(meta, key, default=None):
    val = meta.get(key)
    if val is None or val == "":
        return default
    try:
        x = float(val)
        return x if math.isfinite(x) else default
    except ValueError:
        return default


def parse(log, mode, target):
    """Parse complete or truncated handoff logs without dropping crash/timeout tails."""
    meta = {}
    refs = array("d")
    mixed = array("d")
    anom_refs = {}
    anom_mixed = {}
    anom_bad_iters = set()
    anom_stall_iters = set()
    fb_stall_lines = 0
    series_valid = True

    text = log.read_text(errors="replace")
    for line in text.splitlines():
        if line.startswith("HANDOFF "):
            meta = _kv_map(line.split()[1:])
        elif line.startswith("SERIES "):
            fields = line.split()
            try:
                offset = int(fields[1])
                if offset != len(mixed) or len(fields) % 2 != 0:
                    series_valid = False
                    continue
                vals = [float(x) for x in fields[2:]]
                if not all(math.isfinite(x) and x >= 0.0 for x in vals):
                    series_valid = False
                    continue
                refs.extend(vals[0::2])
                mixed.extend(vals[1::2])
            except (ValueError, IndexError):
                series_valid = False
        elif line.startswith("ANOM "):
            kv = _kv_map(line.split()[1:])
            it = _as_int(kv, "iter")
            el = _as_float(kv, "elapsed")
            m3 = _as_float(kv, "m3_ms")
            if it is not None:
                if el is not None and el >= 0.0:
                    anom_mixed[it] = el
                    if el >= STALL_FRAME_MS:
                        anom_stall_iters.add(it)
                if m3 is not None and m3 >= 0.0:
                    anom_refs[it] = m3
                if _as_int(kv, "match", 1) == 0 or (_as_int(kv, "diff_pixels", 0) or 0) > 0:
                    anom_bad_iters.add(it)
        elif "[mtl4-fb-stall]" in line:
            fb_stall_lines += 1

    handoff_complete = False
    if meta:
        v = _as_int(meta, "variant")
        t = _as_int(meta, "target")
        n = _as_int(meta, "n")
        if v == mode and t == target and n == len(mixed) and series_valid:
            handoff_complete = True

    recovered_from_anom = False
    if not mixed and anom_mixed:
        # Process timed out or crashed before printing SERIES/HANDOFF: preserve all ANOM samples.
        for it in sorted(anom_mixed):
            mixed.append(anom_mixed[it])
            if it in anom_refs:
                refs.append(anom_refs[it])
        recovered_from_anom = True

    done = _as_int(meta, "done")
    timed = _as_int(meta, "timed")
    untimed = (done - timed) if (done is not None and timed is not None) else None
    raw_stalls = _as_int(meta, "stalled")
    if raw_stalls is None and fb_stall_lines > 0:
        raw_stalls = fb_stall_lines

    # Deduplicate stalls per frame (a 2-segment frame can log 2 raw commit stalls).
    stalled_frames = sum(ms >= STALL_FRAME_MS for ms in mixed)
    if anom_stall_iters:
        stalled_frames = max(stalled_frames, len(anom_stall_iters))
    if raw_stalls and stalled_frames == 0:
        # Backend recorded a silent stall on a commit whose frame wall-clock was not captured.
        stalled_frames = max(1, (raw_stalls + 1) // 2) if mixed else 1

    bad_pixels = _as_int(meta, "bad_pixels")
    if bad_pixels is None and anom_bad_iters:
        bad_pixels = len(anom_bad_iters)

    parsed = {
        "meta": meta,
        "refs": refs,
        "mixed": mixed,
        "handoff_complete": handoff_complete,
        "recovered_from_anom": recovered_from_anom,
        "loop_ms": _as_float(meta, "loop_ms"),
        "drain_ms": _as_float(meta, "drain_ms"),
        "done": done,
        "timed": timed,
        "untimed": untimed,
        "raw_stalls": raw_stalls,
        "stalled_frames": stalled_frames,
        "bad_pixels": bad_pixels,
        "gpu_errors": _as_int(meta, "errors"),
        "m3errors": _as_int(meta, "m3errors"),
        "waiterrors": _as_int(meta, "waiterrors"),
        "submiterrors": _as_int(meta, "submiterrors"),
        "posterrors": _as_int(meta, "posterrors"),
        "inspection_errors": _as_int(meta, "inspection_errors"),
        "drained": _as_int(meta, "drained"),
        "faulted": _as_int(meta, "faulted"),
    }
    return parsed


def build_schedule(arms, modes, pairs):
    """Build interleaved ABBA/BAAB fresh-process schedule (2 * pairs procs per arm x mode)."""
    units = [(arm, exe, mode) for mode in modes for arm, exe in arms]
    schedule = []
    for p in range(pairs):
        if p % 2 == 0:
            # ABBA
            schedule.extend(units)
            schedule.extend(reversed(units))
        else:
            # BAAB
            schedule.extend(reversed(units))
            schedule.extend(units)
    return schedule


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="*", type=Path,
                        help="<executable> <directory> (or <directory> when --compare is used)")
    parser.add_argument("--compare", nargs="+", metavar="ARM=BIN",
                        help="interleave multiple binaries in ABBA/BAAB order (e.g. g10=/bin/a g11=/bin/b)")
    parser.add_argument("--modes", nargs="+", type=int, default=[0, 8, 2, 3, 1, 12, 9, 13])
    parser.add_argument("--frames", type=int, default=1024)
    parser.add_argument("--pairs", type=int, default=4,
                        help="ABBA/BAAB pairs (total 2*pairs fresh processes per arm x mode; default 4 => 8 procs)")
    parser.add_argument("--rotate", action="store_true")
    parser.add_argument("--timeout", type=float, help="seconds per process, default 60 + 0.1 per frame")
    args = parser.parse_args()

    if args.compare:
        comp_specs = list(args.compare)
        paths = list(args.paths)
        if not paths and comp_specs and "=" not in comp_specs[-1]:
            paths.append(Path(comp_specs.pop()))
        if len(paths) != 1 or not comp_specs:
            parser.error("with --compare, provide ARM=BIN ... and exactly one <directory>")
        directory = paths[0]
        arms = []
        seen_arms = set()
        for spec in comp_specs:
            if "=" not in spec:
                parser.error(f"invalid --compare entry {spec!r}; expected ARM=/path/to/bin")
            name, path_str = spec.split("=", 1)
            if not name or name in seen_arms:
                parser.error(f"invalid or duplicate arm name {name!r}")
            seen_arms.add(name)
            arms.append((name, Path(path_str).resolve()))
    else:
        if len(args.paths) != 2:
            parser.error("expected <executable> <directory> (or use --compare ARM=BIN ... <directory>)")
        arms = [("default", args.paths[0].resolve())]
        directory = args.paths[1]

    modes = args.modes
    if not (1 <= args.frames <= 1000000 and args.pairs > 0 and len(set(modes)) == len(modes)):
        parser.error("invalid frames, pairs or duplicate mode")
    timeout = 60.0 + 0.1 * args.frames if args.timeout is None else args.timeout
    if not math.isfinite(timeout) or timeout <= 0:
        parser.error("invalid timeout")

    directory.mkdir(parents=True, exist_ok=False)
    schedule = build_schedule(arms, modes, args.pairs)

    def new_bucket():
        return {
            "mixed": array("d"),
            "refs": array("d"),
            "procs_total": 0,
            "procs_ok": 0,
            "procs_failed": 0,
            "procs_incomplete": 0,
            "procs_timeout": 0,
            "procs_faulted": 0,
            "recovered_anom_procs": 0,
            "verified_frames": 0,
            "process_ms": 0.0,
            "obs_loop_ms": 0.0,
            "obs_drain_ms": 0.0,
            "max_loadavg": 0.0,
            "done": 0,
            "timed": 0,
            "untimed": 0,
            "raw_stalls": 0,
            "stalled_frames": 0,
            "bad_pixels": 0,
            "gpu_errors": 0,
            "m3errors": 0,
            "waiterrors": 0,
            "submiterrors": 0,
            "posterrors": 0,
            "inspection_errors": 0,
            "not_drained": 0,
        }

    buckets = {(arm, mode): new_bucket() for mode in modes for arm, _ in arms}
    failed = 0

    csv_header = [
        "process", "arm", "mode", "rc", "valid", "complete", "recovered_anom",
        "n", "target", "bad_pixels", "raw_fb_stalls", "stalled_frames", "faulted",
        "done", "timed", "untimed", "gpu_errors", "m3errors", "waiterrors",
        "submiterrors", "posterrors", "inspection_errors", "drained",
        "process_ms", "loop_ms", "drain_ms", "loadavg_1m",
        "m3_p50_ms", "m3_p95_ms", "m3_p99_ms", "m3_max_ms", "m3_sum_ms", "m3_over100", "m3_near4s",
        "p50_ms", "p95_ms", "p99_ms", "max_ms", "sum_ms", "over100", "near4s",
    ]

    with (directory / "runs.csv").open("x", newline="") as f:
        out = csv.writer(f)
        out.writerow(csv_header)
        for i, (arm, exe, mode) in enumerate(schedule):
            cmd = [str(exe), "--handoff", str(mode), str(args.frames), "--series"]
            if args.rotate:
                cmd.append("--rotate")
            log = directory / f"{i:03}-{arm}-{mode}.log"
            try:
                load1 = os.getloadavg()[0]
            except OSError:
                load1 = 0.0
            with log.open("xb") as stream:
                start = time.monotonic_ns()
                try:
                    rc = subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout).returncode
                except subprocess.TimeoutExpired:
                    rc = "timeout"
                elapsed = (time.monotonic_ns() - start) / 1e6
            try:
                load1 = max(load1, os.getloadavg()[0])
            except OSError:
                pass

            p = parse(log, mode, args.frames)
            mixed = p["mixed"]
            refs = p["refs"]
            complete = p["handoff_complete"] and p["loop_ms"] is not None and p["drain_ms"] is not None
            ok = (
                rc == 0
                and complete
                and len(mixed) == args.frames
                and (p["bad_pixels"] or 0) == 0
                and (p["gpu_errors"] or 0) == 0
                and (p["faulted"] or 0) == 0
                and (p["drained"] == 1)
            )
            failed += int(not ok)

            b = buckets[(arm, mode)]
            b["procs_total"] += 1
            b["procs_ok"] += int(ok)
            b["procs_failed"] += int(not ok)
            b["procs_incomplete"] += int(not complete)
            b["procs_timeout"] += int(rc == "timeout")
            b["procs_faulted"] += int(bool(p["faulted"]))
            b["recovered_anom_procs"] += int(p["recovered_from_anom"])
            b["mixed"].extend(mixed)
            b["refs"].extend(refs)
            b["process_ms"] += elapsed
            if load1 > b["max_loadavg"]:
                b["max_loadavg"] = load1
            if p["loop_ms"] is not None:
                b["obs_loop_ms"] += p["loop_ms"]
            if p["drain_ms"] is not None:
                b["obs_drain_ms"] += p["drain_ms"]
            if ok:
                b["verified_frames"] += len(mixed)
            elif p["handoff_complete"]:
                b["verified_frames"] += max(0, len(mixed) - (p["bad_pixels"] or 0))
            b["done"] += p["done"] or 0
            b["timed"] += p["timed"] or 0
            b["untimed"] += p["untimed"] or 0
            b["raw_stalls"] += p["raw_stalls"] or 0
            b["stalled_frames"] += p["stalled_frames"] or 0
            b["bad_pixels"] += p["bad_pixels"] or 0
            b["gpu_errors"] += p["gpu_errors"] or 0
            b["m3errors"] += p["m3errors"] or 0
            b["waiterrors"] += p["waiterrors"] or 0
            b["submiterrors"] += p["submiterrors"] or 0
            b["posterrors"] += p["posterrors"] or 0
            b["inspection_errors"] += p["inspection_errors"] or 0
            if p["drained"] is not None and p["drained"] != 1:
                b["not_drained"] += 1

            out.writerow([
                i, arm, mode, rc, int(ok), int(complete), int(p["recovered_from_anom"]),
                len(mixed), args.frames, p["bad_pixels"], p["raw_stalls"], p["stalled_frames"], p["faulted"],
                p["done"], p["timed"], p["untimed"], p["gpu_errors"], p["m3errors"], p["waiterrors"],
                p["submiterrors"], p["posterrors"], p["inspection_errors"], p["drained"],
                f"{elapsed:.3f}",
                f"{p['loop_ms']:.6f}" if p["loop_ms"] is not None else "",
                f"{p['drain_ms']:.6f}" if p["drain_ms"] is not None else "",
                f"{load1:.2f}",
                *distribution(refs),
                *distribution(mixed),
            ])
            f.flush()

    summary_rows = []
    summary_cols = [
        "arm", "mode", "n", "target_total", "procs_ok", "failed", "incomplete", "timeouts", "faulted",
        "bad_pixels", "gpu_errors", "done", "timed", "untimed", "raw_fb_stalls", "stalled_frames",
        "process_ms", "obs_loop_ms", "obs_drain_ms", "effective_fps", "max_loadavg",
        "m3_p50_ms", "m3_p95_ms", "m3_p99_ms", "m3_max_ms", "m3_sum_ms", "m3_over100", "m3_near4s",
        "p50_ms", "p95_ms", "p99_ms", "max_ms", "sum_ms", "over100", "near4s",
    ]
    print(" ".join(summary_cols))
    for (arm, mode), b in buckets.items():
        target_total = b["procs_total"] * args.frames
        eff_fps = (b["verified_frames"] / (b["process_ms"] / 1000.0)) if b["process_ms"] > 0 else 0.0
        m3_dist = distribution(b["refs"])
        mx_dist = distribution(b["mixed"])
        row = [
            arm, mode, len(b["mixed"]), target_total, b["procs_ok"], b["procs_failed"],
            b["procs_incomplete"], b["procs_timeout"], b["procs_faulted"],
            b["bad_pixels"], b["gpu_errors"], b["done"], b["timed"], b["untimed"],
            b["raw_stalls"], b["stalled_frames"],
            f"{b['process_ms']:.3f}", f"{b['obs_loop_ms']:.3f}", f"{b['obs_drain_ms']:.3f}", f"{eff_fps:.3f}",
            f"{b['max_loadavg']:.2f}",
            *m3_dist, *mx_dist,
        ]
        summary_rows.append(dict(zip(summary_cols, row)))
        print(" ".join(str(x) for x in row))

    with (directory / "summary.csv").open("x", newline="") as sf:
        sw = csv.DictWriter(sf, fieldnames=summary_cols)
        sw.writeheader()
        sw.writerows(summary_rows)
    peak_load = max((b["max_loadavg"] for b in buckets.values()), default=0.0)
    if peak_load > 4.0:
        print(f"[warn] host 1m loadavg reached {peak_load:.2f} (>4.0); timing results may reflect host contention",
              file=sys.stderr)
    (directory / "summary.json").write_text(json.dumps({
        "frames_per_process": args.frames,
        "pairs": args.pairs,
        "processes_per_arm_mode": 2 * args.pairs,
        "rotate": args.rotate,
        "timeout_s": timeout,
        "max_loadavg": round(peak_load, 2),
        "arms": [a for a, _ in arms],
        "modes": modes,
        "rows": summary_rows,
    }, indent=2) + "\n")
    return int(failed != 0)


if __name__ == "__main__":
    raise SystemExit(main())
