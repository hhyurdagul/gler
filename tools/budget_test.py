#!/usr/bin/env python3
"""Tests of tools/budget.py and tools/bench.py on made-up results (no apps
run): `python3 tools/budget_test.py`; `make budget` runs them first."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bench  # noqa: E402
import budget  # noqa: E402


def scenario(**counters):
    c = {'updates': 4, 'cascades': 2, 'presented': 2, 'drawn_px': 200, 'partial': 1, 'skipped': 0}
    c.update(counters)
    c['px_per_frame'] = c['drawn_px'] // c['presented'] if c['presented'] else 0
    return {'counters': c, 'gauges': {'nodes': 10}, 'us': {'update': 5.0}}


def budget_of(scenarios, scale=1.8):
    return {'app': 'x', 'scale': scale, 'peak_kib': 1, 'scenarios': {n: {'counters': dict(s['counters']), 'gauges': dict(s['gauges']), 'us': {}} for n, s in scenarios.items()}}


def run(b, scenarios, scale=1.8):
    r = budget.Report()
    budget.check_bench(r, 'f.txt', b, scenarios, scale)
    return r


class CheckBench(unittest.TestCase):
    def test_same_passes(self):
        s = {'a': scenario(), 'b': scenario()}
        self.assertEqual(run(budget_of(s), s).failed, 0)

    def test_removed_scenario_fails(self):
        s = {'a': scenario(), 'b': scenario()}
        r = run(budget_of(s), {'a': scenario()})
        self.assertEqual(r.failed, 1)
        self.assertIn('GONE', r.lines[0])

    def test_new_scenario_fails(self):
        s = {'a': scenario()}
        r = run(budget_of(s), {'a': scenario(), 'b': scenario()})
        self.assertEqual(r.failed, 1)

    def test_removed_and_new_metric_fail(self):
        s = {'a': scenario()}
        b = budget_of(s)
        measured = scenario()
        del measured['counters']['cascades']
        measured['counters']['extra'] = 3
        r = run(b, {'a': measured})
        self.assertEqual(r.failed, 2)

    def test_changed_scale_fails(self):
        s = {'a': scenario()}
        r = run(budget_of(s, scale=1.8), s, scale=1.0)
        self.assertEqual(r.failed, 1)
        self.assertIn('SCALE', r.lines[0])

    def test_fewer_pixels_over_fewer_frames_passes(self):
        # A cheap frame dropped: the total and the frames fall, the average rises.
        s = {'a': scenario(presented=3, drawn_px=210)}
        r = run(budget_of(s), {'a': scenario(presented=1, drawn_px=200)})
        self.assertEqual(r.failed, 0, r.lines)

    def test_more_pixels_fails(self):
        s = {'a': scenario()}
        r = run(budget_of(s), {'a': scenario(drawn_px=300)})
        self.assertEqual(r.failed, 1)


class NewMachine(unittest.TestCase):
    def test_takes_another_machines_inventory(self):
        budgets = {'web': {'files': {'w.wasm': {'bytes': 1}}}, 'linux-x64': {'files': {'build/release/counter': {'bytes': 5}}, 'bench': {'b.txt': {'app': 'build/bench/x', 'peak_kib': 3}}}}
        section = budget.new_machine(budgets, 'darwin-arm64')
        self.assertEqual(section, {'files': {'build/release/counter': {}}, 'bench': {'b.txt': {'app': 'build/bench/x'}}})

    def test_none_without_another_machine(self):
        self.assertIsNone(budget.new_machine({'web': {'files': {}}}, 'linux-x64'))


class Summarize(unittest.TestCase):
    def test_duplicate_scenario_fails(self):
        p = {'counters': {'presented': 1, 'drawn_px': 1}, 'stages': {'update': {'calls': 1, 'avg_us': 1}}}
        with self.assertRaises(SystemExit):
            bench.summarize([('a', p), ('a', p)])


if __name__ == '__main__':
    unittest.main()
