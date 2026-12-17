#!/usr/bin/env python3
"""Loads each web example in headless Chromium and drives it with
`window.skald.run`: the module loads, WebGPU starts (SwiftShader) and a
command answers. Then every app runs again drawing on the CPU (`?gpu=off`,
the fallback for browsers without WebGPU), and once more on WebGPU with its
device taken away until the window gives up on WebGPU
(`window.skald.gpu(true)`, as a crashed GPU process does): after each loss
but the last it must draw again on a new device, and after the last on the
CPU. (Dawn runs on SwiftShader's Vulkan: through ANGLE its devices get lost
by themselves soon after they draw.) Exits non-zero when an app fails.

usage: web_smoke.py [WEB_DIR]   (default build/web, as `make web` leaves it)

Each app gets `tree` (and the counter `click #inc` twice, expecting "2"),
must draw a frame, and must then run no frames for 2 idle seconds (the page
draws on demand), but for its caret's blinks where a field has the focus.
On the CPU (and after the losses) the canvas must show exactly what a
`screenshot` renders.
Last, the todo app runs in a page that hosts a native <input> beside a
smaller canvas (`host`): with the input focused, Skald relaying out (the
canvas resized) must not take the focus, and typing goes to the input; a
press on blank page and then back on Skald's focused field (its caret
unchanged) must give the typing back to the field; `quit` must end the
app with nothing else waking the page, refuse commands after, and leave the
page's paste and resizing without errors.
CHROMIUM names the browser (default: chromium on the PATH).
"""
import functools
import http.server
import json
import os
import re
import select
import shutil
import subprocess
import sys
import tempfile
import threading
import time

APPS = {
    'counter': ['click #inc', 'click #inc', 'tree'],
    'todo': ['tree'],
    'widgets': ['tree'],
    'music': ['tree'],
}

# Apps whose field has the focus once they start: its caret blinks (a frame
# each CARET_BLINK_MS, 500, for the first 10 s), up to 5 frames in 2 s.
BLINKING = {'todo'}

# After the probe, the mouse clicks and a finger taps this node of the app
# (real DOM pointer events, through the canvas).
PRESS = {'counter': '#inc'}

# Variants: the query each load adds.
VARIANTS = {'gpu': '', 'cpu': '&gpu=off', 'lost': ''}

# How many lost devices make the window draw on the CPU (web.odin,
# WEB_GPU_LOSSES_MAX).
GPU_LOSSES_MAX = 3

