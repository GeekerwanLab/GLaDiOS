# SPDX-License-Identifier: GPL-3.0-only
"""Generate the ViewProbe scalar oracle without compiling or running a guest."""
import unittest

from Tools.Diagnostics.views import GROUPS, HEADER, PHASES, decode, summarize


def fixture():
    mask = (1 << 32) - 1
    seed = 29041

    def sample():
        nonlocal seed
        seed = (seed * 1664525 + 1013904223) & mask
        return seed >> 3

    rows = [','.join(HEADER)]
    for group in range(GROUPS):
        sums = [0, 0]
        for tile in range(16):
            identity = group * 16 + tile
            depth = [identity, identity]
            lanes = [[identity + n * 6 for n in range(4)] for _ in range(2)]
            for obj in range(24):
                coords = [(sample() + sample() * (identity + obj + 1)) & mask for _ in range(4)]
                visible, key, minimum, bias = sample() >> 16, sample(), sample() << 3, sample()
                for view in range(2):
                    if visible & (1 << view):
                        depth[view] += max((key * (obj + 3) + bias) & mask, minimum)
                        for k, v in enumerate(coords):
                            lanes[view][k] += v ^ (v >> 5)
            for view in range(2):
                if 0 <= tile - 6 * view < 10:
                    a, b, c, d = lanes[view]
                    sums[view] += depth[view] ^ (a + c) ^ (b + d)
        for index, phase in enumerate(PHASES):
            n = 256 if index % 2 else 1
            result = (sums[int(index in (2, 3))] * n) & mask
            ticks = n * (group or 999) * 10
            rows.append(f'{group},{phase},{n},{ticks},10000000,{result}')
    return ('\r\n'.join(rows) + '\r\n').encode()


class ViewProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = fixture()

    def test_warmup_repetition_and_units(self):
        samples = decode(self.data)
        self.assertEqual(list(samples), list(PHASES))
        for values in samples.values():
            self.assertEqual(values, list(range(1, 32)))
        faster = {key: [x / 2 for x in values] for key, values in samples.items()}
        turn = summarize(faster, samples)['turn']
        self.assertEqual((turn['median_us'], turn['p95_us'], turn['change_percent']), (8, 15, -50))

    def test_invalid_samples(self):
        lines = self.data.splitlines(keepends=True)
        for data in (self.data[:-60], self.data + lines[-1], self.data + b' ' * 65536,
                     self.data.replace(b'first,1,', b'turn,1,', 1),
                     self.data.replace(b'repeat,256,', b'repeat,1,', 1),
                     self.data.replace(b',10000000,', b',100,', 1),
                     self.data.replace(b',10000000,', b',0,', 1),
                     self.data.replace(b',10000000,', b',10000000,1', 1),
                     self.data.replace(b'256,2557440,', b'256,0,', 1)):
            with self.assertRaises(ValueError):
                decode(data)

    def test_clock_resolution(self):
        zero = {'return': [0, 0, 1]}
        measured = {'return': [1, 2, 3]}
        self.assertEqual(summarize(zero)['return']['below_timer_resolution'], 2)
        self.assertIsNone(summarize(measured, zero)['return']['change_percent'])
        self.assertIsNone(summarize(zero, measured)['return']['change_percent'])
