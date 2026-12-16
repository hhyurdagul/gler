#!/usr/bin/env python3
"""Checks built apps against tools/budgets.json: sizes, bench counters,
peak memory and (with --times) stage times. Exits non-zero past any budget.

usage: budget.py [--update] [--times] [--budgets FILE]

Sections of the budgets file:
  "web"            wasm files: raw, gzip -9 and brotli -q 11 bytes
  "<os>-<arch>"    this machine's release binaries, and bench files: per
                   scenario the counters and gauges (exact: they do not vary
                   from run to run), the peak resident memory of the run and
                   the average µs per stage call (only with --times: times
                   depend on the machine)

A budget is a ceiling. Something past it fails; something far under it is
reported, so the budget can be tightened (--update writes what was measured,
with the slack below, into the budgets file; review the diff before
committing it).
"""
import argparse
import gzip
import json
import os
import platform
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bench  # noqa: E402

BUDGETS = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'budgets.json')
# Headroom --update leaves above a measurement.
SIZE_SLACK = 1.002   # about 15 KB on a 7 MB app: small enough to see real growth
MEMORY_SLACK = 1.10  # allocator and kernel variance
TIME_SLACK = 3.0     # times are only checked on demand, on a known machine
RUNS = 3             # bench runs per check; times are the minimum
# Reported as room to tighten when a measurement is this far under budget.
TIGHTEN = 0.99
# Measured but not gated: savings (partial and skipped frames), and a ratio
# (px per frame: dropping a cheap frame raises it while the total falls; the
# total, drawn_px, is gated).
NOT_GATED = ('partial', 'skipped', 'px_per_frame')


def machine():
    return f'{sys.platform.removesuffix("2")}-{platform.machine().lower().replace("x86_64", "x64").replace("amd64", "x64")}'


def sizes(path, web):
    data = open(path, 'rb').read()
    out = {'bytes': len(data)}
    if web:
        out['gzip'] = len(gzip.compress(data, 9, mtime=0))
        brotli = shutil.which('brotli')
        if not brotli:
            sys.exit('budget: no `brotli` command (it is in the Nix dev shell)')
        out['brotli'] = len(subprocess.run([brotli, '-q', '11', '-c'], input=data, stdout=subprocess.PIPE, check=True).stdout)
    return out


class Report:
    def __init__(self):
        self.failed, self.lines = 0, []

    def check(self, what, got, limit, unit='', slack=1.0):
        if got > limit:
            self.failed += 1
            self.lines.append(f'OVER   {what}: {got:,}{unit} > {limit:,}{unit} (+{(got / limit - 1) * 100:.1f}%)' if limit else f'OVER   {what}: {got:,}{unit} > 0')
        # Room to tighten: an update (which adds `slack`) would lower it.
        elif limit and got * slack < limit * TIGHTEN:
            self.lines.append(f'under  {what}: {got:,}{unit} < {limit:,}{unit} ({(got / limit - 1) * 100:.1f}%; --update tightens it)')


def ceil(x, slack):
    return int(x * slack + 0.999)


def check_bench(r, path, b, scenarios, scale, times=False):
    """Checks one bench file's results against its budget `b`, both ways: a
    measured scenario or metric with no budget, a budgeted one no longer
    measured and another scale each fail, as anything past a budget does."""
    if b.get('scale') != scale:
        r.failed += 1
        r.lines.append(f'SCALE  {path}: measured at scale {scale}, budgeted at {b.get("scale")} (--update takes it)')
    want_all = b.get('scenarios', {})
    for name in want_all:
        if name not in scenarios:
            r.failed += 1
            r.lines.append(f'GONE   {path} scenario {name}: budgeted, not measured (--update drops it)')
    for name, s in scenarios.items():
        want = want_all.get(name)
        if want is None:
            r.failed += 1
            r.lines.append(f'NEW    {path} scenario {name}: no budget (--update adds it)')
            continue
        for group in ('counters', 'gauges'):
            for k in want.get(group, {}):
                if k not in s[group] and k not in NOT_GATED:
                    r.failed += 1
                    r.lines.append(f'GONE   {path} {name} {k}: budgeted, not measured')
            for k, v in s[group].items():
                if k in NOT_GATED:
                    continue
                if k not in want.get(group, {}):
                    r.failed += 1
                    r.lines.append(f'NEW    {path} {name} {k}: {v:,} has no budget (--update adds it)')
                    continue
                r.check(f'{path} {name} {k}', v, want[group][k])
        if times:
            for stage, us in s['us'].items():
                r.check(f'{path} {name} {stage} µs', us, want.get('us', {}).get(stage, 0), slack=TIME_SLACK)


