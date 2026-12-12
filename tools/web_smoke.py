#!/usr/bin/env python3
"""Loads each web example in headless Chromium and drives it with
`window.skald.run`: the module loads, WebGPU starts (SwiftShader) and a
command answers. Exits non-zero when an app fails.

usage: web_smoke.py [WEB_DIR]   (default build/web, as `make web` leaves it)

Each app gets `tree` (and the counter `click #inc` twice, expecting "2").
CHROMIUM names the browser (default: chromium on the PATH).
"""
import functools
import html
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading

APPS = {
    'counter': ['click #inc', 'click #inc', 'tree'],
    'todo': ['tree'],
    'widgets': ['tree'],
    'music': ['tree'],
}

# Waits for window.skald (the module loads asynchronously), runs the commands
# and writes the replies, or the page's error, into <pre id="probe">.
PROBE = '''<script>
const commands = %s;
let tries = 0;
const tick = () => {
	tries++;
	const err = document.getElementById("error");
	if (!(window.skald && window.skald.run) && !err && tries < 600) { setTimeout(tick, 50); return; }
	let out;
	try { out = err ? ["PAGE ERROR " + err.textContent] : commands.map((c) => JSON.stringify(window.skald.run(c))); }
	catch (e) { out = ["EXCEPTION " + e]; }
	const p = document.createElement("pre");
	p.id = "probe";
	p.textContent = out.join("\\n");
	document.body.appendChild(p);
};
setTimeout(tick, 50);
</script></body>'''


def main():
    web = sys.argv[1] if len(sys.argv) > 1 else 'build/web'
    chromium = os.environ.get('CHROMIUM') or shutil.which('chromium') or shutil.which('chromium-browser')
    if not chromium:
        sys.exit('web_smoke: no chromium (it is in the `ci` dev shell: nix develop .#ci)')
    index = open(os.path.join(web, 'index.html'), encoding='utf-8').read()
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(QuietHandler, directory=web))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]
    failed = 0
    with tempfile.TemporaryDirectory() as profile:
        for app, commands in APPS.items():
            probe = f'probe-{app}.html'
            with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
                f.write(index.replace('</body>', PROBE % json.dumps(commands)))
            try:
                replies = run(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app={app}')
            finally:
                os.remove(os.path.join(web, probe))
            problem = check(app, replies)
            print(f'{app:<8} {"ok" if not problem else "FAILED: " + problem}')
            failed += bool(problem)
    server.shutdown()
    if failed:
        sys.exit(f'web_smoke: {failed} of {len(APPS)} apps failed')


def run(chromium, profile, url):
    # LD_LIBRARY_PATH (the dev shell's SDL3 and Vulkan) breaks Chromium's own
    # libraries; SwiftShader gives WebGPU without a GPU.
    env = {k: v for k, v in os.environ.items() if k != 'LD_LIBRARY_PATH'}
    args = [chromium, '--headless=new', '--no-sandbox', '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader',
            '--use-angle=swiftshader', f'--user-data-dir={profile}', '--virtual-time-budget=30000', '--dump-dom', url]
    out = subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=120).stdout
    m = re.search(r'<pre id="probe">(.*?)</pre>', out, re.S)
    return html.unescape(m.group(1)).splitlines() if m else ['NO PROBE (the page never ran it)']


def check(app, replies):
    first = replies[0] if replies else ''
    if not first.startswith('{'):
        return first
    parsed = [json.loads(r) for r in replies]
    bad = [r for r in parsed if not r.get('ok')]
    if bad:
        return json.dumps(bad[0])
    if app == 'counter' and '#count "2"' not in parsed[-1].get('tree', ''):
        return 'two clicks on #inc did not make #count "2"'
    return ''


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


if __name__ == '__main__':
    main()
