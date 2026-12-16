#!/usr/bin/env python3
"""Runs a benchmark commands file without a window and prints one table.

usage: bench.py APP FILE [--runs N] [--json OUT] [--compare OTHER_APP]

FILE's scenarios each start with a comment `# scenario NAME: ...` and end with
`perf` then `perf reset` (examples/music/bench.txt). The table has a row per
scenario: the updates that changed the frame, cascades, frames drawn, partial
frames, px drawn per frame, then the average microseconds per call of every
stage that ran. Times are wall clock and vary from run to run; the counters do
not. Exits non-zero when the app fails or a command fails.

--runs N       runs the file N times; each time is the minimum over the runs
               (the counters must agree, or it fails).
--json OUT     also writes the result (per scenario: counters, gauges and
               times) to OUT, the form tools/budget.py reads.
--compare APP  runs OTHER_APP the same way, alternating with APP run by run
               (so both see the same machine load), and prints both tables
               and the change of every time, OTHER_APP first as the base.
"""
import argparse
import json
import re
import subprocess
import sys


def commands_of(path):
    """The commands that get a reply, in order (`run` skips blank lines and
    comments), and the scenario each `perf` closes."""
    commands, name = [], None
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            m = re.match(r'#\s*scenario\s+([^\s:]+)', line)
            if m:
                name = m.group(1)
            if line == '' or line.startswith('#'):
                continue
            commands.append((line, name))
    return commands


