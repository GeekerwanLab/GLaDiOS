# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

"""Run independent offscreen handoffs. Keep every process, failure and tail."""
import argparse
from array import array
import csv
import math
from pathlib import Path
import subprocess
import time


def distribution(samples):
    ordered = sorted(samples)
    if not ordered:
        return ("NA",) * 6
    return (*(f"{ordered[math.ceil(p * len(ordered)) - 1]:.6f}" for p in (.50, .95, .99, 1)),
            f"{sum(samples):.6f}", sum(ms > 100 for ms in samples))


def parse(log, mode, target):
    meta, refs, mixed = {}, array("d"), array("d")
    for line in log.read_text(errors="replace").splitlines():
        if line.startswith("HANDOFF "):
            meta = dict(x.split("=", 1) for x in line.split()[1:])
        if line.startswith("SERIES "):
            fields = line.split()
            if int(fields[1]) != len(mixed) or len(fields) % 2:
                raise ValueError("incomplete series")
            refs.extend(map(float, fields[2::2]))
            mixed.extend(map(float, fields[3::2]))
    if (int(meta["variant"]) != mode or int(meta["target"]) != target
            or int(meta["n"]) != len(mixed) or not all(math.isfinite(x) and x >= 0 for x in refs + mixed)):
        raise ValueError("invalid series")
    return meta, refs, mixed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    parser.add_argument("directory", type=Path, help="new directory for logs and CSV")
    parser.add_argument("--modes", nargs="+", type=int, default=[0, 8, 2, 3, 1, 12, 9, 13])
    parser.add_argument("--frames", type=int, default=1024)
    parser.add_argument("--pairs", type=int, default=4, help="forward and reverse passes")
    parser.add_argument("--rotate", action="store_true")
    parser.add_argument("--timeout", type=float, help="seconds per process, default 60 + 0.1 per frame")
    args = parser.parse_args()
    modes = args.modes
    if not (1 <= args.frames <= 1000000 and args.pairs > 0 and len(set(modes)) == len(modes)):
        parser.error("invalid frames, pairs or duplicate mode")
    timeout = 60 + 0.1 * args.frames if args.timeout is None else args.timeout
    if not math.isfinite(timeout) or timeout <= 0:
        parser.error("invalid timeout")
    args.directory.mkdir(parents=True, exist_ok=False)
    failed = 0
    totals = {m: [array("d"), 0, 0, 0, 0, 0, 0] for m in modes}
    with (args.directory / "runs.csv").open("x", newline="") as f:
        out = csv.writer(f)
        out.writerow("process mode rc valid n corrupt stalled faulted process_ms loop_ms drain_ms m3_sum_ms p50_ms p95_ms p99_ms max_ms sum_ms over100".split())
        for i, mode in enumerate((modes + modes[::-1]) * args.pairs):
            cmd = [str(args.executable.resolve()), "--handoff", str(mode), str(args.frames), "--series"]
            if args.rotate:
                cmd.append("--rotate")
            log = args.directory / f"{i:03}-{mode}.log"
            with log.open("xb") as stream:
                start = time.monotonic_ns()
                try:
                    rc = subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout).returncode
                except subprocess.TimeoutExpired:
                    rc = "timeout"
                elapsed = (time.monotonic_ns() - start) / 1e6
            try:
                meta, refs, mixed = parse(log, mode, args.frames)
                loop, drain = float(meta["loop_ms"]), float(meta["drain_ms"])
            except (ValueError, KeyError, IndexError) as error:
                print(log.name, error, flush=True)
                meta, refs, mixed, loop, drain = {}, [], [], None, None
            ok = rc == 0 and len(mixed) == args.frames
            failed += not ok
            bucket = totals[mode]
            bucket[0].extend(mixed)
            bucket[1] += sum(refs)
            bucket[2] += not ok
            bucket[3] += elapsed
            bucket[4] += loop or 0
            bucket[5] += drain or 0
            bucket[6] += loop is None
            out.writerow([i, mode, rc, int(ok), len(mixed), meta.get("bad_pixels"), meta.get("stalled"),
                          meta.get("faulted"), elapsed, loop, drain, sum(refs) if refs else None, *distribution(mixed)])
            f.flush()
    print("mode n failed incomplete process_ms loop_ms drain_ms m3_sum_ms p50_ms p95_ms p99_ms max_ms sum_ms over100")
    for mode, (mixed, refs, errors, elapsed, loop, drain, incomplete) in totals.items():
        costs = ["NA" if incomplete else f"{ms:.3f}" for ms in (loop, drain, refs)]
        print(mode, len(mixed), errors, incomplete, f"{elapsed:.3f}", *costs, *distribution(mixed))
    return int(failed != 0)


if __name__ == "__main__":
    raise SystemExit(main())
