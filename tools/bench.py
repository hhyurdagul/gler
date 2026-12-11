#!/usr/bin/env python3
"""Runs a benchmark commands file without a window and prints one table.

usage: bench.py APP FILE

FILE's scenarios each start with a comment `# scenario NAME: ...` and end with
`perf` then `perf reset` (examples/music/bench.txt). The table has a row per
scenario: the updates that changed the frame, cascades, frames drawn, partial
frames, px drawn per frame, then the average microseconds per call of every
stage that ran. Times are wall clock and vary from run to run; the counters do
not. Exits non-zero when the app fails or a command fails.
"""
import json
import re
import subprocess
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__.strip().splitlines()[2])
    app, path = sys.argv[1], sys.argv[2]
    # The commands that get a reply, in order (`run` skips blank lines and
    # comments), and the scenario each `perf` closes.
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

    stages = [s for s in rows[0][1]['stages'] if any(p['stages'][s]['calls'] for _, p in rows)]
    head = f"{'scenario':<16}{'updates':>8}{'cascades':>9}{'frames':>7}{'partial':>8}{'px/frame':>10}"
    print(head + ''.join(f'{s:>9}' for s in stages))
    for scenario, p in rows:
        c = p['counters']
        px = c['drawn_px'] // c['presented'] if c['presented'] else 0
        line = f"{scenario:<16}{p['stages']['update']['calls']:>8}{c['cascades']:>9}{c['presented']:>7}{c['partial']:>8}{px:>10}"
        for s in stages:
            t = p['stages'][s]
            line += f"{t['avg_us']:>9.1f}" if t['calls'] else f"{'-':>9}"
        print(line)
    print(f'average µs per call; frames are frames drawn at scale {rows[0][1]["scale"]}; times vary from run to run, counters do not')


if __name__ == '__main__':
    main()