def run_once(app, path, commands):
    """One run of `app run path`: [(scenario, perf reply)] and the peak
    resident memory of the run in KiB, as the app reports it (the last
    `perf`'s memory.peak_kib: getrusage of a child would also count this
    script's memory at the fork)."""
    # run's summary goes to stderr: shown only when something failed.
    run = subprocess.run([app, 'run', path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    replies = run.stdout.splitlines()
    rows = []
    for (cmd, scenario), reply in zip(commands, replies):
        r = json.loads(reply)
        if not r.get('ok'):
            sys.stderr.write(run.stderr)
            sys.exit(f'bench: {cmd}: {r.get("error")}')
        if cmd == 'perf':
            rows.append((scenario or f'#{len(rows) + 1}', r['perf']))
    if run.returncode != 0 or len(replies) != len(commands):
        sys.stderr.write(run.stderr)
        sys.exit(f'bench: {app} run {path} failed (status {run.returncode}, {len(replies)} of {len(commands)} replies)')
    if not rows:
        sys.exit(f'bench: {path} has no `perf` command')
    return rows, rows[-1][1].get('memory', {}).get('peak_kib', 0)


def startup_line(start):
    """Startup times for a table's heading."""
    return 'startup µs: ' + ', '.join(f'{k} {v:.0f}' for k, v in start.items() if v)


def startup_of(rows):
    """The startup times (µs) the run's last `perf` reports."""
    return {k.removesuffix('_us'): v for k, v in rows[-1][1].get('startup', {}).items()}


def summarize(rows):
    """Per scenario: the counters, gauges and average µs per stage of one run.
    A scenario name used twice is an error (the second would hide the first)."""
    out = {}
    for scenario, p in rows:
        if scenario in out:
            sys.exit(f'bench: scenario {scenario} comes twice: each needs a name of its own')
        c = dict(p['counters'])
        c['updates'] = p['stages']['update']['calls']
        c['px_per_frame'] = c['drawn_px'] // c['presented'] if c['presented'] else 0
        out[scenario] = {
            'counters': c,
            'gauges': p.get('gauges', {}),
            'us': {s: t['avg_us'] for s, t in p['stages'].items() if t['calls']},
        }
    return out


def merge(runs, app):
    """The runs of one app as one: counters checked equal, the minimum of
    every time."""
    first = runs[0]
    for other in runs[1:]:
        for scenario, s in other.items():
            if s['counters'] != first[scenario]['counters']:
                sys.exit(f'bench: {app}: counters of {scenario} differ between runs:\n  {first[scenario]["counters"]}\n  {s["counters"]}')
            for stage, us in s['us'].items():
                first[scenario]['us'][stage] = min(first[scenario]['us'][stage], us)
    return first


def bench(apps, path, runs=1):
    """Runs every app in `apps` `runs` times, alternating; returns per app,
    in order, (scenarios, peak KiB, scale, startup µs). An app may be listed
    twice (to see the noise of a comparison)."""
    commands = commands_of(path)
    results = [[] for _ in apps]
    peaks = [0] * len(apps)
    starts = [{} for _ in apps]
    scale = 0
    for _ in range(runs):
        for k, app in enumerate(apps):
            rows, peak = run_once(app, path, commands)
            results[k].append(summarize(rows))
            peaks[k] = max(peaks[k], peak)
            run_start = startup_of(rows)
            starts[k] = run_start if not starts[k] else {s: min(starts[k][s], us) for s, us in run_start.items()}
            scale = rows[0][1]['scale']
    return [(merge(results[k], app), peaks[k], scale, starts[k]) for k, app in enumerate(apps)]


def table(scenarios, base=None):
    """The table of one app; with `base` (another app's scenarios) every time
    cell also shows its change from the base."""
    stages = []
    for s in scenarios.values():
        for stage in s['us']:
            if stage not in stages:
                stages.append(stage)
    width = 16 if base else 9
    head = f"{'scenario':<16}{'updates':>8}{'cascades':>9}{'frames':>7}{'partial':>8}{'px/frame':>10}"
    lines = [head + ''.join(f'{s:>{width}}' for s in stages)]
    for name, s in scenarios.items():
        c = s['counters']
        line = f"{name:<16}{c['updates']:>8}{c['cascades']:>9}{c['presented']:>7}{c['partial']:>8}{c['px_per_frame']:>10}"
        for stage in stages:
            us = s['us'].get(stage)
            if us is None:
                line += f"{'-':>{width}}"
            elif base and stage in base.get(name, {}).get('us', {}) and base[name]['us'][stage] > 0:
                change = (us / base[name]['us'][stage] - 1) * 100
                line += f"{us:>9.1f}{change:>+6.0f}%"
            else:
                line += f"{us:>{width}.1f}"
        lines.append(line)
    return '\n'.join(lines)


def main():
    ap = argparse.ArgumentParser(usage=__doc__.strip().splitlines()[2].removeprefix('usage: '))
    ap.add_argument('app')
    ap.add_argument('file')
    ap.add_argument('--runs', type=int, default=1)
    ap.add_argument('--json')
    ap.add_argument('--compare', metavar='OTHER_APP')
    args = ap.parse_args()
    apps = [args.compare, args.app] if args.compare else [args.app]
    results = bench(apps, args.file, max(1, args.runs))
    scenarios, peak, scale, start = results[-1]
    note = f'average µs per call, minimum of {args.runs} runs' if args.runs > 1 else 'average µs per call'
    if args.compare:
        base, base_peak, _, base_start = results[0]
        print(f'{args.compare} (base), peak {base_peak // 1024} MiB, {startup_line(base_start)}')
        print(table(base))
        print(f'\n{args.app}, peak {peak // 1024} MiB, {startup_line(start)}, change from the base')
        print(table(scenarios, base))
        for name, s in scenarios.items():
            if s['counters'] != base[name]['counters']:
                print(f'counters of {name} changed: {base[name]["counters"]} -> {s["counters"]}')
    else:
        print(table(scenarios))
        print(f'peak resident memory {peak // 1024} MiB; {startup_line(start)}')
    print(f'{note}; frames are frames drawn at scale {scale}; times vary from run to run, counters do not')
    if args.json:
        with open(args.json, 'w', encoding='utf-8') as f:
            json.dump({'scale': scale, 'peak_kib': peak, 'startup_us': start, 'scenarios': scenarios}, f, indent=1)


if __name__ == '__main__':
    main()
