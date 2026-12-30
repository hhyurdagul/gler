#!/usr/bin/env python3
"""Loads each web example in headless Chromium and drives it with
`window.gler.run`: the module loads, WebGPU starts (SwiftShader) and a
command answers. Then every app runs again drawing on the CPU (`?gpu=off`,
the fallback for browsers without WebGPU), and once more on WebGPU with its
device taken away until the window gives up on WebGPU
(`window.gler.gpu(true)`, as a crashed GPU process does): after each loss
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
smaller canvas (`host`): with the input focused, Gler relaying out (the
canvas resized) must not take the focus, and typing goes to the input; a
press on blank page and then back on Gler's focused field (its caret
unchanged) must give the typing back to the field; `quit` must end the
app with nothing else waking the page, refuse commands after, and leave the
page's paste and resizing without errors. Then the widgets app's name field
and its Save dialog's field (`dialog`): keys, inserted text and IME
compositions must reach the focused field as the dialog opens over the
focused name field (during a composition too), when its field is pressed
or tabbed to, and after it closes; its actions menu, opened by a real
press, must be a menu of menu items in the accessibility mirror that real
keys move through and close.
Then the page-level API: `runGler` resolves to a controller, and its
`destroy()` must take everything away (`lifecycle`: counter started on
WebGPU, destroyed, started again on the CPU (the canvas had a WebGPU
context), destroyed, started again on WebGPU: after each destroy the
window's, document's and canvas's listeners, the page's nodes and style
sheets are what a page that never started has, no animation frame is
asked for, the WebGPU device was destroyed and its context unconfigured,
and no error or console error came); the page's copy and cut events
(`clipboard`: the widgets app's field gives its selection to the event's
clipboardData, the cut removes it, and Ctrl+C itself is left to the browser);
two apps in one page at once (`pair`: counter and todo, each in its
canvas: their mirrors and ids do not clash, commands, real presses and keys
reach only their own, and destroying one leaves the other working, and a
new app starts in the canvas it left); and the music example's Web Audio output (`audio`: no audio context before
the page's first gesture; after a real press, a running context whose
callbacks render the synthesized track, not silence; a pause stops it and
a play starts it again); keys told by name (`keys`: a number pad's arrow, a
phone's Enter), an app's timers in a hidden tab (`hidden`), and a page whose
Content-Security-Policy takes no inline styles (`csp`).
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
    'cube': ['clock step 500', 'click #spin', 'tree'], # (it spins no more: no frames while idle)
}

# Apps whose field has the focus once they start: its caret blinks (a frame
# each CARET_BLINK_MS, 500, for the first 10 s), up to 5 frames in 2 s.
BLINKING = {'todo'}

# After the probe, the mouse clicks and a finger taps this node of the app
# (real DOM pointer events, through the canvas).
PRESS = {'counter': '#inc'}

# After the probe, two fingers pinch this node to half its size and the wheel
# with Ctrl held takes it back to 60% (1.2 a notch).
PINCH = {'cube': '#view'}

# Variants: the query each load adds.
VARIANTS = {'gpu': '', 'cpu': '&gpu=off', 'lost': ''}

# Chromium's renderer sometimes stops answering altogether (not even
# Debugger.pause reaches it: it is blocked inside the browser, not in the
# page's script), about once in fifty loads on a busy machine, in the variant
# that destroys WebGPU devices; the build under test is not what hangs (main
# without this repository's scroll changes did the same). A load that hung is
# made again with a new browser, up to this many times.
HANG_TRIES = 3

def hung(replies):
    return len(replies) == 1 and replies[0].startswith(('TIMEOUT', 'NO PROBE'))

# How many lost devices make the window draw on the CPU (web.odin,
# WEB_GPU_LOSSES_MAX).
GPU_LOSSES_MAX = 3

# Waits for window.gler (the module loads asynchronously), runs the commands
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
	window.gler.run("clock step 0");
	await sleep(200);
	// On a loaded machine the frame may take longer than that to reach the
	// canvas: the comparison is made again for up to 5 s.
	let result;
	for (let tries = 0; tries < 25; tries++) {
		const canvas = document.getElementById("gler");
		const shown = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
		const shot = window.gler.run("screenshot probe");
		const bitmap = await createImageBitmap(await (await fetch(shot.png)).blob(), { colorSpaceConversion: "none", premultiplyAlpha: "none" });
		if (bitmap.width !== canvas.width || bitmap.height !== canvas.height) {
			result = `canvas ${canvas.width}x${canvas.height}, screenshot ${bitmap.width}x${bitmap.height}`;
		} else {
			const scratch = new OffscreenCanvas(bitmap.width, bitmap.height).getContext("2d");
			scratch.drawImage(bitmap, 0, 0);
			const rendered = scratch.getImageData(0, 0, bitmap.width, bitmap.height).data;
			let worst = 0;
			for (let i = 0; i < shown.length; i++) worst = Math.max(worst, Math.abs(shown[i] - rendered[i]));
			result = worst === 0 ? "equal" : `differs by up to ${worst}`;
		}
		if (result === "equal") break;
		await sleep(200);
	}
	return result;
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
		for (let i = 0; i < 200 && window.gler.gpu().backend === "pending"; i++) await sleep(50);
		const g0 = window.gler.gpu(true);
		if (g0.backend !== "gpu") break;
		const k1 = g0.losses + 1;
		let g = window.gler.gpu();
		for (let i = 0; i < 200 && !settled(g, k1); i++) {
			await sleep(50);
			g = window.gler.gpu();
		}
		after.push(settled(g, k1) ? g.backend : "nothing");
	}
	return after;
}
async function probe() {
	const out = commands.map((c) => JSON.stringify(window.gler.run(c)));
	const presented = () => window.gler.run("perf").perf.counters.presented;
	for (let i = 0; i < 200 && presented() === 0; i++) await sleep(50);
	const lost = lose ? await losses() : null;
	await sleep(500);
	const before = window.gler.frames, since = performance.now();
	await sleep(2000);
	const idle_s = (performance.now() - since) / 1000; // (more on a busy machine)
	// Frames drawn with WebGPU: a GPU run proves it drew on the GPU (not
	// only on the CPU after a loss), a CPU run that it did not.
	const g = window.gler.gpu();
	const stats = { presented: presented(), idle_frames: window.gler.frames - before, idle_s, gpu_frames: g.frames, gpu_losses: g.losses };
	if (lost) Object.assign(stats, { lost, gpu: window.gler.gpu() });
	if (cpu || lose) stats.canvas = await compare();
	out.push("STATS " + JSON.stringify(stats));
	return out;
}
// The probe's lines, once the module has loaded (or the page shows an error).
window.__probe = (async () => {
	for (let i = 0; i < 600 && !(window.gler && window.gler.run) && !document.getElementById("error"); i++) await sleep(50);
	const err = document.getElementById("error");
	try { return err ? ["PAGE ERROR " + err.textContent] : await probe(); }
	catch (e) { return ["EXCEPTION " + e]; }
})();
</script></body>'''


# Waits for the app to draw its first frame: window.__ready is "ready" then,
# or the page's error; window.__errors collects the page's uncaught errors.
READY = '''<script>
window.__errors = [];
window.addEventListener("error", (e) => window.__errors.push(String(e.message)));
window.__ready = (async () => {
	const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
	for (let i = 0; i < 600 && !(window.gler && window.gler.run) && !document.getElementById("error"); i++) await sleep(50);
	if (document.getElementById("error")) return "PAGE ERROR " + document.getElementById("error").textContent;
	for (let i = 0; i < 200 && window.gler.run("perf").perf.counters.presented === 0; i++) await sleep(50);
	return "ready";
})();
</script></body>'''

# The host page: the canvas smaller than the window, a native input beside it.
HOST_PAGE = '''<style>#gler { width: 600px !important; height: 500px !important } #host { position: fixed; left: 700px; top: 300px; width: 200px }</style>
<input id="host" aria-label="host input">
''' + READY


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
                    for attempt in range(HANG_TRIES):
                        replies = run(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app={app}{query}', PRESS.get(app), PINCH.get(app))
                        if not hung(replies):
                            break
                        print(f'{app:<8} {variant}  the browser hung ({replies[0]}): again with a new one ({attempt + 1} of {HANG_TRIES})', flush=True)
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
        probe = 'probe-dialog.html'
        with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
            f.write(index.replace('</body>', READY))
        try:
            problem = run_dialog(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app=widgets&gpu=off')
        finally:
            os.remove(os.path.join(web, probe))
        print(f'{"widgets":<8} dialog  {"ok" if not problem else "FAILED: " + problem}')
        failed += bool(problem)
        probe = 'probe-mirror.html'
        with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
            f.write(index.replace('</body>', READY))
        try:
            for app, check_mirror in (('todo', run_mirror_todo), ('widgets', run_mirror_widgets)):
                problem = check_mirror(chromium, profile, f'http://127.0.0.1:{port}/{probe}?app={app}&gpu=off')
                print(f'{app:<8} mirror  {"ok" if not problem else "FAILED: " + problem}')
                failed += bool(problem)
        finally:
            os.remove(os.path.join(web, probe))
        for name, test, query in (('lifecycle', run_lifecycle, ''), ('pair', run_pair, ''), ('clipboard', run_clipboard, '?app=widgets&gpu=off'), ('drag', run_drag, '?app=widgets&gpu=off'), ('audio', run_audio, '?app=music&gpu=off'), ('keys', run_keys, '?app=todo&gpu=off'), ('hidden', run_hidden, '?app=music&gpu=off'), ('csp', run_csp, '?app=todo&gpu=off')):
            probe = f'probe-{name}.html'
            with open(os.path.join(web, probe), 'w', encoding='utf-8') as f:
                f.write(manual_page(index, TWO_CANVASES if name == 'pair' else '') if name in ('lifecycle', 'pair') else index.replace('</body>', READY))
            try:
                problem = test(chromium, profile, f'http://127.0.0.1:{port}/{probe}{query}')
            finally:
                os.remove(os.path.join(web, probe))
            print(f'{name:<8} page  {"ok" if not problem else "FAILED: " + problem}')
            failed += bool(problem)
    server.shutdown()
    if failed:
        sys.exit(f'web_smoke: {failed} of {len(APPS) * len(VARIANTS) + 11} runs failed')


# What the mirror DOM says of the structure an app gave its tree: the
# heading with its level, the landmark, the live regions (a status that is
# a node of the app, the two the page keeps for `announce`).
MIRROR_QUERY = '''(() => {
	const m = document.querySelector("[data-gler-a11y]");
	const text = (e) => e && e.textContent;
	const heading = [...m.querySelectorAll("[role=heading]")].map((e) => ({ text: text(e), level: e.getAttribute("aria-level") }));
	const status = [...m.querySelectorAll("[role=status]")].map((e) => ({ text: text(e), live: e.getAttribute("aria-live") }));
	const a = document.querySelector("[data-gler-announcer]");
	const said = (role) => text(a.querySelector(`[role=${role}]`));
	return { headings: heading, main: m.querySelectorAll("[role=main]").length, status,
		polite: said("status"), assertive: said("alert"),
		field: document.activeElement && { tag: document.activeElement.tagName, invalid: document.activeElement.getAttribute("aria-invalid"), required: document.activeElement.getAttribute("aria-required") } };
})()'''


def run_mirror_todo(chromium, profile, url):
    """The todo app's accessibility mirror: a heading with its level, the
    main landmark, the item count as a polite live region; a required field
    that an empty Enter marks invalid (cleared by typing) and announces."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        info = page.evaluate(MIRROR_QUERY)
        if info['headings'] != [{'text': 'Todo', 'level': '1'}]:
            return f'the heading in the mirror: {info["headings"]}'
        if info['main'] != 1:
            return f'{info["main"]} main landmarks in the mirror'
        counts = [x for x in info['status'] if x['text'] == '0 items']
        if len(counts) != 1 or counts[0]['live'] != 'polite':
            return f'the count is not a polite live region in the mirror: {info["status"]}'
        if info['field'] != {'tag': 'TEXTAREA', 'invalid': None, 'required': 'true'}:
            return f'the focused field at load: {info["field"]}'
        page.evaluate('window.gler.run("key enter")')
        time.sleep(0.3)
        info = page.evaluate(MIRROR_QUERY)
        if info['field']['invalid'] != 'true':
            return f'an empty Enter did not mark the field invalid: {info["field"]}'
        if info['assertive'] != 'Type what needs doing first':
            return f'the assertive announcement: {info["assertive"]!r}'
        # Typing makes it valid again; an item added changes the count.
        page.evaluate('window.gler.run("type \\"Buy milk\\"")')
        time.sleep(0.2)
        info = page.evaluate(MIRROR_QUERY)
        if info['field']['invalid'] is not None:
            return f'typing left the field invalid: {info["field"]}'
        page.evaluate('window.gler.run("key enter")')
        time.sleep(0.3)
        info = page.evaluate(MIRROR_QUERY)
        if not any(x['text'] == '1 item' and x['live'] == 'polite' for x in info['status']):
            return f'the count after adding an item: {info["status"]}'
        # A command of many keys, each with events for the app, gets its own
        # reply (not the last command's), once the app handled them all.
        got = page.evaluate('window.gler.run("key ' + 'x enter ' * 30 + '")')
        if got.get('result') != 'pressed' or '31 items' not in page.tree():
            return f'the reply to a key command of 60 keys: {json.dumps(got)[:200]}'
        errors = page.evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_mirror_widgets(chromium, profile, url):
    """The widgets app's mirror: the main landmark, the heading of an open
    dialog with its level, and a polite announcement (the reset's) that goes
    to the page's live region."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        info = page.evaluate(MIRROR_QUERY)
        if info['main'] != 1 or info['headings']:
            return f'at load: {info["main"]} main landmarks, headings {info["headings"]}'
        if info['polite'] not in ('', None):
            return f'the polite region at load: {info["polite"]!r}'
        page.evaluate('window.gler.run("click #reset")')
        time.sleep(0.3)
        info = page.evaluate(MIRROR_QUERY)
        if info['headings'] != [{'text': 'Reset the controls?', 'level': '2'}]:
            return f'the open dialog\'s heading in the mirror: {info["headings"]}'
        page.evaluate('window.gler.run("click #confirm-reset")')
        time.sleep(0.3)
        info = page.evaluate(MIRROR_QUERY)
        if info['polite'] != 'Controls reset':
            return f'the polite announcement: {info["polite"]!r}'
        if info['assertive'] not in ('', None):
            return f'the assertive region said {info["assertive"]!r}'
        errors = page.evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


# index.html's own start, which the lifecycle test replaces with its own.
START = 'runGler(wasm, { gpu: params.get("gpu") !== "off" })'

# Records what the page's scripts would leave behind: errors, console
# errors and warnings, animation frames asked for, WebGPU devices destroyed
# and canvas contexts unconfigured.
SPY = '''<script>
window.__errors = [];
window.__console = [];
window.__raf = 0, window.__destroyed = 0, window.__unconfigured = 0;
window.addEventListener("error", (e) => window.__errors.push(String(e.message)));
window.addEventListener("unhandledrejection", (e) => window.__errors.push(String(e.reason)));
for (const level of ["error", "warn"]) {
	const was = console[level].bind(console);
	console[level] = (...a) => { window.__console.push(level + ": " + a.join(" ")); was(...a); };
}
const raf = window.requestAnimationFrame.bind(window);
window.requestAnimationFrame = (f) => { window.__raf++; return raf(f); };
if (window.GPUDevice) {
	const destroy = GPUDevice.prototype.destroy;
	GPUDevice.prototype.destroy = function () { window.__destroyed++; return destroy.call(this); };
	const unconfigure = GPUCanvasContext.prototype.unconfigure;
	GPUCanvasContext.prototype.unconfigure = function () { window.__unconfigured++; return unconfigure.call(this); };
}
</script>'''


# A second canvas beside the first (`pair`).
TWO_CANVASES = '''<style>#gler, #second { display: block; position: fixed; top: 0; width: 50vw; height: 100vh }
#gler { left: 0 } #second { left: 50vw }</style><canvas id="second"></canvas>'''


def manual_page(index, canvases=''):
    """index.html without its own start: the test starts and destroys."""
    assert START in index, 'index.html no longer starts the app as web_smoke expects'
    assert '<canvas id="gler"></canvas>' in index
    return index.replace('<canvas id="gler"></canvas>', '<canvas id="gler"></canvas>' + canvases, 1).replace(
        '<script src="odin.js">', SPY + '<script src="odin.js">', 1).replace(START, 'Promise.resolve()', 1)


def run_lifecycle(chromium, profile, url):
    """`runGler` three times in one page, `destroy` between: nothing may be
    left behind. Returns what went wrong, "" when nothing did."""
    page = Page(chromium, profile, url, gpu=True)
    try:
        evaluate = page.evaluate
        for _ in range(100):
            if evaluate('typeof runGler') == 'function':
                break
            time.sleep(0.1)
        sleep = time.sleep

        def listeners(expression):
            """How many listeners (type, capture) an object has."""
            obj = page.send('Runtime.evaluate', {'expression': expression}).get('result', {}).get('objectId')
            got = page.send('DOMDebugger.getEventListeners', {'objectId': obj, 'depth': 0}).get('listeners', [])
            return sorted((l['type'], l['useCapture']) for l in got)

        def state():
            return {
                'window': listeners('window'), 'document': listeners('document'), 'canvas': listeners('document.getElementById("gler")'),
                'body': listeners('document.body'),
                'nodes': evaluate('document.querySelectorAll("*").length'), 'sheets': evaluate('document.styleSheets.length'),
                'head': evaluate('document.head.children.length'),
                'style': evaluate('document.getElementById("gler").getAttribute("style") || ""'),
                'gler': evaluate('"gler" in window'),
            }

        before = state()
        if before['canvas']:
            return f'the canvas has listeners before any start: {before["canvas"]}'
        # What the first two starts take (GPU, then the CPU: that start
        # needs a new canvas, the old one had a WebGPU context) and the third
        # (GPU again).
        for n, gpu in enumerate(('true', 'false', 'true'), 1):
            started = evaluate(f'(async () => {{ window.__c = await runGler("counter.wasm", {{ gpu: {gpu} }}); '
                               'for (let i = 0; i < 400 && window.gler.run("perf").perf.counters.presented === 0; i++) await new Promise((r) => setTimeout(r, 50)); '
                               'return window.gler === window.__c ? "ok" : "window.gler is not the controller"; })()')
            if started != 'ok':
                return f'start {n}: {started}'
            if evaluate('Object.keys(window.__c).sort().join()') != 'audio,destroy,frames,gpu,run':
                return f'start {n}: the controller is {evaluate("Object.keys(window.__c).sort().join()")}'
            if gpu == 'true':
                for _ in range(100):
                    if evaluate('window.gler.gpu().backend') == 'gpu' and evaluate('window.gler.gpu().frames') > 0:
                        break
                    sleep(0.1)
                if evaluate('window.gler.gpu().backend') != 'gpu':
                    return f'start {n}: the window does not draw with WebGPU ({evaluate("window.gler.gpu().backend")})'
            elif evaluate('window.gler.gpu().backend') not in ('cpu',) and not evaluate('window.gler.gpu().shown'):
                return f'start {n}: the CPU start does not show a frame'
            clicked = evaluate('window.gler.run("click #inc") && window.gler.run("tree").tree')
            if '#count "1"' not in (clicked or ''):
                return f'start {n}: a click on #inc did not make #count "1" (a fresh app): {clicked}'
            if evaluate('document.querySelectorAll("[data-gler-a11y]").length') != 1:
                return f'start {n}: the page has no accessibility mirror'
            destroyed_before, unconfigured_before = evaluate('window.__destroyed'), evaluate('window.__unconfigured')
            evaluate('window.__c.destroy()')
            evaluate('window.__c.destroy()')  # a second one does nothing
            raf = evaluate('window.__raf')
            sleep(0.6)
            after = state()
            if after != before:
                return f'after destroy {n}, the page differs from before the start: ' + '; '.join(f'{k}: {before[k]} -> {after[k]}' for k in before if before[k] != after[k])
            if evaluate('window.__raf') != raf:
                return f'after destroy {n}, {evaluate("window.__raf") - raf} animation frames were asked for'
            if gpu == 'true' and (evaluate('window.__destroyed') != destroyed_before + 1 or evaluate('window.__unconfigured') != unconfigured_before + 1):
                return f'after destroy {n}, the WebGPU device was destroyed {evaluate("window.__destroyed") - destroyed_before} times and the context unconfigured {evaluate("window.__unconfigured") - unconfigured_before}'
            threw = evaluate('(() => { try { window.__c.run("tree"); return "ran"; } catch (e) { return e.message; } })()')
            if threw != 'gler: no app is running':
                return f'after destroy {n}, run gave: {threw}'
        for key in ('__errors', '__console'):
            got = evaluate(f'window.{key}')
            if got:
                return f'{key[2:]}: {got}'
        return ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_pair(chromium, profile, url):
    """Two apps in one page at once, each in its canvas (`canvas` option):
    the counter and the todo app. Their mirrors and ids must not clash, each
    takes its own input (commands, real presses, real keys), and destroying
    one leaves the other working. Returns what went wrong, "" when nothing
    did."""
    page = Page(chromium, profile, url)
    try:
        evaluate = page.evaluate
        for _ in range(100):
            if evaluate('typeof runGler') == 'function':
                break
            time.sleep(0.1)
        start = lambda name, app, canvas: evaluate(
            f'(async () => {{ window.{name} = await runGler("{app}.wasm", {{ gpu: false{canvas} }}); '
            f'for (let i = 0; i < 400 && window.{name}.run("perf").perf.counters.presented === 0; i++) await new Promise((r) => setTimeout(r, 50)); return "ok"; }})()')
        # Functions of the app's own: it gets the module's memory and exports; a name of
        # Gler's is refused, and the failed start leaves nothing (the next one is sound).
        clash = evaluate('runGler("counter.wasm", { gpu: false, imports: () => ({ gler: {} }) }).then(() => "started", (e) => String(e))')
        if "is Gler's" not in str(clash):
            return f'imports that replace Gler\'s own: {clash}'
        more = ', imports: (app) => { window.__app = app; return { mine: { f: () => 1 } }; }'
        if start('a', 'counter', more) != 'ok' or evaluate('__app.memory instanceof WebAssembly.Memory && typeof __app.exports()._start') != 'function':
            return 'an app with imports of its own did not start: ' + str(evaluate('window.__errors'))
        if start('b', 'todo', ', canvas: "second"') != 'ok':
            return 'an app did not start: ' + str(evaluate('window.__errors'))
        sleep = time.sleep

        def sound(how):
            got = evaluate('(() => { const ids = [...document.querySelectorAll("[id]")].map((e) => e.id); '
                           'return { dup: ids.filter((id, i) => ids.indexOf(id) !== i), mirrors: document.querySelectorAll("[data-gler-a11y]").length, '
                           'announcers: document.querySelectorAll("[data-gler-announcer]").length, '
                           'after: [...document.querySelectorAll("canvas")].map((c) => c.nextElementSibling && c.nextElementSibling.hasAttribute("data-gler-a11y")) }; })()')
            return got

        got = sound('both')
        if got['dup'] or got['mirrors'] != 2 or got['announcers'] != 2 or got['after'] != [True, True]:
            return f'two apps in one page: {got}'
        if evaluate('window.gler === window.b') is not True:
            return 'window.gler is not the latest app'
        # Each has its own tree, and commands reach only its own app.
        tree = lambda name: evaluate(f'window.{name}.run("tree").tree') or ''
        if '#inc' not in tree('a') or '#entry' in tree('a') or '#entry' not in tree('b') or '#inc' in tree('b'):
            return 'the apps do not have their own trees'
        evaluate('window.a.run("click #inc")')
        if '#count "1"' not in tree('a'):
            return 'a command on the counter did not reach it'

        def rect(name, key):
            at = re.search(re.escape(key) + r'\b[^\n\[]*\[(\d+),(\d+) (\d+)x(\d+)\]', tree(name))
            return tuple(map(int, at.groups())) if at else None

        # Real presses: the counter's button in the left canvas, then the
        # todo field in the right one (50vw = 512 px of the 1024 px window),
        # whose keys must go to it and not to the counter.
        x, y, w, h = rect('a', '#inc')
        page.click(x + w / 2, y + h / 2)
        sleep(0.3)
        if '#count "2"' not in tree('a'):
            return 'a real press on the counter did not reach it: ' + str(tree('a'))
        x, y, w, h = rect('b', '#entry')
        page.click(512 + x + w / 2, y + h / 2)
        sleep(0.2)
        page.type_keys('Zed')
        sleep(0.3)
        value = re.search(r'#entry "((?:[^"\\]|\\.)*)"', tree('b'))
        if not value or value.group(1) != 'Zed':
            return f'keys typed into the todo field: {value and value.group(1)!r}'
        if '#count "2"' not in tree('a'):
            return 'keys typed into the todo app reached the counter'
        # Destroying the counter leaves the todo app working, with its mirror.
        evaluate('window.a.destroy()')
        sleep(0.3)
        got = sound('after')
        if got['dup'] or got['mirrors'] != 1 or got['announcers'] != 1:
            return f'after destroying one app: {got}'
        threw = evaluate('(() => { try { window.a.run("tree"); return "ran"; } catch (e) { return e.message; } })()')
        if threw != 'gler: no app is running':
            return f'the destroyed app answered: {threw}'
        evaluate('window.b.run("fill #entry Milk")')
        evaluate('window.b.run("key enter")')
        sleep(0.3)
        if 'Milk' not in tree('b'):
            return 'the todo app stopped working after the counter was destroyed: ' + tree('b')[:300]
        x, y, w, h = rect('b', '#entry')
        page.click(512 + x + w / 2, y + h / 2)
        page.type_keys('Q')
        sleep(0.3)
        if '"Q"' not in tree('b'):
            return 'a real press and key on the todo app after the counter was destroyed: ' + tree('b')[:300]
        # The counter's canvas takes an app again; the latest controller is window.gler.
        if start('c', 'counter', '') != 'ok' or evaluate('window.gler === window.c') is not True:
            return 'a new app did not start in the canvas the destroyed one left'
        evaluate('window.c.run("click #inc")')
        if '#count "1"' not in tree('c'):
            return 'the restarted counter did not count from 1'
        evaluate('window.c.destroy()')
        if evaluate('window.gler === window.b') is not True:
            return 'window.gler is not the app still running after the latest was destroyed'
        evaluate('window.b.destroy()')
        sleep(0.3)
        got = sound('end')
        if got['mirrors'] or got['announcers'] or evaluate('window.gler instanceof HTMLElement ? false : "gler" in window'):
            return f'after destroying every app: {got}'
        for key in ('__errors', '__console'):
            found = evaluate(f'window.{key}')
            if found:
                return f'{key[2:]}: {found}'
        return ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_clipboard(chromium, profile, url):
    """Copy and cut events (the browser's Edit menu, Ctrl+C): the selection
    goes into the event's clipboardData, a cut removes it, and the keys that
    make them are not prevented, so the browser fires the events."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        evaluate = page.evaluate
        # Counts navigator.clipboard writes (the event path needs none) and
        # spies on the events after Gler's own handlers.
        evaluate('''(() => {
            window.__writes = 0;
            if (navigator.clipboard) { const w = navigator.clipboard.writeText; navigator.clipboard.writeText = function (t) { window.__writes++; return w.call(this, t); }; }
            window.__events = [];
            for (const type of ["copy", "cut"]) document.addEventListener(type, (e) => window.__events.push({ type, prevented: e.defaultPrevented, text: e.clipboardData && e.clipboardData.getData("text/plain") }));
        })()''')
        x, y, w, h = page.rect('#name')
        page.click(x + w / 2, y + h / 2)
        page.type_keys('Ada')
        time.sleep(0.3)
        if page.value('#name') != 'Ada':
            return f'typing into #name: {page.line("#name")}'
        evaluate('window.gler.run("key primary+a")')
        time.sleep(0.2)
        # Ctrl+C is not taken from the browser...
        ctrl_c = evaluate('document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key: "c", code: "KeyC", ctrlKey: true, bubbles: true, cancelable: true }))')
        ctrl_x = evaluate('document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { key: "x", code: "KeyX", ctrlKey: true, bubbles: true, cancelable: true }))')
        if ctrl_c is not True or ctrl_x is not True:
            return f'Ctrl+C / Ctrl+X were prevented ({ctrl_c}, {ctrl_x}): the browser would fire no copy or cut event'
        if page.value('#name') != 'Ada':
            return f'the keydowns alone changed #name: {page.line("#name")}'
        # ...the events it fires carry the selection.
        for kind in ('copy', 'cut'):
            evaluate('window.__events.length = 0')
            fired = evaluate(f'(() => {{ const dt = new DataTransfer(); const e = new ClipboardEvent("{kind}", {{ clipboardData: dt, bubbles: true, cancelable: true }}); '
                             'document.activeElement.dispatchEvent(e); return {prevented: e.defaultPrevented, text: dt.getData("text/plain")}; })()')
            if fired != {'prevented': True, 'text': 'Ada'}:
                return f'a {kind} event: {fired}, not the field\'s selection, taken from the browser'
            time.sleep(0.2)
            if kind == 'copy' and page.value('#name') != 'Ada':
                return f'a copy changed #name: {page.line("#name")}'
        if page.value('#name') != '':
            return f'a cut did not remove the selection: {page.line("#name")}'
        if evaluate('window.__writes') != 0:
            return 'copy and cut wrote through navigator.clipboard, which needs permission'
        # A real Ctrl+C through the browser's own editing command.
        page.type_keys('Bo')
        evaluate('window.gler.run("key primary+a")')
        evaluate('window.__events.length = 0')
        page.send('Input.dispatchKeyEvent', {'type': 'rawKeyDown', 'modifiers': 2, 'key': 'c', 'code': 'KeyC', 'windowsVirtualKeyCode': 67, 'commands': ['copy']})
        page.send('Input.dispatchKeyEvent', {'type': 'keyUp', 'modifiers': 2, 'key': 'c', 'code': 'KeyC', 'windowsVirtualKeyCode': 67})
        time.sleep(0.3)
        events = evaluate('window.__events')
        if events != [{'type': 'copy', 'prevented': True, 'text': 'Bo'}]:
            return f'a real Ctrl+C: {events}'
        # A pasted image is on Gler's clipboard, for the app's Paste event; the
        # field stays as it is, and text pasted after it takes its place.
        evaluate('''(async () => {
            const c = document.createElement("canvas"); c.width = 5; c.height = 3; c.getContext("2d").fillRect(0, 0, 5, 3);
            const png = await new Promise((done) => c.toBlob(done, "image/png"));
            const dt = new DataTransfer(); dt.items.add(new File([png], "shot.png", { type: "image/png" }));
            document.activeElement.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true }));
        })()''')
        time.sleep(0.4)
        got = evaluate('window.gler.run("clipboard")')
        if got.get('image') != [5, 3] or page.value('#name') != 'Bo':
            return f'a pasted image: {got}, {page.line("#name")}'
        evaluate('(() => { const dt = new DataTransfer(); dt.setData("text/plain", "Cy"); document.activeElement.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true })); })()')
        time.sleep(0.2)
        got = evaluate('window.gler.run("clipboard")')
        if 'image' in got or page.value('#name') != 'Cy':
            return f'text pasted after an image: {got}, {page.line("#name")}'
        # What a browser copies comes with its HTML; a field takes the text, and the next text has none.
        paste = '(() => { const dt = new DataTransfer(); dt.setData("text/plain", "D\u00fc"); %s document.activeElement.dispatchEvent(new ClipboardEvent("paste", { clipboardData: dt, bubbles: true, cancelable: true })); })()'
        for html, setting in (('<b>D\u00fc</b>', 'dt.setData("text/html", "<b>D\u00fc</b>");'), (None, '')):
            evaluate('window.gler.run("key primary+a")')
            evaluate(paste % setting)
            time.sleep(0.2)
            got = evaluate('window.gler.run("clipboard")')
            if got.get('html') != html or got.get('clipboard') != 'D\u00fc' or page.value('#name') != 'D\u00fc':
                return f'text pasted with the HTML {html}: {got}, {page.line("#name")}'
        # What the app puts there with its formatting reaches the browser's clipboard (it is granted here).
        page.send('Browser.grantPermissions', {'permissions': ['clipboardReadWrite', 'clipboardSanitizedWrite']})
        evaluate('window.gler.run("clipboard html <b>D\u00fc</b> D\u00fc")')
        time.sleep(0.3)
        got = evaluate('''(async () => { try {
            const [item] = await navigator.clipboard.read(), text = async (type) => (await item.getType(type)).text();
            return [await text("text/plain"), await text("text/html")];
        } catch (e) { return String(e); } })()''')
        if not isinstance(got, list) or got[0] != 'D\u00fc' or '<b>D\u00fc</b>' not in got[1]:
            return f'text with HTML put on the clipboard: {got}'
        # A browser that refuses the HTML, or knows no ClipboardItem, still gets the text.
        for k, without in enumerate(('navigator.clipboard.write = () => Promise.reject(new Error("no"))', 'delete window.ClipboardItem')):
            evaluate(f'(() => {{ {without}; window.gler.run("clipboard html <b>E{k}</b> E{k}"); }})()')
            time.sleep(0.3)
            got = evaluate('navigator.clipboard.readText().catch(String)')
            if got != f'E{k}':
                return f'text with HTML put on the clipboard after `{without}`: {got}'
        errors = evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_drag(chromium, profile, url):
    """The widgets' meter dragged out of the page: the browser's own drag,
    which carries the picture; a press that does not move starts none."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        page.evaluate('window.gler.run("choose #tabs About")')
        page.evaluate('''(() => { window.__drags = []; document.addEventListener("dragend", () => window.__ended = true);
            document.addEventListener("dragstart", (e) => window.__drags.push({
            prevented: e.defaultPrevented, types: [...e.dataTransfer.types],
            files: [...e.dataTransfer.items].filter((i) => i.kind === "file").map((i) => i.type) })); })()''')
        x, y, w, h = page.rect('#meter')
        x, y = x + w / 2, y + h / 2
        page.click(x, y)
        if page.evaluate('window.__drags.length') != 0:
            return 'a click began a drag'
        page.send('Input.dispatchMouseEvent', {'type': 'mousePressed', 'x': x, 'y': y, 'button': 'left', 'clickCount': 1})
        for k in range(1, 6):
            page.send('Input.dispatchMouseEvent', {'type': 'mouseMoved', 'x': x + 10 * k, 'y': y, 'button': 'left', 'buttons': 1})
        time.sleep(0.3)
        drags = page.evaluate('window.__drags')
        if drags != [{'prevented': False, 'types': ['Files'], 'files': ['image/png']}]:
            return f'the meter\'s drag: {drags}, not a PNG'
        page.send('Input.dispatchMouseEvent', {'type': 'mouseReleased', 'x': x, 'y': y, 'button': 'left', 'clickCount': 1})
        time.sleep(0.2)
        # A press elsewhere selects or clicks as ever.
        page.click(*[v + 5 for v in page.rect('#tabs')[:2]])
        time.sleep(0.2)
        if not page.evaluate('window.__ended') or page.evaluate('window.__drags.length') != 1 or page.evaluate('document.querySelector("canvas").draggable'):
            return 'the drag did not end'
        errors = page.evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_keys(chromium, profile, url):
    """Keys that say what they are but not, or elsewhere, where they are: a
    number pad's without NumLock, and a phone's Enter, which has no `code`.
    Returns what went wrong, "" when nothing did."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready

        def key(name, code):
            for kind in ('rawKeyDown', 'keyUp'):
                page.send('Input.dispatchKeyEvent', {'type': kind, 'key': name, 'code': code})
            time.sleep(0.2)

        page.type_keys('ab')
        key('ArrowLeft', 'Numpad4')
        page.type_keys('c')
        time.sleep(0.2)
        if 'input' not in page.tree() or '"acb"' not in page.tree():
            return f'the number pad\'s arrow did not move the caret: {page.tree()}'
        key('Enter', '')
        if 'text' not in page.tree() or not re.search(r'text .*"acb"', page.tree()):
            return f'Enter without a code did not submit: {page.tree()}'
        return ''
    finally:
        page.close()


def run_hidden(chromium, profile, url):
    """An app's timers go on while another tab is in front (the music example's
    clock, playing). Returns what went wrong, "" when nothing did."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        page.evaluate('window.gler.run("click #play")')
        other = page.browser.send('Target.createTarget', {'url': 'about:blank'})['targetId']
        page.browser.send('Target.activateTarget', {'targetId': other})
        time.sleep(0.5)
        if page.evaluate('document.visibilityState') != 'hidden':
            return 'the page was not hidden'
        before = page.evaluate('window.gler.frames')
        time.sleep(4)
        frames = page.evaluate('window.gler.frames') - before
        return '' if 2 <= frames <= 40 else f'{frames} turns in 4 s while hidden'
    finally:
        page.close()


def run_csp(chromium, profile, url):
    """A page that takes no inline styles (QuietHandler sends the policy): the
    accessibility mirror stays out of sight. Returns what went wrong."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        style = page.evaluate('(() => { const s = getComputedStyle(document.querySelector("[data-gler-a11y]")); return s.position + " " + s.opacity; })()')
        return '' if style == 'fixed 0' else f'the mirror is {style}'
    finally:
        page.close()


def run_audio(chromium, profile, url):
    """The music example's Web Audio: nothing before a gesture, then a
    running context that renders the track (not silence), stopped by a pause
    and started again by a play. No sound hardware is needed."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        evaluate = page.evaluate
        sleep = time.sleep
        audio = lambda: evaluate('window.gler.audio()')

        def until(test, seconds=8):
            for _ in range(int(seconds * 10)):
                got = audio()
                if got and test(got):
                    return got
                sleep(0.1)
            return audio()

        # Playing by a command is not a user gesture: no context yet.
        evaluate('window.gler.run("click #play")')
        sleep(0.5)
        if audio() is not None:
            return f'an audio context before any gesture: {audio()}'
        # A real press on the page is one: the context starts and renders.
        page.click(5, 5)
        got = until(lambda a: a['state'] == 'running' and a['callbacks'] > 2)
        if not got or got['state'] != 'running' or got['callbacks'] <= 2:
            return f'no running audio graph after a press: {got}'
        if got['rate'] != 48000:
            return f'the context runs at {got["rate"]} Hz, not the track\'s 48000'
        got = until(lambda a: a['audible'] > 1000)
        if got['audible'] <= 1000 or got['audible'] >= got['frames']:
            return f'the rendered track is silent or never quiet: {got}'
        # A pause fades out, then the context stops: no more callbacks.
        evaluate('window.gler.run("click #play")')
        got = until(lambda a: a['state'] == 'suspended')
        if got['state'] != 'suspended':
            return f'the context did not stop after a pause: {got}'
        sleep(0.3)
        stopped = audio()['callbacks']
        sleep(0.5)
        if audio()['callbacks'] != stopped:
            return 'callbacks went on in a suspended context'
        evaluate('window.gler.run("click #play")')
        got = until(lambda a: a['state'] == 'running' and a['callbacks'] > stopped + 2)
        if got['state'] != 'running' or got['callbacks'] <= stopped + 2:
            return f'the context did not run again after a play: {got}'
        errors = evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_host(chromium, profile, url):
    """The todo app in a page with its own input (HOST_PAGE): returns what
    went wrong, "" when nothing did."""
    page = Page(chromium, profile, url)
    try:
        evaluate, click = page.evaluate, page.click
        ready = page.ready()
        if ready != 'ready':
            return ready
        if evaluate('document.activeElement && document.activeElement.tagName') != 'TEXTAREA':
            return 'at load, the focused #entry does not have the IME textarea focused'
        # The host's input takes focus; Gler lays out again (its canvas
        # resized), which moves the textarea: it must not take the focus.
        evaluate('document.getElementById("host").focus()')
        evaluate('document.getElementById("gler").style.setProperty("width", "560px", "important")')
        time.sleep(0.5)
        if evaluate('document.activeElement && document.activeElement.id') != 'host':
            return f'a relayout took the focus from the host input (to {evaluate("document.activeElement && document.activeElement.tagName")})'
        page.insert_text('h')
        time.sleep(0.2)
        if evaluate('document.getElementById("host").value') != 'h':
            return 'typing did not reach the focused host input'
        # Blank page, then back on the field at its unchanged caret.
        click(800, 100)
        time.sleep(0.2)
        if not evaluate('document.activeElement === document.body'):
            return 'a press on blank page left the focus on ' + str(evaluate('document.activeElement && document.activeElement.tagName'))
        at = page.rect('#entry')
        if not at:
            return 'no #entry in the tree'
        x, y, w, h = at
        click(x + w - 4, y + h / 2)
        time.sleep(0.2)
        page.insert_text('z')
        time.sleep(0.3)
        if page.value('#entry') != 'z':
            return f'typing after a press back on the field did not reach it: {page.line("#entry")}'
        # The browser's keys stay the browser's (not default-prevented),
        # editing keys in the field are Gler's.
        key = lambda k, code, alt='false': evaluate(f'document.activeElement.dispatchEvent(new KeyboardEvent("keydown", {{ key: "{k}", code: "{code}", altKey: {alt}, bubbles: true, cancelable: true }}))')
        for k, code, alt in (('F5', 'F5', 'false'), ('ArrowLeft', 'ArrowLeft', 'true'), ('ArrowRight', 'ArrowRight', 'true')):
            if key(k, code, alt) is not True:
                return f'{k}{" with Alt" if alt == "true" else ""} was taken from the browser'
        if key('ArrowLeft', 'ArrowLeft') is not False:
            return 'ArrowLeft in the field was left to the browser'
        # The open dropdown's combo box controls a list box; the option the
        # keyboard is on is its active descendant; Escape takes both away.
        popup = '(() => { const c = document.querySelector("[data-gler-a11y] [role=combobox]"); if (!c) return {error: "no combobox"}; ' \
                'const box = c.getAttribute("aria-controls") && document.getElementById(c.getAttribute("aria-controls")); ' \
                'const act = c.getAttribute("aria-activedescendant"); const opt = act && document.getElementById(act); ' \
                'return {box: box ? box.getAttribute("role") : null, act, opt: opt ? opt.getAttribute("role") : null, selected: opt ? opt.getAttribute("aria-selected") : null}; })()'
        evaluate('window.gler.run("click #filter")')
        time.sleep(0.2)
        first = evaluate(popup) or {}
        if first.get('box') != 'listbox' or first.get('opt') != 'option' or first.get('selected') != 'true':
            return f'the open dropdown in the mirror: {first}'
        evaluate('window.gler.run("key down")')
        time.sleep(0.2)
        second = evaluate(popup) or {}
        if second.get('act') == first.get('act') or second.get('selected') != 'true':
            return f'Down did not move the active option: {first} then {second}'
        evaluate('window.gler.run("key escape")')
        time.sleep(0.2)
        closed = evaluate(popup) or {}
        if closed.get('box') is not None or closed.get('act') is not None:
            return f'after Escape the combo box still points at its popup: {closed}'
        # Leaving the page asks the app first; one that does not refuse lets
        # the page go, and is not over when the page stays after all.
        if evaluate('window.dispatchEvent(new Event("beforeunload", { cancelable: true }))') is not True:
            return 'beforeunload was stopped by an app that does not refuse to close'
        if not page.tree():
            return 'the app was over after beforeunload'
        # `quit` on an idle page ends the app without anything else waking
        # it; no command runs after; the page's paste and the canvas's
        # resizing reach no module.
        evaluate('window.gler.run("quit")')
        time.sleep(0.5)
        after = evaluate('(() => { try { window.gler.run("tree"); return "ran"; } catch (e) { return String(e.message); } })()')
        if after != 'gler: no app is running':
            return f'after quit, a command got: {after}'
        evaluate('document.getElementById("host").blur(); document.body.dispatchEvent(new ClipboardEvent("paste", { clipboardData: new DataTransfer(), bubbles: true }))')
        evaluate('document.getElementById("gler").style.setProperty("width", "500px", "important")')
        time.sleep(0.3)
        errors = evaluate('window.__errors')
        if errors:
            return f'errors after quit: {errors}'
        return ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run_dialog(chromium, profile, url):
    """The widgets app's name field and the field of its Save dialog, with
    real keys, inserted text and IME compositions: what is typed must reach
    the field that has the focus, as the dialog opens over a focused field
    (whose part of the page goes inert under the IME textarea), when its
    field is pressed or tabbed to, and after it closes. Returns what went
    wrong, "" when nothing did."""
    page = Page(chromium, profile, url)
    try:
        ready = page.ready()
        if ready != 'ready':
            return ready
        settle = lambda: time.sleep(0.3)

        def press_on(key):
            x, y, w, h = page.rect(key)
            page.click(x + w / 2, y + h / 2)
            settle()

        def expect(key, want, how):
            got = page.value(key)
            return '' if got == want else f'{how}: {key} shows {got!r}, not {want!r} (DOM focus: {page.focused()})'

        def expect_focus(want, how):
            got = page.focused()
            return '' if got == want else f'{how}: DOM focus on {got}, not {want}'

        def opened(how):
            return '' if ' open' in page.line('dialog #save') else f'{how}: the Save dialog did not open'

        # The name field by a real press, then typed into key by key.
        press_on('#name')
        problem = expect_focus('TEXTAREA Name', 'a press on #name')
        page.type_keys('Ada')
        settle()
        problem = problem or expect('#name', 'Ada', 'keys typed into #name')
        if problem:
            return problem
        # What is composed takes the place of what was selected, from its first
        # letter on.
        page.evaluate('window.gler.run("select #name 1 3")')
        settle()
        page.compose('n')
        settle()
        page.compose('ni')
        settle()
        page.insert_text('你')
        settle()
        problem = expect('#name', 'A你', 'composed over a selection in #name')
        # So does a correction of the word before the caret, as a phone's keyboard
        # makes it: a composition over text that is there.
        page.evaluate('window.gler.run("fill #name \\"to teh\\"")')
        settle()
        page.send('Input.imeSetComposition', {'text': 'the', 'selectionStart': 3, 'selectionEnd': 3, 'replacementStart': 3, 'replacementEnd': 6})
        settle()
        page.insert_text('the')
        settle()
        problem = problem or expect('#name', 'to the', 'the word before the caret corrected in #name')
        if problem:
            return problem
        page.evaluate('window.gler.run("fill #name Ada")')
        settle()
        # The dialog opens while the name field has the focus (a command:
        # the press, the release and the app's open_dialog in one turn, so
        # the textarea is beside #name as its part of the page goes inert):
        # keys, inserted text and a composition go to the dialog's field.
        page.evaluate('window.gler.run("click #save-as")')
        settle()
        problem = opened('the dialog opened over the focused #name') or expect_focus('TEXTAREA Preset name', 'the dialog opened over the focused #name')
        page.type_keys('Ev')
        page.insert_text('e')
        page.compose('に')
        page.compose('にほ')
        page.insert_text('日本')
        settle()
        problem = problem or expect('#preset', 'Eve日本', 'typed into the dialog opened over #name') or expect('#name', 'Ada', 'typed into the dialog opened over #name')
        if problem:
            return problem
        # Escape closes it; focus goes back to the button that opened it,
        # where letters type nothing.
        page.press('Escape')
        settle()
        if ' open' in page.line('dialog #save'):
            return 'Escape did not close the dialog'
        problem = expect_focus('DIV', 'after Escape')
        page.type_keys('q')
        settle()
        problem = problem or expect('#name', 'Ada', 'keys on the button after the dialog closed')
        if problem:
            return problem
        # A real press on the button opens it again (the field empty); a
        # press on its field, then Tab around the dialog back to it.
        press_on('#save-as')
        problem = opened('a press on #save-as') or expect_focus('TEXTAREA Preset name', 'a press on #save-as')
        page.type_keys('Night')
        settle()
        problem = problem or expect('#preset', 'Night', 'keys after a press on #save-as')
        if problem:
            return problem
        press_on('#save-cancel')
        if ' open' in page.line('dialog #save'):
            return 'a press on Cancel did not close the dialog'
        press_on('#save-as')
        press_on('#preset')
        page.type_keys('Day')
        settle()
        problem = expect_focus('TEXTAREA Preset name', 'a press on #preset') or expect('#preset', 'Day', 'keys after a press on #preset')
        if problem:
            return problem
        # Tabbing into a field selects its value: what is typed replaces it.
        for _ in range(3):  # Cancel, Save, back to the field
            page.press('Tab')
        settle()
        problem = expect_focus('TEXTAREA Preset name', 'Tab around the dialog')
        page.insert_text('Dusk')
        settle()
        problem = problem or expect('#preset', 'Dusk', 'text after Tab around the dialog')
        if problem:
            return problem
        page.press('Escape')
        settle()
        # A composition in the name field as the dialog opens: the inert
        # page ends it, its text stays where it was composed and none of it
        # reaches the dialog, and the textarea, focus taken away with it, gets
        # it back in the dialog's field, where keys then type.
        press_on('#name')
        page.compose('あ')
        settle()
        page.evaluate('window.gler.run("click #save-as")')
        settle()
        problem = opened('the dialog opened during a composition') or expect_focus('TEXTAREA Preset name', 'the dialog opened during a composition')
        page.type_keys('ok')
        settle()
        problem = problem or expect('#preset', 'ok', 'a composition in #name as the dialog opened') or \
            expect('#name', 'Adaあ', 'a composition in #name as the dialog opened')
        if problem:
            return problem
        # Enter saves and closes it; a press on the name field types there.
        page.press('Enter')
        settle()
        saved = page.value('#saved')
        if saved != 'Saved as “ok”':
            return f'Enter in #preset: #saved shows {saved!r}'
        press_on('#name')
        page.type_keys('z')
        settle()
        problem = expect_focus('TEXTAREA Name', 'a press on #name after the dialog') or expect('#name', 'Adaあz', 'keys after the dialog closed')
        if problem:
            return problem
        # The actions menu by a real press: the mirror has a menu of menu
        # items (Size opens a submenu); a real ArrowDown puts DOM focus on an
        # item; Escape closes it.
        press_on('#more')
        menu = page.evaluate('(() => { const m = document.querySelector("[data-gler-a11y] [role=menu]"); if (!m) return null; '
                             'const items = [...m.querySelectorAll("[role=menuitem]")]; '
                             'return {items: items.length, submenus: items.filter(e => e.getAttribute("aria-haspopup") === "menu").length}; })()')
        if not menu or menu.get('items') != 4 or menu.get('submenus') != 1:
            return f'the open menu in the mirror: {menu}'
        page.press('ArrowDown')
        settle()
        role = page.evaluate('document.activeElement && document.activeElement.getAttribute("role")')
        if role != 'menuitem':
            return f'ArrowDown in the menu: DOM focus on role {role!r}, not a menuitem'
        page.press('Escape')
        settle()
        if ' open' in page.line('menu #actions'):
            return 'Escape did not close the menu'
        errors = page.evaluate('window.__errors')
        return f'page errors: {errors}' if errors else ''
    except TimeoutError:
        return 'TIMEOUT (the browser stopped answering)'
    finally:
        page.close()


def run(chromium, profile, url, press, pinch=None):
    """Opens `url` in headless Chromium, driven over the DevTools protocol on
    a pipe (real time: idle frames are counted over real seconds), and
    returns the probe's lines. With `press` (a node's id) the mouse then
    clicks it and a finger taps it, real DOM pointer events, and a last line
    `POINTER` has the `tree` reply after; `pinch`: two fingers pinch it, and the
    wheel turns on it with Ctrl held."""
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
        tree = evaluate('window.gler ? window.gler.run("tree").tree : ""') or ''
        at = re.search(re.escape(press or pinch) + r'\b[^\n\[]*\[(\d+),(\d+) (\d+)x(\d+)\]', tree) if press or pinch else None
        if at and pinch:
            x, y, w, h = map(int, at.groups())
            x, y = x + w / 2, y + h / 2
            for kind, apart in (('touchStart', 0), ('touchStart', 100), ('touchMove', 80), ('touchMove', 50)):
                points = [{'x': x - apart, 'y': y, 'id': 1}, {'x': x + apart, 'y': y, 'id': 2}][:2 if apart else 1]
                if not apart:
                    points[0]['x'] = x - 100
                browser.send('Input.dispatchTouchEvent', {'type': kind, 'touchPoints': points}, session)
            browser.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []}, session)
            browser.send('Input.dispatchMouseEvent', {'type': 'mouseWheel', 'x': x, 'y': y, 'deltaX': 0, 'deltaY': -120, 'modifiers': 2}, session)
            time.sleep(0.3)
            lines.append('POINTER ' + json.dumps(evaluate('window.gler.run("tree")')))
        elif at:
            x, y, w, h = map(int, at.groups())
            x, y = x + w / 2, y + h / 2
            for kind in ('mouseMoved', 'mousePressed', 'mouseReleased'):
                browser.send('Input.dispatchMouseEvent', {'type': kind, 'x': x, 'y': y, 'button': 'left', 'clickCount': 1}, session)
            browser.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': [{'x': x, 'y': y}]}, session)
            browser.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []}, session)
            time.sleep(0.3)
            lines.append('POINTER ' + json.dumps(evaluate('window.gler.run("tree")')))
        return lines
    except TimeoutError:
        return ['TIMEOUT (the browser stopped answering)']
    finally:
        browser.close()


class Page:
    """A page loaded in headless Chromium (on the CPU: no WebGPU flags),
    driven with real input over the DevTools protocol."""

    KEYS = {'Tab': 9, 'Enter': 13, 'Escape': 27, 'ArrowDown': 40}

    def __init__(self, chromium, profile, url, gpu=False):
        env = {k: v for k, v in os.environ.items() if k != 'LD_LIBRARY_PATH'}
        args = [chromium, '--headless=new', '--no-sandbox', '--use-angle=swiftshader', f'--user-data-dir={profile}', '--window-size=1024,768']
        if gpu:  # SwiftShader's WebGPU, as run() has it
            args += ['--enable-unsafe-webgpu', '--enable-unsafe-swiftshader', '--enable-features=Vulkan', '--use-vulkan=swiftshader', '--use-webgpu-adapter=swiftshader']
        self.browser = Devtools(args, env)
        target = self.browser.send('Target.createTarget', {'url': url})['targetId']
        self.session = self.browser.send('Target.attachToTarget', {'targetId': target, 'flatten': True})['sessionId']

    def send(self, method, params):
        return self.browser.send(method, params, self.session)

    def evaluate(self, expression):
        return self.send('Runtime.evaluate', {'expression': expression, 'awaitPromise': True, 'returnByValue': True}).get('result', {}).get('value')

    def ready(self):
        """window.__ready (READY): "ready", or what went wrong."""
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            ready = self.evaluate('window.__ready')
            if isinstance(ready, str):
                return ready
            time.sleep(0.1)
        return 'the page never got ready'

    def click(self, x, y):
        for kind in ('mouseMoved', 'mousePressed', 'mouseReleased'):
            self.send('Input.dispatchMouseEvent', {'type': kind, 'x': x, 'y': y, 'button': 'left', 'clickCount': 1})

    def press(self, key):
        """A key that types nothing (KEYS), down and up."""
        code = self.KEYS[key]
        down = {'type': 'rawKeyDown', 'key': key, 'code': key, 'windowsVirtualKeyCode': code}
        if key == 'Enter':
            down = {**down, 'type': 'keyDown', 'text': '\r'}
        self.send('Input.dispatchKeyEvent', down)
        self.send('Input.dispatchKeyEvent', {'type': 'keyUp', 'key': key, 'code': key, 'windowsVirtualKeyCode': code})

    def type_keys(self, text):
        """Letters typed one key at a time, as a keyboard does."""
        for c in text:
            code = 'Key' + c.upper()
            self.send('Input.dispatchKeyEvent', {'type': 'keyDown', 'key': c, 'code': code, 'text': c, 'windowsVirtualKeyCode': ord(c.upper())})
            self.send('Input.dispatchKeyEvent', {'type': 'keyUp', 'key': c, 'code': code, 'windowsVirtualKeyCode': ord(c.upper())})

    def insert_text(self, text):
        """Text as an emoji picker or a committed composition gives it."""
        self.send('Input.insertText', {'text': text})

    def compose(self, text):
        """An IME composition showing `text`, its cursor at the end."""
        self.send('Input.imeSetComposition', {'text': text, 'selectionStart': len(text), 'selectionEnd': len(text)})

    def tree(self):
        return self.evaluate('window.gler.run("tree").tree') or ''

    def line(self, key):
        """Node `key`'s line in `tree`."""
        return next((l.strip() for l in self.tree().splitlines() if re.search(re.escape(key) + r'(?= )', l)), '')

    def rect(self, key):
        """Node `key`'s box: x, y, width, height."""
        at = re.search(r'\[(\d+),(\d+) (\d+)x(\d+)\]', self.line(key))
        return tuple(map(int, at.groups())) if at else None

    def value(self, key):
        """The text `tree` shows for node `key` ("" for none)."""
        at = re.search(re.escape(key) + r' (?:"((?:[^"\\]|\\.)*)")?', self.line(key))
        return json.loads(f'"{at.group(1)}"') if at and at.group(1) else ''

    def focused(self):
        """What has DOM focus: the tag, and for the IME textarea the label
        it speaks for the focused field."""
        return self.evaluate('(() => { const a = document.activeElement; return a ? a.tagName + (a.tagName === "TEXTAREA" ? " " + a.getAttribute("aria-label") : "") : null; })()')

    def close(self):
        self.browser.close()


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
    if stats['idle_frames'] > (2 * stats['idle_s'] + 1 if app in BLINKING else 0):
        return f'{stats["idle_frames"]} frames in {stats["idle_s"]:.1f} idle s', stats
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
    if app in PINCH and not (pointer and '#zoom "60%"' in (pointer[0] or {}).get('tree', '')):
        return 'a pinch and the wheel with Ctrl did not zoom to 60%', stats
    if app in PRESS and not (pointer and '#count "4"' in (pointer[0] or {}).get('tree', '')):
        return 'a mouse click and a tap on #inc did not make #count "4"', stats
    return '', stats


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def end_headers(self):
        if self.path.startswith('/probe-csp.html'):
            self.send_header('Content-Security-Policy', "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'self'")
        super().end_headers()


if __name__ == '__main__':
    main()
