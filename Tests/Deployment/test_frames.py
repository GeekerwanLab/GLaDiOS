# SPDX-License-Identifier: GPL-3.0-only
"""Synthetic QPC fixtures. No device, game or compiler required."""
from pathlib import Path
import re
import unittest

from Tools.Diagnostics.frames import NAMES, PIPELINE_METRICS, ROW, rows, select_window, summarize, union

HEADER = ROW.pack(1000, 100, 1, 0, 1, 32)


def event(tag, a, b, count=1, thread=7, extra=0):
    return ROW.pack(a, b, NAMES.index(tag), thread, count, extra)


def interval(*events):
    return list(rows(HEADER + event('PRESENT', 100, 110) + b''.join(events) +
                     event('PRESENT', 240, 260, 2)))[0]


class TestFrameDiagnostics(unittest.TestCase):
    def test_replay_can_run_while_the_present_worker_is_idle(self):
        trace = (ROW.pack(1000, 100, 1, 0, 2, 32)
                 + event('PRESENT', 100, 110) + event('PRESENT', 200, 210, 2)
                 + event('PRESENT', 300, 310, 3, thread=8)
                 + event('REPLAY', 120, 155) + event('REPLAY', 225, 245)
                 + event('REPLAY', 135, 225, thread=8) + event('REPLAY', 140, 150, thread=9)
                 + event('STARVED', 160, 200) + event('STARVED', 230, 255, thread=8)
                 + event('STARVED', 110, 310, thread=11)
                 + event('RESET_WAIT', 125, 162, thread=12) + event('RESET_WAIT', 150, 220, thread=13))
        a, b = rows(trace)
        self.assertEqual([a['replay_ms'], a['replay_present_ms'], a['replay_other_ms']], [90, 35, 75])
        self.assertEqual([b['replay_ms'], b['replay_present_ms'], b['replay_other_ms']], [35, 15, 20])
        self.assertEqual([a['starved_other_replay_ms'], b['starved_other_replay_ms']], [40, 15])
        self.assertEqual([a['reset_wait_replay_ms'], a['reset_wait_other_replay_ms']], [85, 75])
        self.assertEqual([b['reset_wait_replay_ms'], b['reset_wait_other_replay_ms']], [10, 0])
        for missing in ('lost', 'discontinuity'):
            report = summarize([a, dict(b, **{missing: 1})])['replay_overlap']['over_50ms']
            self.assertEqual((report['complete'], report['excluded']), (1, 1))
            self.assertEqual(report['replay_ms'], 90)
            self.assertEqual(report['reset_wait_replay_ms'], 85)

    def test_replay_on_an_older_trace_keeps_missing_waits_unknown(self):
        frame = interval(event('REPLAY', 180, 220, thread=19))
        self.assertEqual(frame['replay_other_ms'], 40)
        self.assertIsNone(frame['reset_wait_replay_ms'])
        self.assertIsNone(summarize([frame])['replay_overlap']['all']['reset_wait_other_replay_ms'])

    def test_pipeline_time_is_clipped_and_unioned_across_threads(self):
        trace = (ROW.pack(1000, 100, 1, 0, 2, 32)
                 + event('PRESENT', 100, 110) + event('PRESENT', 200, 210, 2)
                 + event('PRESENT', 255, 260, 3) + event('PRESENT', 400, 410, 4)
                 + event('CONVERT', 100, 150, thread=8) + event('GRAPHICS', 120, 180)
                 + event('METAL_RENDER', 139, 155) + event('RESTORE', 160, 201, thread=8)
                 + event('READ', 170, 199, thread=8) + event('RELOAD', 200, 220, thread=8)
                 + event('RESET_WAIT', 260, 407, thread=9))
        frames = list(rows(trace))
        self.assertEqual([x['pipeline_wall_ms'] for x in frames], [100, 10, 0])
        stats = summarize(frames)['pipeline_overlap']
        self.assertEqual(stats['all']['work_ms'], 110)
        self.assertEqual(stats['over_50ms']['interval_ms'], 250)
        self.assertEqual(stats['over_100ms']['without_work'], 1)
        self.assertEqual(stats['over_50ms']['max_without_work_ms'], 150)
        self.assertIsNone(stats['slow']['max_without_work_ms'])

    def test_incomplete_samples_are_never_evidence_of_no_pipeline_work(self):
        first = interval()
        lost = dict(first, lost=1)
        gap = dict(first, discontinuity=1)
        regular = dict(first, ms=16)
        stats = summarize([regular] * 99 + [lost, gap, dict(first, ms=250)])
        self.assertEqual(stats['slowest_percent_mean_ms'], 200)
        self.assertEqual(stats['pipeline_overlap']['slow'],
                         dict(complete=1, excluded=2, interval_ms=250, work_ms=0,
                              without_work=1, max_without_work_ms=250))
        s = summarize([gap, lost])
        self.assertEqual(s['pipeline_overlap']['all']['without_work'], 0)
        self.assertIsNone(s['pipeline_overlap']['over_50ms']['max_without_work_ms'])

    def test_bounds_use_last_present_even_with_later_worker_activity(self):
        trace = (HEADER + event('PRESENT', 100, 110) + event('PRESENT', 200, 210, 2)
                 + event('PRESENT', 300, 310, 3) + event('GRAPHICS', 330, 500))
        with self.assertRaisesRegex(ValueError, 'exceeds last Present at 0.210000s'):
            select_window(trace, 0., .25)
        selected, coverage = select_window(trace, .01, .15)
        self.assertEqual(len(selected), 1)
        self.assertAlmostEqual(coverage['start_s'], .01)
        self.assertEqual(coverage['end_s'], .11)
        self.assertEqual(coverage['last_present_s'], .21)
        self.assertEqual(select_window(trace, .11), select_window(trace, .11, .21))
        with self.assertRaisesRegex(ValueError, 'no complete intervals'):
            select_window(trace, .02, .14)

    def test_reset_wait_overlap_with_the_present_worker(self):
        # The worker is idle for 40 ticks. Nested waits on other threads overlap it
        # for 30. An unrelated worker with an empty queue must not add more time.
        header = ROW.pack(1000, 100, 1, 0, 2, 32)
        trace = (header + event('PRESENT', 100, 110, 1) + event('PRESENT', 200, 210, 2)
                 + event('PRESENT', 300, 310, 3)
                 + event('STARVED', 150, 190) + event('STARVED', 110, 300, thread=23)
                 + event('RESET_WAIT', 160, 220, 4600, 9) + event('RESET_WAIT', 170, 180, 500, 10)
                 + event('RESET_YIELD', 165, 175, thread=9) + event('RESET_YIELD', 170, 180, thread=10)
                 + event('RESET_SLEEP', 204, 216, thread=9))
        first, second = rows(trace)
        self.assertEqual(first['starved_ms'], 40)
        self.assertEqual(first['reset_wait_ms'], 50)
        self.assertEqual(first['reset_wait_starved_ms'], 30)
        self.assertEqual(first['reset_yield_ms'], 15)
        self.assertEqual(first['reset_yield_starved_ms'], 15)
        self.assertEqual(first['reset_sleep_starved_ms'], 0)
        self.assertEqual(first['reset_sleep_ms'], 6)
        self.assertEqual(second['reset_sleep_ms'], 6)
        self.assertEqual(second['reset_wait_ms'], 10)
        self.assertEqual(second['reset_wait_starved_ms'], 0)
        steady = dict(second, ms=20)
        report = summarize([first, steady, steady])
        self.assertEqual(report['slow_reset_ms']['reset_wait_starved'], 30)
        self.assertEqual(report['slow_reset_ms']['reset_yield'], 15)
        self.assertIsNone(first['reset_park_ms'])
        self.assertIsNone(report['reset_park'])
        self.assertEqual(summarize([dict(first, lost=1), steady, steady])['slow_reset_ms']['reset_wait'], 0)

    def test_reset_notification_trial(self):
        ticks = (event('PRESENT', 100, 110, 1) + event('PRESENT', 200, 210, 2) +
                 event('PRESENT', 220, 230, 3) + event('PRESENT', 240, 250, 4))
        head = ROW.pack(1000, 100, 1, 0, 3, 32)
        waits = (event('RESET_PARK', 150, 216, 3, 18) + event('RESET_PARK', 180, 200, 0, 17) +
                 event('STARVED', 135, 160) + event('STARVED', 125, 220, thread=42))
        frames = list(rows(head + ticks + waits))
        self.assertEqual([r['reset_park_ms'] for r in frames], [60, 6, 0])
        self.assertEqual([r['reset_park_starved_ms'] for r in frames], [10, 0, 0])
        for name in ('timeout', 'fallback'):
            self.assertEqual([r['reset_park_' + name] for r in frames], [0, 1, 0])
        self.assertEqual(summarize(frames)['reset_park'], {'timeout': 1, 'fallback': 1})
        self.assertEqual(summarize(frames)['slow_reset_ms']['reset_park_starved'], 10)
        for invalid in (event('RESET_PARK', 150, 150), event('RESET_PARK', 150, 162, 4)):
            with self.assertRaises(ValueError):
                list(rows(head + ticks + invalid))
        for old in (1, 2):
            with self.assertRaises(ValueError):
                list(rows(ROW.pack(1000, 100, 1, 0, old, 32) + ticks + waits))

    def test_unmeasured_reset_is_not_zero(self):
        frame = interval()
        self.assertIsNone(frame['reset_wait_ms'])
        self.assertIsNone(summarize([frame])['slow_reset_ms'])
        with self.assertRaises(ValueError):
            interval(event('RESET_WAIT', 113, 126))
        with self.assertRaises(ValueError):
            list(rows(ROW.pack(1000, 100, 1, 0, 6, 32) + event('PRESENT', 110, 130, 1)
                      + event('PRESENT', 130, 150, 2)))

    def test_clock_and_build_contract(self):
        header = (Path(__file__).resolve().parents[2] / 'Tools/Build/FrameProbe.h').read_text()
        enum = header.split('enum deck_event {', 1)[1].split('}', 1)[0]
        self.assertEqual(re.findall(r'DECK_(\w+)', enum), NAMES[1:])
        metrics = header.split('enum deck_pipeline_metric {', 1)[1].split('DK_METRICS', 1)[0]
        self.assertEqual([s.lower() for s in re.findall(r'DK_(\w+)', metrics)], PIPELINE_METRICS)
        self.assertEqual(ROW.size, 32)
        self.assertEqual(union([(2, 5), (1, 7), (10, 11), (7, 9)]), 9)

    def test_pipeline_boundaries(self):
        for version in (4, 5):
            data = ROW.pack(1000, 100, 1, 0, version, 32)
            data += event('PRESENT', 100, 110) + event('PIPELINE_CALLS', 110, 110, 2, 0, 0)
            data += event('PIPELINE_CALLS', 200, 200, 21, 0, 4) + event('PRESENT', 185, 200, 2)
            data += event('PIPELINE_CALLS', 200, 200, 20, 0, 1) + event('GRAPHICS', 145, 161)
            data += event('PRESENT', 300, 315, 3) + event('STRIDE', 198, 204)
            items = list(rows(data))
            s = summarize(items)
            self.assertEqual(s['before_first_present']['create_library'], 2)
            self.assertEqual(s['pipeline_calls']['create_library'], 0)
            self.assertEqual(s['pipeline_calls']['load_stream'], 21)
            self.assertEqual(s['pipeline_calls']['store'], 20)
            self.assertIsNone(s['conversion_cache'])
            self.assertEqual(s['pipeline_events'], dict(graphics=1, compute=0, stride=1, restore=0))
            tail = summarize(items[1:])
            self.assertIsNone(tail['before_first_present'])
            self.assertEqual(tail['pipeline_calls']['load_stream'], 0)
            self.assertEqual(tail['pipeline_events']['stride'], 1)
            self.assertEqual(tail['reset_park'] is not None, version == 5)
        self.assertIsNone(summarize([interval()])['pipeline_calls'])

    def test_pipeline_counter_validation(self):
        data = (ROW.pack(1000, 100, 1, 0, 4, 32) + event('PRESENT', 100, 110)
                + event('PRESENT', 140, 150, 2))
        good = event('PIPELINE_CALLS', 150, 150, 1, 0, 1)
        for invalid in (good + good, event('PIPELINE_CALLS', 150, 150, 1, 1),
                        event('PIPELINE_CALLS', 150, 150, 0, 0),
                        event('PIPELINE_CALLS', 150, 150, 1, 0, len(PIPELINE_METRICS)),
                        event('PIPELINE_CALLS', 145, 150, 1, 0), event('PIPELINE_CALLS', 149, 149, 1, 0)):
            with self.assertRaises(ValueError):
                list(rows(data + invalid))
        with self.assertRaises(ValueError):
            interval(good)

    def test_nested_parallel_first_use(self):
        f = interval(event('REPLAY', 115, 240), event('GRAPHICS', 140, 190),
                     event('GRAPHICS', 140, 190, thread=8), event('COMPUTE', 140, 190, thread=9),
                     event('RESTORE', 142, 160, thread=8), event('PREBUILD', 135, 191, 3),
                     event('GPU_RETIRED', 260, 260, 7800), event('GUEST', 116, 244, thread=6))
        self.assertEqual(f['ms'], 150)
        self.assertEqual(f['first_wall_ms'], 56)
        self.assertEqual(f['first_submit_ms'], 56)
        self.assertEqual(f['new_psos'], 3)
        self.assertEqual(f['graphics_ms'], 50)
        self.assertEqual(f['restore_ms'], 18)
        self.assertEqual(f['unobserved_submit_ms'], 5)
        self.assertEqual(f['gpu_retired_ms'], 7.8)

    def test_background_cannot_charge_submit(self):
        f = interval(event('COMPUTE', 110, 258, thread=32), event('GUEST', 118, 240, thread=12),
                     event('CONVERT', 116, 174, thread=21), event('LIBRARY', 150, 180, thread=20),
                     event('WRITE', 110, 115), event('LOCK', 120, 130))
        self.assertIsNone(f['gpu_retired_ms'])
        self.assertEqual(f['first_wall_ms'], 148)
        self.assertEqual(f['first_submit_ms'], 0)
        self.assertEqual(f['creation_wall_ms'], 64)
        self.assertEqual(f['unobserved_submit_ms'], 120)
        self.assertEqual(f['write_ms'], 5)

    def test_clip_across_boundaries_out_of_order(self):
        trace = HEADER + event('PRESENT', 100, 110) + event('PRESENT', 120, 130, 2)
        trace += event('PRESENT', 260, 270, 3) + event('PRESENT', 279, 290, 4)
        trace += event('PREBUILD', 115, 268) + event('STRIDE', 110, 130)
        trace += event('PRESENT', 541, 550, 8) + event('LOST', 550, 550, 13, 0)
        fs = list(rows(trace))
        self.assertEqual([x['first_submit_ms'] for x in fs], [20, 138, 0, 0])
        self.assertEqual([x['new_psos'] for x in fs], [1, 0, 0, 0])
        report = summarize(fs)
        self.assertEqual(report['over_ms']['100'], 2)
        self.assertEqual(report['dropped_events'], 13)
        self.assertEqual(report['discontinuities'], 1)
        self.assertEqual(report['slow_complete'], 0)
        report = summarize(fs[:3])
        self.assertEqual(report['slow_first_submit_majority'], 1)
        self.assertEqual(report['longest'][0]['frame'], 3)

    def test_malformed_and_empty(self):
        for data in (b'', HEADER, HEADER + b'X', HEADER + event('PRESENT', 111, 110),
                     HEADER + ROW.pack(0, 1, 65535, 0, 0, 0),
                     HEADER + event('PRESENT', 108, 110) * 2):
            with self.assertRaises(ValueError):
                list(rows(data))
        with self.assertRaises(ValueError):
            summarize([])

    def test_queue_lead_is_not_extra_work(self):
        f = interval(event('STARVED', 110, 135), event('STARVED', 137, 182, thread=17),
                     event('LEAD', 80, 160), event('LEAD', 140, 170),
                     event('QUEUED', 112, 220), event('FENCE', 180, 205))
        self.assertEqual(f['lead_median_ms'], 55)
        self.assertEqual(f['lead_samples'], 2)
        self.assertEqual(f['starved_ms'], 25)
        self.assertEqual(f['queued_ms'], 108)
        self.assertEqual(f['observed_submit_ms'], 70)
        self.assertIsNone(f['prebind_median_ms'])
        self.assertIsNone(summarize([f])['conversion_cache'])

    def test_creation_lead_and_cache_deltas(self):
        trace = HEADER + event('PRESENT', 100, 110) + event('PRESENT', 190, 200, 2)
        trace += event('PRESENT', 240, 260, 3) + event('PRESENT', 303, 313, 4)
        trace += event('CACHE', 200, 200, 14, extra=1) + event('CACHE', 313, 313, 3, extra=2)
        trace += event('LEAD', 113, 115, extra=1) + event('LEAD', 130, 131, extra=100001)
        trace += event('LEAD', 120, 221, extra=10001)
        fs = list(rows(trace))
        self.assertEqual([x['shader_hits'] for x in fs], [14, 0, 3])
        self.assertEqual([x['shader_misses'] for x in fs], [1, 0, 2])
        self.assertEqual(fs[0]['prebind_median_ms'], 50)
        self.assertEqual(fs[1]['lead_median_ms'], 101)
        report = summarize(fs)
        self.assertEqual(report['conversion_cache'], {'hits': 17, 'misses': 3, 'slow_with_miss': 0})
        self.assertEqual(report['before_first_bind'], {'prebind_samples': 3, 'prebind_ge_10ms': 2,
                                                       'prebind_ge_100ms': 1})
        for bad in (event('CACHE', 111, 111), event('CACHE', 259, 260),
                    event('CACHE', 260, 260) * 2, event('LOCK', 111, 112, extra=3)):
            with self.assertRaises(ValueError):
                interval(bad)

    def test_metal_creation_nested_in_first_build(self):
        f = interval(event('GRAPHICS', 120, 200), event('RESTORE', 120, 140),
                     event('METAL_RENDER', 141, 195), event('COMPUTE', 160, 230, thread=11),
                     event('METAL_COMPUTE', 168, 218, thread=11))
        self.assertEqual(f['metal_render_ms'], 54)
        self.assertEqual(f['metal_compute_ms'], 50)
        self.assertEqual(f['metal_wall_ms'], 77)
        self.assertEqual(f['metal_submit_ms'], 54)
        self.assertEqual(f['observed_submit_ms'], 100)


if __name__ == '__main__':
    unittest.main()