# Waits for window.skald (the module loads asynchronously), runs the commands
# and writes the replies, or the page's error, into <pre id="probe">; its
# last line is STATS: frames drawn, frames run in 2 idle seconds, on the
# CPU how the canvas compares with a screenshot and, with `lose`, what came
# after each lost device.
PROBE = '''<script>
const commands = %s;
const cpu = %s;
const lose = %s;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// The canvas's pixels against the screenshot's PNG ("equal" or the worst
// difference): what the CPU backend put on the canvas, partial frames
// included, is what `render` draws. The clock stops first (animations), and
// the frame that shows where it stopped is drawn.
async function compare() {
	window.skald.run("clock step 0");
	await sleep(200);
	const canvas = document.getElementById("skald");
	const shown = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
	const shot = window.skald.run("screenshot probe");
	const bitmap = await createImageBitmap(await (await fetch(shot.png)).blob(), { colorSpaceConversion: "none", premultiplyAlpha: "none" });
	if (bitmap.width !== canvas.width || bitmap.height !== canvas.height) return `canvas ${canvas.width}x${canvas.height}, screenshot ${bitmap.width}x${bitmap.height}`;
	const scratch = new OffscreenCanvas(bitmap.width, bitmap.height).getContext("2d");
	scratch.drawImage(bitmap, 0, 0);
	const rendered = scratch.getImageData(0, 0, bitmap.width, bitmap.height).data;
	let worst = 0;
	for (let i = 0; i < shown.length; i++) worst = Math.max(worst, Math.abs(shown[i] - rendered[i]));
	return worst === 0 ? "equal" : `differs by up to ${worst}`;
}
// Takes the WebGPU device away up to `lose` times, each once the window
// draws with one, until it draws on the CPU; after each the canvas must
// show the current frame again, drawn on what came next (a new device, or
// the CPU: a lost device's replacement draws the frame again). Returns what
// it drew on each time ("nothing" when it did not within 10 s).
async function losses() {
	const after = [];
	const settled = (g, k) => g.losses >= k && g.backend !== "pending" && g.shown;
	for (let k = 1; k <= lose; k++) {
		for (let i = 0; i < 200 && window.skald.gpu().backend === "pending"; i++) await sleep(50);
		const g0 = window.skald.gpu(true);
		if (g0.backend !== "gpu") break;
		const k1 = g0.losses + 1;
		let g = window.skald.gpu();
		for (let i = 0; i < 200 && !settled(g, k1); i++) {
			await sleep(50);
			g = window.skald.gpu();
		}
		after.push(settled(g, k1) ? g.backend : "nothing");
	}
	return after;
}
async function probe() {
	const out = commands.map((c) => JSON.stringify(window.skald.run(c)));
	const presented = () => window.skald.run("perf").perf.counters.presented;
	for (let i = 0; i < 200 && presented() === 0; i++) await sleep(50);
	const lost = lose ? await losses() : null;
	await sleep(500);
	const before = window.skald.frames;
	await sleep(2000);
	// Frames drawn with WebGPU: a GPU run proves it drew on the GPU (not
	// only on the CPU after a loss), a CPU run that it did not.
	const g = window.skald.gpu();
	const stats = { presented: presented(), idle_frames: window.skald.frames - before, gpu_frames: g.frames, gpu_losses: g.losses };
	if (lost) Object.assign(stats, { lost, gpu: window.skald.gpu() });
	if (cpu || lose) stats.canvas = await compare();
	out.push("STATS " + JSON.stringify(stats));
	return out;
}
// The probe's lines, once the module has loaded (or the page shows an error).
window.__probe = (async () => {
	for (let i = 0; i < 600 && !(window.skald && window.skald.run) && !document.getElementById("error"); i++) await sleep(50);
	const err = document.getElementById("error");
	try { return err ? ["PAGE ERROR " + err.textContent] : await probe(); }
	catch (e) { return ["EXCEPTION " + e]; }
})();
</script></body>'''


