# SPDX-License-Identifier: GPL-3.0-only
"""Validate and compare the standalone ViewProbe workload. Timings are in microseconds."""
import argparse
import csv
import hashlib
import io
import json
import math
from pathlib import Path
from statistics import median

GROUPS = 32
PHASES = ('first', 'repeat', 'turn', 'repeat_turn', 'return', 'repeat_return')
HEADER = ['group', 'phase', 'rounds', 'ticks', 'frequency', 'result']
# Little-endian uint32 outputs from the independent scalar reference, in group order.
RESULTS = 'a7fbb73819ffbc0126616db10c852413dfbbc95a90ebf0cacca7da5e35e90142'


def decode(data):
    if len(data) > 65536:
        raise ValueError('计时文件过大')
    rows = csv.reader(io.StringIO(data.decode('ascii')), strict=True)
    if next(rows, None) != HEADER:
        raise ValueError('计时文件表头不匹配')
    frequency = None
    values = {phase: [] for phase in PHASES}
    checks = hashlib.sha256()
    for group in range(GROUPS):
        for i, phase in enumerate(PHASES):
            row = next(rows, [])
            if len(row) != 6 or row[:3] != [str(group), phase, '256' if i % 2 else '1']:
                raise ValueError(f'第 {group} 组的 {phase} 记录缺失、乱序或重复次数不符')
            if not all(s.isdecimal() and len(s) <= 20 for s in row[3:]):
                raise ValueError('计时记录包含无效数字')
            ticks, hz, result = map(int, row[3:])
            if not 0 < hz < 2**63 or frequency not in (None, hz) or ticks >= 2**64:
                raise ValueError('计时频率不一致或计时值越界')
            if (i % 2 and not ticks) or result >= 2**32:
                raise ValueError('重复测量没有有效时间或输出越界')
            checks.update(result.to_bytes(4, 'little'))
            frequency = hz
            if group:  # Warm up the loop, clock and guest-to-host calls once.
                values[phase].append(ticks * 1e6 / hz / int(row[2]))
    if next(rows, None) is not None or checks.hexdigest() != RESULTS:
        raise ValueError('文件包含额外记录或计算结果不匹配')
    return values


def summarize(samples, baseline=None):
    report = {}
    for phase, values in samples.items():
        p50 = median(values)
        report[phase] = {
            'median_us': round(p50, 4),
            'p95_us': round(sorted(values)[math.ceil(.95 * len(values)) - 1], 4),
            'below_timer_resolution': values.count(0),
        }
        if baseline is not None:
            base = median(baseline[phase])
            report[phase]['change_percent'] = round(100 * (p50 / base - 1), 2) if base and p50 else None
    return report


def main():
    parser = argparse.ArgumentParser(description='对比 Windows 视野切换 CPU 测试，第一份为基准。')
    parser.add_argument('samples', type=Path, nargs='+')
    args = parser.parse_args()
    reports = []
    baseline = None
    for path in args.samples:
        try:
            with path.open('rb') as stream:
                values = decode(stream.read(65537))
        except (ValueError, OSError, csv.Error) as error:
            parser.error(f'{path.name} 读取失败，{error}')
        reports.append({'sample': path.name, 'groups': GROUPS - 1, 'phases': summarize(values, baseline)})
        if baseline is None:
            baseline = values
    print(json.dumps(reports, indent=2, ensure_ascii=False, allow_nan=False))


if __name__ == '__main__':
    main()
