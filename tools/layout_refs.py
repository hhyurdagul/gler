#!/usr/bin/env python3
"""Lays out the cases of tests/data/layout/cases.txt in headless Chromium and
writes the boxes it gives into the file, for tests/layout_cases_test.odin to
compare Gler's with. Run it in the ci shell (it has Chromium) after adding a
case or changing one; the diff shows whether Chromium's answers moved:

	nix develop .#ci -c tools/layout_refs.py

A case is lines without a blank one between them (`//` starts a comment):

	CSS                                        (one line)
	| b.box(a"Text" c@row(m@image"60x40"))     (the nodes: id .classes @kind "text" (children))
	! class a on                               (steps: class ID CLASSES, clock MS, scroll ID X Y)
	= b 0 0 780 20, a 0 0 24.1 20              (Chromium's boxes: written here)

Kinds are Gler's; a node with a text is a `text`, any other a `col`; `¶` in a text
is a line break. The
window is 780 x 600. Gler's initial values stand in a sheet before the case's.
"""
import base64, html, json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CASES = os.path.join(ROOT, 'tests/data/layout/cases.txt')

BASE = '''@layer ua {
:root { white-space: pre-wrap; color: #1b1d22; font-family: Inter; font-size: 14px; width: 100%; height: 100% }
*, *::before, *::after { box-sizing: border-box; display: flex; flex-direction: column; border: 0 none; margin: 0; padding: 0; scrollbar-width: none }
row { flex-direction: row } text, para, canvas { display: block } span, :is(text, para)::before, :is(text, para)::after { display: inline }
}'''

PAGE = '''<!doctype html><meta charset=utf-8><body><pre id=out></pre><script>
const FONTS = %s, BASE = %s, CASES = %s;
const frame = document.createElement("iframe");
frame.style.cssText = "border:0;width:780px;height:600px";
document.body.append(frame);
const doc = frame.contentDocument, win = frame.contentWindow;
doc.open(); doc.write("<!doctype html><html></html>"); doc.close();
for (const p of ["margin", "min-width", "min-height", "order"]) doc.documentElement.style.setProperty(p, "0", "important");
for (const p of ["width", "height"]) doc.documentElement.style.setProperty(p, "100%%", "important");
for (const [weight, data] of FONTS) doc.fonts.add(new win.FontFace("Inter", Uint8Array.from(atob(data), (c) => c.charCodeAt(0)), { weight }));
function make(n) {
	let e;
	if (n.kind === "image") {
		e = doc.createElement("canvas");
		[e.width, e.height] = n.text.split("x").map(Number);
	} else {
		e = doc.createElementNS("gler", n.kind);
		if (n.text) e.append(n.text);
	}
	e.setAttribute("id", n.id);
	if (n.classes) e.setAttribute("class", n.classes);
	for (const c of n.children) e.append(make(c));
	return e;
}
const ids = (nodes) => nodes.flatMap((n) => [n.id, ...ids(n.children)]);
document.getElementById("out").textContent = "@@" + JSON.stringify(CASES.map((c) => {
	const sheets = [BASE, c.css].map((css) => { const s = new win.CSSStyleSheet(); s.replaceSync(css); return s; });
	doc.adoptedStyleSheets = sheets;
	doc.documentElement.replaceChildren(...c.tree.map(make));
	// The clock stands still but for the steps: every animation is paused at the ms it has run.
	const ran = new Map();
	const settle = () => {
		doc.documentElement.getBoundingClientRect();
		for (const a of doc.getAnimations()) if (!ran.has(a)) { a.pause(); a.currentTime = 0; ran.set(a, 0); }
	};
	settle();
	for (const step of c.steps) {
		const [what, id, ...rest] = step.split(" ");
		if (what === "clock") {
			for (const a of doc.getAnimations()) {
				ran.set(a, ran.get(a) + Number(id));
				if (ran.get(a) >= a.effect.getComputedTiming().endTime) a.finish(); else a.currentTime = ran.get(a);
			}
		} else if (what === "class") doc.getElementById(id).setAttribute("class", rest.join(" "));
		else if (what === "scroll") doc.getElementById(id).scrollTo(Number(rest[0]), Number(rest[1]));
		settle();
	}
	return ids(c.tree).map((id) => { const r = doc.getElementById(id).getBoundingClientRect(); return [id, r.x, r.y, r.width, r.height]; });
})) + "@@";
</script>'''

TOKEN = re.compile(r'\s*(?:([\w-]+)((?:\.[\w-]+)*)(?:@(\w+))?(?:"([^"]*)")?\s*(\()?|(\)))')

def parse(tree):
    stack = [[]]
    pos = 0
    while pos < len(tree.rstrip()):
        m = TOKEN.match(tree, pos)
        if not m: sys.exit('bad tree: ' + tree)
        pos = m.end()
        if m[6]:
            stack.pop()
            continue
        node = {'id': m[1], 'classes': ' '.join(m[2].split('.')[1:]), 'kind': m[3] or ('text' if m[4] is not None else 'col'), 'text': (m[4] or '').replace('¶', '\n'), 'children': []}
        stack[-1].append(node)
        if m[5]: stack.append(node['children'])
    return stack[0]

def chromium(cases):
    fonts = [[w, base64.b64encode(open(f'{ROOT}/assets/fonts/Inter-{n}.ttf', 'rb').read()).decode()] for w, n in (('400', 'Regular'), ('600', 'SemiBold'), ('700', 'Bold'))]
    with tempfile.TemporaryDirectory() as work:
        page = f'{work}/page.html'
        open(page, 'w').write(PAGE % (json.dumps(fonts), json.dumps(BASE), json.dumps(cases).replace('</', '<\\/')))
        env = {k: v for k, v in os.environ.items() if k != 'LD_LIBRARY_PATH'}
        out = subprocess.run([os.environ.get('CHROMIUM', 'chromium'), '--headless=new', '--disable-gpu', '--force-device-scale-factor=1',
            '--window-size=1000,800', f'--user-data-dir={work}/profile', '--dump-dom', 'file://' + page], capture_output=True, text=True, env=env)
    found = re.search(r'@@(.*)@@</pre>', out.stdout, re.S)
    if not found: sys.exit('Chromium gave no boxes:\n' + out.stderr[-2000:])
    return json.loads(html.unescape(found[1]))

def number(x):
    return f'{x:.2f}'.rstrip('0').rstrip('.').replace('-0', '0') if abs(x) < 0.005 else f'{x:.2f}'.rstrip('0').rstrip('.')

def main():
    blocks = open(CASES).read().strip('\n').split('\n\n')
    cases, at = [], []
    for k, block in enumerate(blocks):
        lines = [l for l in block.split('\n') if not l.startswith('//') and not l.startswith('=')]
        if not lines: continue
        cases.append({'css': lines[0], 'tree': parse(lines[1][1:]), 'steps': [l[2:] for l in lines[2:]]})
        at.append(k)
    for k, boxes in zip(at, chromium(cases)):
        kept = [l for l in blocks[k].split('\n') if not l.startswith('=')]
        blocks[k] = '\n'.join(kept + ['= ' + ', '.join(' '.join([b[0]] + [number(x) for x in b[1:]]) for b in boxes)])
    open(CASES, 'w').write('\n\n'.join(blocks) + '\n')
    print(len(cases), 'cases')

main()