# The host page: the canvas smaller than the window, a native input beside it.
HOST_PAGE = '''<style>#skald { width: 600px !important; height: 500px !important } #host { position: fixed; left: 700px; top: 300px; width: 200px }</style>
<input id="host" aria-label="host input">
<script>
window.__errors = [];
window.addEventListener("error", (e) => window.__errors.push(String(e.message)));
window.__ready = (async () => {
	const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
	for (let i = 0; i < 600 && !(window.skald && window.skald.run) && !document.getElementById("error"); i++) await sleep(50);
	if (document.getElementById("error")) return "PAGE ERROR " + document.getElementById("error").textContent;
	for (let i = 0; i < 200 && window.skald.run("perf").perf.counters.presented === 0; i++) await sleep(50);
	return "ready";
})();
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
        for variant, query in VARIANTS.items():
            for app, commands in APPS.items():
                probe = f'probe-{app}.html'
                with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
                    lose = GPU_LOSSES_MAX if variant == 'lost' else 0
                    f.write(index.replace('</body>', PROBE % (json.dumps(commands), json.dumps(variant == 'cpu'), lose)))
                try:
                    replies = run(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app={app}{query}', PRESS.get(app))
                finally:
                    os.remove(os.path.join(web, probe))
                problem, stats = check(app, variant, replies)
                print(f'{app:<8} {variant}  {"ok" if not problem else "FAILED: " + problem}  {stats}')
                failed += bool(problem)
        probe = 'probe-host.html'
        with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
            f.write(index.replace('</body>', HOST_PAGE))
        try:
            problem = run_host(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app=todo&gpu=off')
        finally:
            os.remove(os.path.join(web, probe))
        print(f'{"todo":<8} host  {"ok" if not problem else "FAILED: " + problem}')
        failed += bool(problem)
    server.shutdown()
    if failed:
        sys.exit(f'web_smoke: {failed} of {len(APPS) * len(VARIANTS) + 1} runs failed')


def run_host(chromium, profile, url):
    """The todo app in a page with its own input (HOST_PAGE): returns what
    went wrong, "" when nothing did."""
    env = {k: v for k, v in os.environ.items() if k != 'LD_LIBRARY_PATH'}
    args = [chromium, '--headless=new', '--no-sandbox', '--use-angle=swiftshader', f'--user-data-dir={profile}', '--window-size=1024,768']
    browser = Devtools(args, env)
    try:
        target = browser.send('Target.createTarget', {'url': url})['targetId']
        session = browser.send('Target.attachToTarget', {'targetId': target, 'flatten': True})['sessionId']
        evaluate = lambda expression: browser.send('Runtime.evaluate', {'expression': expression, 'awaitPromise': True, 'returnByValue': True},
                                                   session).get('result', {}).get('value')
        click = lambda x, y: [browser.send('Input.dispatchMouseEvent', {'type': kind, 'x': x, 'y': y, 'button': 'left', 'clickCount': 1}, session)
                              for kind in ('mouseMoved', 'mousePressed', 'mouseReleased')]
        deadline = time.monotonic() + 120
        ready = None
        while ready is None and time.monotonic() < deadline:
            ready = evaluate('window.__ready')
            if not isinstance(ready, str):
                ready = None
                time.sleep(0.1)
        if ready != 'ready':
            return ready or 'the page never got ready'
        if evaluate('document.activeElement && document.activeElement.tagName') != 'TEXTAREA':
            return 'at load, the focused #entry does not have the IME textarea focused'
        # The host's input takes focus; Skald lays out again (its canvas
        # resized), which moves the textarea: it must not take the focus.
        evaluate('document.getElementById("host").focus()')
        evaluate('document.getElementById("skald").style.setProperty("width", "560px", "important")')
        time.sleep(0.5)
        if evaluate('document.activeElement && document.activeElement.id') != 'host':
            return f'a relayout took the focus from the host input (to {evaluate("document.activeElement && document.activeElement.tagName")})'
        browser.send('Input.insertText', {'text': 'h'}, session)
        time.sleep(0.2)
        if evaluate('document.getElementById("host").value') != 'h':
            return 'typing did not reach the focused host input'
        # Blank page, then back on the field at its unchanged caret.
        click(800, 100)
        time.sleep(0.2)
        if not evaluate('document.activeElement === document.body'):
            return 'a press on blank page left the focus on ' + str(evaluate('document.activeElement && document.activeElement.tagName'))
        tree = evaluate('window.skald.run("tree").tree') or ''
        at = re.search(r'#entry\b[^\n\[]*\[(\d+),(\d+) (\d+)x(\d+)\]', tree)
        if not at:
            return 'no #entry in the tree'
        x, y, w, h = map(int, at.groups())
        click(x + w - 4, y + h / 2)
        time.sleep(0.2)
        browser.send('Input.insertText', {'text': 'z'}, session)
        time.sleep(0.3)
        tree = evaluate('window.skald.run("tree").tree') or ''
        if not re.search(r'#entry "z"', tree):
            line = next((l for l in tree.splitlines() if '#entry' in l), '')
            return f'typing after a press back on the field did not reach it: {line.strip()}'
        # The browser's keys stay the browser's (not default-prevented),
        # editing keys in the field are Skald's.
        key = lambda k, code, alt='false': evaluate(f'document.activeElement.dispatchEvent(new KeyboardEvent("keydown", {{ key: "{k}", code: "{code}", altKey: {alt}, bubbles: true, cancelable: true }}))')
        for k, code, alt in (('F5', 'F5', 'false'), ('ArrowLeft', 'ArrowLeft', 'true'), ('ArrowRight', 'ArrowRight', 'true')):
            if key(k, code, alt) is not True:
                return f'{k}{" with Alt" if alt == "true" else ""} was taken from the browser'
        if key('ArrowLeft', 'ArrowLeft') is not False:
            return 'ArrowLeft in the field was left to the browser'
        # The open dropdown's combo box controls a list box; the option the
        # keyboard is on is its active descendant; Escape takes both away.
        popup = '(() => { const c = document.querySelector("#skald-a11y [role=combobox]"); if (!c) return {error: "no combobox"}; ' \
                'const box = c.getAttribute("aria-controls") && document.getElementById(c.getAttribute("aria-controls")); ' \
                'const act = c.getAttribute("aria-activedescendant"); const opt = act && document.getElementById(act); ' \
                'return {box: box ? box.getAttribute("role") : null, act, opt: opt ? opt.getAttribute("role") : null, selected: opt ? opt.getAttribute("aria-selected") : null}; })()'
        evaluate('window.skald.run("click #filter")')
        time.sleep(0.2)
        first = evaluate(popup) or {}
        if first.get('box') != 'listbox' or first.get('opt') != 'option' or first.get('selected') != 'true':
            return f'the open dropdown in the mirror: {first}'
        evaluate('window.skald.run("key down")')
        time.sleep(0.2)
        second = evaluate(popup) or {}
        if second.get('act') == first.get('act') or second.get('selected') != 'true':
            return f'Down did not move the active option: {first} then {second}'
        evaluate('window.skald.run("key escape")')
        time.sleep(0.2)
        closed = evaluate(popup) or {}
        if closed.get('box') is not None or closed.get('act') is not None:
            return f'after Escape the combo box still points at its popup: {closed}'
        # `quit` on an idle page ends the app without anything else waking
        # it; no command runs after; the page's paste and the canvas's
        # resizing reach no module.
        evaluate('window.skald.run("quit")')
        time.sleep(0.5)
        after = evaluate('(() => { try { window.skald.run("tree"); return "ran"; } catch (e) { return String(e.message); } })()')
        if after != 'skald: no app is running':
            return f'after quit, a command got: {after}'
        evaluate('document.getElementById("host").blur(); document.body.dispatchEvent(new ClipboardEvent("paste", { clipboardData: new DataTransfer(), bubbles: true }))')
        evaluate('document.getElementById("skald").style.setProperty("width", "500px", "important")')
        time.sleep(0.3)
        errors = evaluate('window.__errors')
        if errors:
            return f'errors after quit: {errors}'
        return ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        browser.close()


def run(chromium, profile, url, press):
    """Opens `url` in headless Chromium, driven over the DevTools protocol on
    a pipe (real time: idle frames are counted over real seconds), and
    returns the probe's lines. With `press` (a node's id) the mouse then
    clicks it and a finger taps it, real DOM pointer events, and a last line
    `POINTER` has the `tree` reply after."""
    # LD_LIBRARY_PATH (the dev shell's SDL3 and Vulkan) breaks Chromium's own
    # libraries; SwiftShader gives WebGPU without a GPU.
    env = {k: v for k, v in os.environ.items() if k != 'LD_LIBRARY_PATH'}
    # Dawn on SwiftShader's Vulkan: through ANGLE (the default) its devices
    # get lost by themselves soon after they draw, and new ones may not come.
    args = [chromium, '--headless=new', '--no-sandbox', '--enable-unsafe-webgpu', '--enable-unsafe-swiftshader',
            '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-webgpu-adapter=swiftshader',
            '--use-angle=swiftshader', f'--user-data-dir={profile}', '--window-size=1024,768']
    browser = Devtools(args, env)
    try:
        target = browser.send('Target.createTarget', {'url': url})['targetId']
        session = browser.send('Target.attachToTarget', {'targetId': target, 'flatten': True})['sessionId']
        evaluate = lambda expression: browser.send('Runtime.evaluate', {'expression': expression, 'awaitPromise': True, 'returnByValue': True},
                                                   session).get('result', {}).get('value')
        deadline = time.monotonic() + 120
        lines = None
        while lines is None and time.monotonic() < deadline:
            # Undefined until the page has loaded (the first context is
            # about:blank's; one that goes away mid-call answers an error).
            lines = evaluate('window.__probe')
            if not isinstance(lines, list):
                lines = None
                time.sleep(0.1)
        if lines is None:
            return ['NO PROBE (the page never ran it)']
        tree = evaluate('window.skald ? window.skald.run("tree").tree : ""') or ''
        at = re.search(re.escape(press) + r'\b[^\n\[]*\[(\d+),(\d+) (\d+)x(\d+)\]', tree) if press else None
        if at:
            x, y, w, h = map(int, at.groups())
            x, y = x + w / 2, y + h / 2
            for kind in ('mouseMoved', 'mousePressed', 'mouseReleased'):
                browser.send('Input.dispatchMouseEvent', {'type': kind, 'x': x, 'y': y, 'button': 'left', 'clickCount': 1}, session)
            browser.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': [{'x': x, 'y': y}]}, session)
            browser.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []}, session)
            time.sleep(0.3)
            lines.append('POINTER ' + json.dumps(evaluate('window.skald.run("tree")')))
        return lines
    except TimeoutError:
        return ['TIMEOUT (the browser stopped answering)']
    finally:
        browser.close()


class Devtools:
    """Chromium's DevTools protocol over --remote-debugging-pipe: JSON
    messages ended by NUL, commands on the browser's fd 3, replies and
    events on its fd 4."""

    def __init__(self, args, env):
        commands_in, self.commands = os.pipe()
        self.replies, replies_out = os.pipe()
        self.proc = subprocess.Popen(['sh', '-c', f'exec "$@" 3<&{commands_in} 4>&{replies_out}', 'sh', *args, '--remote-debugging-pipe'],
                                     env=env, pass_fds=(commands_in, replies_out), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.close(commands_in)
        os.close(replies_out)
        self.pending = b''
        self.last_id = 0

    def send(self, method, params=None, session=None, deadline=None):
        """Runs a command and returns its reply (its error as {'error': ...})."""
        self.last_id += 1
        message = {'id': self.last_id, 'method': method, 'params': params or {}}
        if session:
            message['sessionId'] = session
        os.write(self.commands, json.dumps(message).encode() + b'\0')
        deadline = deadline or time.monotonic() + 60
        while True:
            reply = self.receive(deadline)
            if reply.get('id') == self.last_id:
                return reply.get('result', reply)

    def receive(self, deadline):
        while b'\0' not in self.pending:
            ready, _, _ = select.select([self.replies], [], [], max(0, deadline - time.monotonic()))
            if not ready:
                raise TimeoutError
            chunk = os.read(self.replies, 1 << 16)
            if not chunk:
                raise TimeoutError
            self.pending += chunk
        message, self.pending = self.pending.split(b'\0', 1)
        return json.loads(message)

    def close(self):
        try:
            os.write(self.commands, json.dumps({'id': self.last_id + 1, 'method': 'Browser.close'}).encode() + b'\0')
            self.proc.wait(timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
            self.proc.wait()
        os.close(self.commands)
        os.close(self.replies)


def check(app, variant, replies):
    if not replies:
        return 'the probe returned nothing', ''
    first = replies[0]
    if not first.startswith('{'):
        return first, ''
    if not any(r.startswith('STATS ') for r in replies):
        return 'the probe returned no STATS line', ''
    pointer = [json.loads(r.removeprefix('POINTER ')) for r in replies if r.startswith('POINTER ')]
    stats = next(json.loads(r.removeprefix('STATS ')) for r in replies if r.startswith('STATS '))
    parsed = [json.loads(r) for r in replies if r.startswith('{')]
    bad = [r for r in parsed if not r.get('ok')]
    if bad:
        return json.dumps(bad[0]), stats
    if app == 'counter' and '#count "2"' not in parsed[-1].get('tree', ''):
        return 'two clicks on #inc did not make #count "2"', stats
    if stats['presented'] == 0:
        return 'no frame was drawn', stats
    # WebGPU drew in the GPU variants, never with ?gpu=off.
    if (variant == 'cpu') != (stats.get('gpu_frames', 0) == 0):
        return f'{stats.get("gpu_frames")} frames drawn with WebGPU in the {variant} variant', stats
    if stats['idle_frames'] > (5 if app in BLINKING else 0):
        return f'{stats["idle_frames"]} frames in 2 idle s', stats
    if variant == 'gpu' and stats.get('gpu_losses'):
        return f'{stats["gpu_losses"]} devices lost by themselves', stats
    if variant == 'lost':
        # Each loss but the last brings a new device that draws; the last
        # makes the window draw on the CPU.
        lost, gpu = stats.get('lost'), stats.get('gpu') or {}
        want = ['gpu'] * (GPU_LOSSES_MAX - 1) + ['cpu']
        if lost != want or gpu.get('backend') != 'cpu' or gpu.get('losses') != GPU_LOSSES_MAX:
            return f'after each lost device the window drew on {lost} and ended {gpu}, not on {want}', stats
    if variant in ('cpu', 'lost') and stats['canvas'] != 'equal':
        return f'the canvas is not the screenshot: {stats["canvas"]}', stats
    if app in PRESS and not (pointer and '#count "4"' in (pointer[0] or {}).get('tree', '')):
        return 'a mouse click and a tap on #inc did not make #count "4"', stats
    return '', stats


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


if __name__ == '__main__':
    main()