def new_machine(budgets, here):
    """A section for machine `here`, which has none: the files and bench apps
    of another machine's section (the same builds), with no limits yet, for
    --update to measure. None when no other machine has one."""
    for name, section in sorted(budgets.items()):
        if name in ('web', here):
            continue
        return {
            'files': {path: {} for path in section.get('files', {})},
            'bench': {path: {'app': b['app']} for path, b in section.get('bench', {}).items()},
        }
    return None


def changes(what, old, new, unit=''):
    """Prints how the budgets `new` differ from `old` (one line each), so the
    cost or saving of a change can go into its commit message."""
    for k in sorted(set(old) | set(new)):
        a, b = old.get(k), new.get(k)
        if a == b:
            continue
        if not a:
            print(f'new      {what} {k}: {b:,}{unit}')
        elif b is None:
            print(f'gone     {what} {k}')
        else:
            print(f'{"grew" if b > a else "shrank":<8} {what} {k}: {a:,} -> {b:,}{unit} ({(b / a - 1) * 100:+.1f}%)')


def main():
    ap = argparse.ArgumentParser(usage=__doc__.strip().splitlines()[3].removeprefix('usage: '))
    ap.add_argument('--update', action='store_true')
    ap.add_argument('--times', action='store_true')
    ap.add_argument('--budgets', default=BUDGETS)
    args = ap.parse_args()
    budgets = {}
    if os.path.exists(args.budgets):
        with open(args.budgets, encoding='utf-8') as f:
            budgets = json.load(f)
    here = machine()
    if here not in budgets:
        if not args.update:
            sys.exit(f'budget: {args.budgets} has no "{here}" section (run with --update on this machine to start one)')
        section = new_machine(budgets, here)
        if section is None:
            sys.exit(f'budget: {args.budgets} has no machine section to take the files and bench apps from; write one for "{here}" by hand')
        budgets[here] = section
    r = Report()

    for section, web in (('web', True), (here, False)):
        files = budgets.get(section, {}).get('files', {})
        for path, limits in sorted(files.items()):
            if not os.path.exists(path):
                sys.exit(f'budget: {path} is not built (make budget builds everything)')
            got = sizes(path, web)
            if args.update:
                new = {k: ceil(v, SIZE_SLACK) for k, v in got.items()}
                changes(f'{path}', limits, new, ' B')
                files[path] = new
                continue
            for k, v in got.items():
                r.check(f'{path} {k}', v, limits.get(k, 0), ' B', SIZE_SLACK)

    for path, b in sorted(budgets.get(here, {}).get('bench', {}).items()):
        (scenarios, peak, scale, start), = bench.bench([b['app']], path, RUNS)
        if args.update:
            changes(f'{path} peak memory', {'kib': b.get('peak_kib', 0)}, {'kib': ceil(peak, MEMORY_SLACK)}, ' KiB')
            b['peak_kib'] = ceil(peak, MEMORY_SLACK)
            b['scale'] = scale
            b['startup_us'] = {k: round(v * TIME_SLACK, 1) for k, v in start.items() if v}
            for name in b.get('scenarios', {}):
                if name not in scenarios:
                    print(f'gone     {path} scenario {name}')
            for name, s in scenarios.items():
                old = b.get('scenarios', {}).get(name, {})
                for group in ('counters', 'gauges'):
                    changes(f'{path} {name}', old.get(group, {}), s[group])
            b['scenarios'] = {name: {
                'counters': s['counters'],
                'gauges': s['gauges'],
                'us': {stage: round(us * TIME_SLACK, 1) for stage, us in s['us'].items()},
            } for name, s in scenarios.items()}
            continue
        r.check(f'{path} peak memory', peak, b['peak_kib'], ' KiB', MEMORY_SLACK)
        if args.times:
            for k, v in start.items():
                if v:
                    r.check(f'{path} startup {k} µs', v, b.get('startup_us', {}).get(k, 0), slack=TIME_SLACK)
        check_bench(r, path, b, scenarios, scale, args.times)

    if args.update:
        with open(args.budgets, 'w', encoding='utf-8') as f:
            json.dump(budgets, f, indent=1, sort_keys=True)
            f.write('\n')
        print(f'budget: wrote {args.budgets}; review the diff before committing it')
        return
    for line in r.lines:
        print(line)
    if r.failed:
        sys.exit(f'budget: {r.failed} over budget')
    print(f'budget: all within budget ({here}{", times included" if args.times else ""})')


if __name__ == '__main__':
    main()
