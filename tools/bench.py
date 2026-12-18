#!/usr/bin/env python3
"""Runs a benchmark commands file without a window and prints one table.

usage: bench.py APP FILE [--runs N] [--json OUT] [--compare BASE]

FILE's scenarios each start with a comment `# scenario NAME: ...` and end with
`perf` then `perf reset` (examples/music/bench.txt). The table has a row per
scenario: the updates that changed the frame, cascades, frames drawn, partial
frames, px drawn per frame, then the average microseconds per call of every
stage that ran. Times are wall clock and vary from run to run; the counters do
not. Exits non-zero when the app fails or a command fails (the app's stderr
is shown then).

--runs N       runs the file N times; each time is the minimum over the runs
               (the counters must agree, or it fails); a line under the table
               gives the spread of the runs (standard deviation over median).
--json OUT     also writes the result (per scenario: counters, gauges, the
               minimum times and, with --runs, each time's median and
               standard deviation) to OUT.
--compare BASE the base to compare with: another app, run the same way and
               alternating with APP run by run (so both see the same machine
               load), or a file --json wrote. Prints both tables, the base
               first, the change of every time and every changed counter;
               exits non-zero when a counter grew (more updates, cascades,
               frames or pixels drawn than the base).
"""
import argparse
import json
import re
import statistics
import subprocess
import sys

# Counters that may grow without anything getting slower: savings (partial
# and skipped frames) and a ratio (px per frame rises when a cheap frame is
# dropped). The others growing fails --compare.
NOT_REGRESSIONS = ('partial', 'skipped', 'px_per_frame')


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
        try:
            r = json.loads(reply)
        except ValueError:
            sys.stderr.write(run.stderr)
            sys.exit(f'bench: {cmd}: the reply is not JSON: {reply[:200]}')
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
    every time; with several runs also each time's median and standard
    deviation (`us_median`, `us_stddev`)."""
    first = runs[0]
    for other in runs[1:]:
        for scenario, s in other.items():
            if s['counters'] != first[scenario]['counters']:
                sys.exit(f'bench: {app}: counters of {scenario} differ between runs:\n  {first[scenario]["counters"]}\n  {s["counters"]}')
    if len(runs) > 1:
        for scenario, s in first.items():
            samples = {stage: [r[scenario]['us'][stage] for r in runs] for stage in s['us']}
            s['us'] = {stage: min(v) for stage, v in samples.items()}
            s['us_median'] = {stage: statistics.median(v) for stage, v in samples.items()}
            s['us_stddev'] = {stage: statistics.stdev(v) for stage, v in samples.items()}
    return first


def spread_line(scenarios, runs):
    """The run-to-run noise of the times: the median and the largest
    standard deviation over median of every time."""
    spreads = [(s['us_stddev'][stage] / med * 100, f'{name} {stage}')
               for name, s in scenarios.items() for stage, med in s['us_median'].items() if med > 0]
    if not spreads:
        return ''
    worst = max(spreads)
    return f'spread over {runs} runs (stddev / median): median {statistics.median(p for p, _ in spreads):.1f}%, largest {worst[0]:.1f}% ({worst[1]})'


def grown(scenarios, base):
    """Per scenario, the counters that changed from `base`: [(scenario,
    counter, base value, value)]."""
    out = []
    for name, s in scenarios.items():
        b = base.get(name, {}).get('counters', {})
        for k, v in s['counters'].items():
            if b.get(k, 0) != v:
                out.append((name, k, b.get(k, 0), v))
    return out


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
    cell also shows its change from the base. Each column is as wide as its
    widest cell, two spaces apart."""
    stages = []
    for s in scenarios.values():
        for stage in s['us']:
            if stage not in stages:
                stages.append(stage)
    rows = [['scenario', 'updates', 'cascades', 'frames', 'partial', 'px/frame'] + stages]
    for name, s in scenarios.items():
        c = s['counters']
        row = [name] + [str(c[k]) for k in ('updates', 'cascades', 'presented', 'partial', 'px_per_frame')]
        for stage in stages:
            us = s['us'].get(stage)
            if us is None:
                row.append('-')
            elif base and base.get(name, {}).get('us', {}).get(stage, 0) > 0:
                row.append(f'{us:.1f} {(us / base[name]["us"][stage] - 1) * 100:+.0f}%')
            else:
                row.append(f'{us:.1f}')
        rows.append(row)
    widths = [max(len(r[k]) for r in rows) for k in range(len(rows[0]))]
    return '\n'.join('  '.join([r[0].ljust(widths[0])] + [cell.rjust(w) for cell, w in zip(r[1:], widths[1:])]) for r in rows)


def main():
    ap = argparse.ArgumentParser(usage=__doc__.strip().splitlines()[2].removeprefix('usage: '))
    ap.add_argument('app')
    ap.add_argument('file')
    ap.add_argument('--runs', type=int, default=1)
    ap.add_argument('--json')
    ap.add_argument('--compare', metavar='BASE')
    args = ap.parse_args()
    runs = max(1, args.runs)
    # A base read from a file is not run again.
    base_file = None
    if args.compare and args.compare.endswith('.json'):
        with open(args.compare, encoding='utf-8') as f:
            base_file = json.load(f)
    apps = [args.compare, args.app] if args.compare and not base_file else [args.app]
    results = bench(apps, args.file, runs)
    scenarios, peak, scale, start = results[-1]
    note = f'average µs per call, minimum of {runs} runs' if runs > 1 else 'average µs per call'
    changed = []
    if args.compare:
        if base_file:
            base, base_peak, base_start = base_file['scenarios'], base_file['peak_kib'], base_file['startup_us']
            if base_file['scale'] != scale:
                sys.exit(f'bench: {args.compare} was drawn at scale {base_file["scale"]}, {args.app} at {scale}')
        else:
            base, base_peak, _, base_start = results[0]
        print(f'{args.compare} (base), peak {base_peak // 1024} MiB, {startup_line(base_start)}')
        print(table(base))
        if runs > 1 and not base_file:
            print(spread_line(base, runs))
        print(f'\n{args.app}, peak {peak // 1024} MiB, {startup_line(start)}, change from the base')
        print(table(scenarios, base))
        if runs > 1:
            print(spread_line(scenarios, runs))
        changed = grown(scenarios, base)
        for name, k, was, now in changed:
            print(f'{name}: {k} {was} -> {now}')
    else:
        print(table(scenarios))
        if runs > 1:
            print(spread_line(scenarios, runs))
        print(f'peak resident memory {peak // 1024} MiB; {startup_line(start)}')
    print(f'{note}; frames are frames drawn at scale {scale}; times vary from run to run, counters do not')
    if args.json:
        with open(args.json, 'w', encoding='utf-8') as f:
            json.dump({'scale': scale, 'peak_kib': peak, 'startup_us': start, 'scenarios': scenarios}, f, indent=1)
    worse = [(name, k) for name, k, was, now in changed if now > was and k not in NOT_REGRESSIONS]
    if worse:
        sys.exit('bench: counters grew against the base: ' + ', '.join(f'{name} {k}' for name, k in worse))


if __name__ == '__main__':
    main()
