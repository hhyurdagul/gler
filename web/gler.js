// Loads a Gler app built for js_wasm32 onto its <canvas> (id "gler", or the
// app's Config.canvas: the app names it when it opens its window) and adds
// window.gler.run(command): runs a command (click #inc, tree, screenshot
// shot, ...) like the desktop control socket and returns its JSON reply as an
// object. Needs odin.js and wgpu.js (copied next to it by `make web`).
//
// `wasm` is the module's URL, or the Response promise of a fetch the page
// already started (index.html starts it before these scripts load). The app
// draws with WebGPU where the browser has an adapter, else (or with
// `options.gpu` false) on the CPU (web.odin, Window_Backend). Frames run only
// when something changed (`wake`): an idle page does nothing.
//
// `options.canvas` (an element or an id) is the canvas to draw on instead of the
// one the app names (several apps can run in one page, each in its canvas: the
// ids of what each adds to the page do not clash, and destroying one leaves
// the others running). `window.gler` is the latest controller still running.
//
// `options.imports` brings the app's own JavaScript: a function that gets
// `{ memory, exports }` (the module's memory; `exports()`, its procedures, once it
// has started) and returns modules, `{ mine: { my_proc: (x) => ... } }`, for the
// app's `foreign import mine "mine"`.
//
// Resolves, once the app has started, to its controller (also
// `window.gler`): `{ run(command), destroy(), frames, gpu(lose), audio() }`.
// `destroy()` ends the app (its `on_quit` runs, the window closes, the WebGPU
// device is destroyed and the canvas's context unconfigured) and takes
// everything this script added to the page away: the frame loop, every
// listener, the observers, the IME textarea, the accessibility mirror and its
// style, the audio graph. Nothing of the module stays referenced from the
// page. The canvas is replaced by a copy of itself (same id and attributes: a
// canvas keeps the context it was first given, WebGPU or 2D, for good), so
// `runGler` can start an app again on it.
async function runGler(wasm, options = {}) {
	// Every listener on the page's objects (the window, the document, the
	// canvas, the media queries) is added with this signal: destroy removes
	// them all at once.
	const abort = new AbortController();
	const signal = abort.signal;
	let destroyed = false;
	let controller = null; // what the page gets (window.gler)
	// Apps may run side by side in one page, each in its own canvas
	// (`options.canvas`): everything of this one that has an id (its mirror,
	// the options in it, its announcer) gets one made from `scope`, which no
	// other app's has, and its style sheet names only those. `runGler.live`
	// has the controllers of the apps running.
	runGler.started = (runGler.started ?? 0) + 1;
	runGler.live ??= [];
	const scope = `gler-a11y-${runGler.started}`;
	const first = runGler.live.length === 0; // see `engaged`
	// The module downloads (and compiles, as it arrives) while the browser
	// looks for a WebGPU adapter, which can take a while (a GPU process to
	// start; SwiftShader's takes 300 ms), and while the app starts: the module
	// is told what was found (gler_webgpu) when it is.
	const response = typeof wasm === "string" ? fetch(wasm) : wasm;
	const adapter = options.gpu === false || !navigator.gpu ? Promise.resolve(null) : navigator.gpu.requestAdapter().catch(() => null);
	const memory = new WebAssembly.Memory({ initial: 256, maximum: 16384 }); // 16 MiB, grows to 1 GiB
	const mem = new odin.WasmMemoryInterface();
	mem.setMemory(memory);
	const wgpu = new odin.WebGPUInterface(mem);
	const encoder = new TextEncoder();
	const decoder = new TextDecoder();
	// matchMedia lists for gler_media_prefs, made once. Gler reads them when
	// its window opens and when one changes (gler_media_changed), not per
	// frame.
	const queries = [
		"(prefers-color-scheme: dark)", "(prefers-reduced-motion: reduce)",
		"(prefers-reduced-transparency: reduce)", "(prefers-contrast: more)",
		"(prefers-contrast: less)", "(forced-colors: active)", "(hover: none)",
		"(pointer: coarse)", "(pointer: none)",
	].map((q) => window.matchMedia(q));
	for (const q of queries) {
		q.addEventListener("change", () => {
			if (!exports) return;
			flush();
			exports.gler_media_changed();
		}, { signal });
	}
	// The IME textarea: transparent, at the focused field's caret, focused
	// while a field is (gler_ime). Typing, compositions, dead keys and emoji
	// pickers reach it; its text goes to the field (gler_text, gler_preedit,
	// gler_compose_start and gler_commit).
	// While a field is focused it also speaks for it to screen readers: the
	// field's role, name, text and selection (see speak). A password field
	// has an <input type=password> instead (`secret`: the browser turns the
	// IME and suggestions off and tells screen readers what it is), which
	// holds its mask; a read-only field's textarea is read-only (gler_ime).
	const area = document.createElement("textarea");
	const secret = document.createElement("input");
	secret.type = "password";
	for (const el of [area, secret]) {
		el.setAttribute("autocomplete", "off");
		el.setAttribute("autocapitalize", "off");
		el.setAttribute("spellcheck", "false");
		el.setAttribute("aria-hidden", "true");
		Object.assign(el.style, {
			position: "fixed", opacity: "0", padding: "0", border: "0", margin: "0", outline: "none",
			resize: "none", overflow: "hidden", whiteSpace: "pre", caretColor: "transparent",
			width: "1px", height: "1px", left: "0px", top: "0px", pointerEvents: "none",
		});
	}
	let ime = area; // the one in use, where the other would be
	// Text_Input values (edit.odin), as gler_ime gets them.
	const IME_OFF = 0, IME_PASSWORD = 2, IME_READ_ONLY = 3;
	function useIme(mode) {
		area.readOnly = mode === IME_READ_ONLY;
		const want = mode === IME_PASSWORD ? secret : area;
		if (want === ime) return;
		const had = document.activeElement === ime;
		if (ime.parentNode) ime.replaceWith(want);
		ime.value = "";
		ime = want;
		if (had) ime.focus({ preventScroll: true });
	}

	// The mirror DOM (a11y_web.odin): one element per node of Gler's
	// accessibility tree, nested as the tree is and each at its node's bounds,
	// for screen readers. The container lies over the canvas, scaled from
	// Gler's px to the canvas's CSS box (they match unless the page's CSS
	// transforms the canvas); its transform makes it the containing block of
	// the fixed elements inside, so each takes its bounds as they are, nested
	// or not. All of it is transparent and lets the mouse through to the
	// canvas, but nothing is display: none or visibility: hidden, which would
	// take it out of the page's accessibility tree. The IME textarea lives in
	// it, so its position is in Gler's px too.
	let canvas = null; // the app's canvas (gler_canvas)
	let exports = null; // the module's exports, once it has loaded
	const mirror = document.createElement("div");
	mirror.id = scope;
	mirror.dataset.glerA11y = "";
	// (Not a <style>: a page whose Content-Security-Policy takes none would show
	// all of the mirror as text.)
	const sheet = new CSSStyleSheet();
	sheet.replaceSync(`#${scope} { position: fixed; transform-origin: 0 0; opacity: 0; pointer-events: none; }\n`
		+ `#${scope} * { position: fixed; margin: 0; padding: 0; border: 0; box-sizing: border-box; appearance: none; overflow: visible; white-space: pre; font-size: 12px; }`);
	document.adoptedStyleSheets.push(sheet);
	mirror.appendChild(ime);
	// ARIA roles by Gler's Role (a11y.odin, same order, from Window).
	const ROLES = [
		"application", "group", "none", "button", "textbox", "textbox", "checkbox", "switch", "radiogroup", "radio",
		"combobox", "option", "tablist", "tab", "tabpanel", "dialog", "list", "listitem", "img", "slider", "tooltip", "link",
		"listbox", "menu", "menuitem", "separator", "textbox",
		"heading", "navigation", "main", "banner", "contentinfo", "complementary", "region", "search", "form", "alert", "status",
		"progressbar", "tree", "treeitem", "table", "row", "cell", "columnheader", "toolbar", "spinbutton", "blockquote", "separator",
	];
	const WINDOW = 0, TEXT_FIELD = 4, TEXT_AREA = 5, CHECK_BOX = 6, SWITCH = 7, RADIO = 9, COMBO_BOX = 10,
		OPTION = 11, TAB = 13, SLIDER = 19, LIST_BOX = 22, MENU_ITEM = 24, PASSWORD = 26, HEADING = 27,
		PROGRESS_BAR = 38, TREE_ITEM = 40, TABLE_ROW = 42, SPIN_BUTTON = 46, SPLITTER = 48;
	const isField = (e) => e.role === TEXT_FIELD || e.role === TEXT_AREA || e.role === PASSWORD || (e.role === SPIN_BUTTON && !!(e.states & EDITABLE));
	// A11y_States bits and A11y_Action values.
	const FOCUSABLE = 1, FOCUSED = 2, DISABLED = 4, CHECKED = 8, SELECTED = 16, EXPANDABLE = 32, EXPANDED = 64, MODAL = 128,
		EDITABLE = 256, INERT = 1024, READ_ONLY = 2048, INVALID = 4096, REQUIRED = 8192, BUSY = 16384, INDETERMINATE = 32768;
	const TEXT_NAME = 1; // a record's flags: its name is its own text
	const LIVE_NAMES = [null, "polite", "assertive"];
	const ACTIVATE = 0, FOCUS = 1;
	// The mirror's nodes by node index: {i, g (the node's gen), el, text (its
	// text node), role, states, level, live, flags, name, description, value,
	// bounds, now, min, max, step, caret, anchor (UTF-16 offsets in value)}.
	const nodes = new Map();
	let size = [0, 0]; // Gler's window, in its px
	let applying = false; // the mirror is being written: focus moving in it is Gler's own doing
	let focused = null; // Gler's focused node
	let field = null; // the focused text field, which the IME textarea speaks for
	let composing = false;
	let compositionStart = 0; // where the composition starts in the textarea's text

	// Puts the container over the canvas: when Gler's size changes (apply),
	// the canvas's box does (its ResizeObserver) or the page scrolls or
	// resizes, not on every batch (reading the canvas's box can lay the page
	// out).
	let placed = [0, 0]; // Gler's size when the container was placed
	function place() {
		if (!canvas) return;
		const r = canvas.getBoundingClientRect();
		const w = size[0] || r.width, h = size[1] || r.height;
		placed = [size[0], size[1]];
		Object.assign(mirror.style, {
			left: `${r.left}px`, top: `${r.top}px`, width: `${w}px`, height: `${h}px`,
			transform: `scale(${w > 0 ? r.width / w : 1}, ${h > 0 ? r.height / h : 1})`,
		});
	}
	window.addEventListener("resize", place, { signal });
	window.addEventListener("scroll", place, { capture: true, passive: true, signal });

	// Whose keys and pastes these are. Gler's window listeners see every key
	// of the page, so a page that hosts the canvas next to its own inputs
	// would lose Backspace, Tab, arrows and paste there. Input is Gler's
	// when it targets the canvas, the mirror DOM (with the IME textarea) or,
	// with focus nowhere (the target is <body>), while Gler is the last
	// thing the user engaged: true at load (for the first of several apps in
	// the page: the others wait for a press or focus on theirs, or a key
	// would go to all of them), false once focus or a press went to something
	// else on the page, true again when it comes back.
	let engaged = first;
	const inside = (t) => t === canvas || (t instanceof Node && mirror.contains(t));
	const ours = (t) => inside(t) || ((t === document.body || t === document.documentElement) && engaged);
	// A press on the canvas is Gler's, so DOM focus must follow: the canvas's
	// mousedown is default-prevented (no focus change, no text selection),
	// which would leave it on the page's input, still taking the keys.
	// Focus goes to the IME textarea while a field is focused, else nowhere:
	// also when it was nowhere (on <body>, after a press on blank page), as a
	// press back on an unchanged caret changes nothing that would move it
	// (gler_ime runs on changes), and keys that type go to the textarea.
	let imeActive = false; // a field is focused (gler_ime)
	document.addEventListener("pointerdown", (e) => {
		engaged = inside(e.target);
		if (e.target !== canvas) return;
		const a = document.activeElement;
		if (a && a !== document.body && a !== ime && !mirror.contains(a)) a.blur();
		if (imeActive && document.activeElement !== ime) ime.focus({ preventScroll: true });
	}, { capture: true, signal });
	document.addEventListener("focusin", (e) => { engaged = inside(e.target); }, { capture: true, signal });
	// The last keydown's verdict, read by Gler's own handler (gler_key_ours)
	// that runs after this capturing one. Held-back pointer input goes first
	// (see flush), as it does before a blur.
	let keyOurs = true;
	window.addEventListener("keydown", (e) => {
		keyOurs = ours(e.target);
		flush();
	}, { capture: true, signal });
	window.addEventListener("blur", () => flush(), { capture: true, signal });
	document.addEventListener("fullscreenchange", () => exports?.gler_fullscreen_changed(document.fullscreenElement === canvas), { signal });
	// Leaving the page asks the app first (a Close_Request event); when it
	// refuses, the browser asks the user in its own words.
	window.addEventListener("beforeunload", (e) => {
		if (exports?.gler_close_request()) e.preventDefault();
	}, { signal });

	// --- Frames ---
	//
	// Gler asks for a frame when something changed (gler_wake: input, a
	// command, a resize, the GPU getting ready); a frame (gler_frame) says
	// when the next is due: at the next animation frame while something moves
	// (a transition, a flick), after a timeout for a timer, tooltip or caret
	// blink, or never until the next wake. An idle page runs no frames.
	// `frames` counts them (window.gler.frames).
	//
	// A page nobody sees (another tab is in front) gets no animation frames, but
	// timers: the app's own timers and posts go on by those, as often as the
	// browser lets them.
	const FRAME_MS = 16;
	let frameId = 0, timer = 0, soon = false, inFrame = false, frames = 0; // soon: `timer` stands in for an animation frame
	function wake() {
		if (inFrame || frameId || soon || !exports) return;
		if (timer) {
			clearTimeout(timer);
			timer = 0;
		}
		nextFrame();
	}
	function nextFrame(hiddenMs = 0) {
		if (document.hidden) {
			timer = setTimeout(frame, hiddenMs);
			soon = hiddenMs === 0;
		} else frameId = requestAnimationFrame(frame);
	}
	document.addEventListener("visibilitychange", () => {
		if (!document.hidden || !frameId) return;
		cancelAnimationFrame(frameId); // it would not come
		frameId = 0;
		wake();
	}, { signal });
	function frame() {
		frameId = timer = 0;
		soon = false;
		frames++;
		inFrame = true;
		let next;
		try {
			flush();
			next = exports.gler_frame();
		} finally {
			inFrame = false;
		}
		if (next === -2) { // the app quit
			exports._end?.();
			exports = null;
			return;
		}
		if (next < 0) return;
		if (next <= FRAME_MS) {
			nextFrame(250); // (what moves goes on unseen, now and then)
		} else {
			timer = setTimeout(() => {
				timer = 0;
				wake();
			}, next);
		}
	}

	// --- Pointer input (web.odin, gler_pointer_down) ---
	//
	// Motion and wheel turns are held back until the next frame or the next
	// other input (flush), as the desktop's Pointer_Batch does: a run of moves
	// goes out as the last one, a run of turns at one place as their sum (a
	// touchpad sends many a frame, each one an update otherwise).
	let held = null; // {x, y} a move, {touch: true, x, y} a finger's, or {wheel: true, x, y, dx, dy, mode, precise}
	function flush() {
		const h = held;
		if (!h || !exports) return;
		held = null;
		if (h.wheel) exports.gler_wheel(h.x, h.y, h.dx, h.dy, h.mode, h.precise);
		else if (h.touch) exports.gler_touch(1, h.x, h.y);
		else exports.gler_pointer_move(h.x, h.y);
	}
	function holdMove(x, y) {
		if (held?.wheel) flush();
		held = { x, y };
		wake();
	}
	// Turns in one direction add up (a turn the inner scroller cannot take
	// whole goes on to the next: pointer_wheel); one that turns back is not
	// summed, or the clamp at an end would be lost.
	function holdWheel(x, y, dx, dy, mode, precise) {
		if (held?.wheel && held.x === x && held.y === y && held.mode === mode && held.precise === precise && held.dx * dx >= 0 && held.dy * dy >= 0) {
			held.dx += dx;
			held.dy += dy;
			return;
		}
		flush();
		held = { wheel: true, x, y, dx, dy, mode, precise };
		wake();
	}
	// A finger's moves: the last one of a run goes out (the core works out the
	// speed from the clock, not from how many moves came).
	function holdTouch(x, y) {
		if (held?.wheel) flush();
		held = { touch: true, x, y };
		wake();
	}
	// One finger (a touch pointer) goes to the core (gler_touch): a tap, or a
	// scroll of what is under where it went down, flicking on when it lifts
	// still moving, all by the UI's clock (fling.odin). A second one may pinch
	// with it (zoom.odin), others are ignored; mice and pens press and drag as
	// they are.
	let touchId = null; // the pointerId of the finger the core follows
	let secondId = null; // ...and of the one beside it
	let dragTransfer = null; // the DataTransfer of the drag that begins (gler_drag_data)
	// Modifier bits (web_mods) and MouseEvent.button values, with the
	// `buttons` bit of each. A Mac's Ctrl+click is its right click.
	const mods = (e) => (e.ctrlKey ? 1 : 0) | (e.shiftKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0);
	const BUTTON_BITS = [1, 4, 2, 8, 16];
	const platform = navigator.userAgentData?.platform ?? navigator.platform ?? "";
	const mac = /Mac|iPhone|iPad|iPod/i.test(platform);
	let macRight = false; // the left button went down with Ctrl on a Mac: a right click, up to its release
	function pointerDown(e) {
		if (e.pointerType === "touch") {
			if (!e.isPrimary) {
				if (touchId === null || secondId !== null) return;
				flush();
				secondId = e.pointerId;
				canvas.setPointerCapture(e.pointerId);
				exports.gler_touch(4, e.clientX, e.clientY);
				return;
			}
			flush();
			touchId = e.pointerId;
			canvas.setPointerCapture(e.pointerId);
			exports.gler_touch(0, e.clientX, e.clientY);
			return;
		}
		if (BUTTON_BITS[e.button] === undefined) return;
		flush();
		let button = e.button, bits = mods(e);
		macRight = mac && button === 0 && e.ctrlKey;
		if (macRight) {
			button = 2;
			bits &= ~1;
		}
		if (button === 0) canvas.setPointerCapture(e.pointerId);
		exports.gler_pointer_down(e.clientX, e.clientY, e.timeStamp, button, bits);
		canvas.draggable = button === 0 && !!exports.gler_draggable();
	}
	function pointerMove(e) {
		if (e.pointerType !== "touch") {
			// A button went down or up while another was held: pointer events
			// report that as a move (a chorded button change).
			if (BUTTON_BITS[e.button] !== undefined) (e.buttons & BUTTON_BITS[e.button] ? pointerDown : pointerUp)(e);
			else holdMove(e.clientX, e.clientY);
			return;
		}
		if (e.pointerId === touchId) holdTouch(e.clientX, e.clientY);
		else if (e.pointerId === secondId) {
			flush();
			exports.gler_touch(5, e.clientX, e.clientY);
		}
	}
	function pointerUp(e) {
		if (e.pointerType !== "touch") {
			if (BUTTON_BITS[e.button] === undefined) return;
			flush();
			let button = e.button, bits = mods(e);
			if (macRight && button === 0) {
				macRight = false;
				button = 2;
				bits &= ~1;
			}
			exports.gler_pointer_up(e.clientX, e.clientY, button, bits);
			return;
		}
		if (secondUp(e) || e.pointerId !== touchId) return;
		touchId = null;
		flush();
		exports.gler_touch(2, e.clientX, e.clientY);
	}
	// Whether `e` ends the second finger's touch.
	function secondUp(e) {
		if (e.pointerId !== secondId) return false;
		secondId = null;
		flush();
		exports.gler_touch(6, 0, 0);
		return true;
	}
	// The browser took the pointer (a lost capture also follows every
	// release, when Gler has nothing pressed any more).
	function pointerCancel(e) {
		if (e.pointerType === "touch") {
			if (!secondUp(e) && e.pointerId === touchId) {
				touchId = null;
				flush();
				exports.gler_touch(3, 0, 0);
			}
			return;
		}
		flush();
		exports.gler_pointer_cancel();
	}
	// Takes the canvas's pointer input (while the app runs: not after it quit).
	function listen(canvas) {
		const on = (type, handle, options) => canvas.addEventListener(type, (e) => { if (exports) handle(e); }, { ...options, signal });
		canvas.style.touchAction = "none"; // fingers are Gler's, not the page's panning and zooming
		on("pointerdown", pointerDown);
		on("pointermove", pointerMove);
		on("pointerup", pointerUp);
		on("pointercancel", pointerCancel);
		on("lostpointercapture", pointerCancel);
		on("pointerleave", (e) => {
			if (touchId === e.pointerId) return;
			flush();
			exports.gler_pointer_leave();
		});
		on("wheel", (e) => {
			// A touchpad's steps are small and not whole notches (a wheel's are
			// multiples of 120 in wheelDelta, or come in lines): they never ease.
			const notch = e.wheelDeltaY || e.wheelDeltaX || 0;
			const precise = e.deltaMode === 0 && (notch === 0 || notch % 120 !== 0);
			// Browsers tell a touchpad's pinch as the wheel with Ctrl held. What
			// zooms nothing in the UI zooms the page, as anywhere else.
			if (e.ctrlKey || (mac && e.metaKey)) {
				flush();
				const factor = precise ? Math.exp(-e.deltaY / 100) : 1.2 ** -Math.sign(e.deltaY);
				if (exports.gler_zoom(e.clientX, e.clientY, factor)) e.preventDefault();
				return;
			}
			e.preventDefault(); // the UI scrolls, not the page
			holdWheel(e.clientX, e.clientY, e.deltaX, e.deltaY, e.deltaMode, precise);
		}, { passive: false });
		// Safari on a Mac tells a pinch as gestures, their scale since the start.
		if (mac && !navigator.maxTouchPoints) {
			let last = 1;
			on("gesturestart", () => { last = 1; });
			on("gesturechange", (e) => {
				flush();
				if (exports.gler_zoom(e.clientX, e.clientY, e.scale / last)) e.preventDefault();
				last = e.scale;
			}, { passive: false });
		}
		// No text selection or focus change on the page (see the pointerdown
		// listener above), no middle-button autoscroll, no context menu (the
		// app's Context_Menu event comes from the press), and the back and
		// forward buttons do not leave the page.
		// A press on something draggable keeps the browser's own way: it begins a
		// drag, whose contents the core gives as it starts (gler_drag_data).
		canvas.addEventListener("mousedown", (e) => { if (!canvas.draggable) e.preventDefault(); }, { signal });
		on("dragstart", (e) => {
			flush();
			dragTransfer = e.dataTransfer;
			const goes = exports.gler_drag_start();
			dragTransfer = null;
			if (goes) return;
			e.preventDefault();
			canvas.draggable = false;
		});
		on("dragend", (e) => {
			canvas.draggable = false;
			exports.gler_drag_end(e.dataTransfer.dropEffect !== "none");
		});
		canvas.addEventListener("mouseup", (e) => { if (e.button === 3 || e.button === 4) e.preventDefault(); }, { signal });
		canvas.addEventListener("contextmenu", (e) => e.preventDefault(), { signal });
		// Files (or text) dragged in from elsewhere: what they are over shows
		// hovered, and a drop hands them over (gler_drop_file, _end) once the
		// files are read.
		const dragging = (e) => {
			if (!e.dataTransfer) return;
			e.preventDefault();
			e.dataTransfer.dropEffect = "copy";
			holdMove(e.clientX, e.clientY);
		};
		on("dragenter", dragging);
		on("dragover", dragging);
		on("dragleave", () => {
			flush();
			exports.gler_pointer_leave();
		});
		on("drop", (e) => {
			if (!e.dataTransfer) return;
			e.preventDefault();
			const files = [...e.dataTransfer.files];
			const text = files.length ? "" : e.dataTransfer.getData("text/plain");
			const x = e.clientX, y = e.clientY;
			give(files, () => exports.gler_drop_end(x, y, put(text)));
		});
	}
	const MAX_DROP_BYTES = 64 << 20; // as input.odin's

	// Reads `files` and hands them to the module, then calls `end`.
	function give(files, end) {
		Promise.all(files.map((f) => (f.size <= MAX_DROP_BYTES ? f.arrayBuffer() : Promise.resolve(null)).catch(() => null))).then((datas) => {
			if (!exports) return;
			flush();
			files.forEach((f, k) => {
				const name = encoder.encode(f.name), data = datas[k] ? new Uint8Array(datas[k]) : new Uint8Array(0);
				const ptr = exports.gler_input(name.length + data.length);
				new Uint8Array(memory.buffer, ptr, name.length).set(name);
				new Uint8Array(memory.buffer, ptr + name.length, data.length).set(data);
				exports.gler_drop_file(name.length, data.length, f.size);
			});
			end();
		});
	}

	// What `announce` says: a polite and an assertive live region beside the
	// mirror (never inside it: a dialog's inert subtree would silence them),
	// each message a new element in it, which is what makes a screen reader
	// say it, again when it is the same as before. It stays long enough to
	// be read; removals are not announced.
	const announcers = [null, "polite", "assertive"].map((live) => {
		if (!live) return null;
		const region = document.createElement("div");
		region.setAttribute("role", live === "polite" ? "status" : "alert");
		region.setAttribute("aria-live", live);
		region.setAttribute("aria-atomic", "true");
		return region;
	});
	const announcer = document.createElement("div");
	announcer.id = `${scope}-announcer`;
	announcer.dataset.glerAnnouncer = "";
	announcer.append(...announcers.filter(Boolean));
	sheet.insertRule(`#${scope}-announcer { position: fixed; left: 0; top: 0; width: 1px; height: 1px; overflow: hidden; opacity: 0; pointer-events: none; }`);
	function announce(live, text) {
		const region = announcers[live];
		if (!region) return;
		const message = document.createElement("div");
		message.textContent = text;
		region.replaceChildren(message);
		const id = setTimeout(() => {
			announceTimers.delete(id);
			if (region.firstChild === message) region.replaceChildren();
		}, 10000);
		announceTimers.add(id);
	}
	const announceTimers = new Set(); // the messages' removals still to come (destroy cancels them)

	function attr(el, name, value) {
		if (value === null) {
			if (el.hasAttribute(name)) el.removeAttribute(name);
		} else if (el.getAttribute(name) !== value) {
			el.setAttribute(name, value);
		}
	}

	// Applies a batch of changes (format: a11y_web.odin) at `ptr`; an empty
	// one takes the mirror down.
	function apply(ptr, len) {
		if (len === 0) {
			mirror.replaceChildren(ime);
			for (const name of ["role", "aria-label", "aria-description"]) mirror.removeAttribute(name);
			for (const region of announcers) region?.replaceChildren();
			nodes.clear();
			focused = field = null;
			return;
		}
		const view = new DataView(memory.buffer, ptr, len);
		const bytes = new Uint8Array(memory.buffer, ptr, len);
		let o = 0;
		const u32 = () => { o += 4; return view.getUint32(o - 4, true); };
		const i32 = () => { o += 4; return view.getInt32(o - 4, true); };
		const f32 = () => { o += 4; return view.getFloat32(o - 4, true); };
		const f64 = () => { o += 8; return view.getFloat64(o - 8, true); };
		const utf8 = () => { const n = u32(); o += n; return bytes.subarray(o - n, o); };
		const active = document.activeElement;
		const lists = [];
		const popups = new Set(); // combo boxes, and options and list boxes, whose combo box to wire up
		let focus = focused;
		applying = true;
		try {
			while (o < len) {
				const op = view.getUint8(o++);
				if (op === 3) {
					const live = view.getUint8(o++);
					announce(live, decoder.decode(utf8()));
					continue;
				}
				const i = u32(), g = u32();
				let e = nodes.get(i);
				if (e && (op === 2 || e.g !== g)) {
					if (e.g !== g && op === 2) continue;
					// Gone (or replaced by a node in the same slot): its element
					// goes with the descendants that went too; those still in
					// the tree come back in their parents' children lists.
					nodes.delete(i);
					if (e.el.contains(ime)) mirror.appendChild(ime);
					if (e.el !== mirror) e.el.remove();
					if (focus === e) focus = null;
					e = undefined;
				}
				if (op === 2) continue;
				if (!e) nodes.set(i, (e = { i, g, el: null, text: null, role: -1 }));
				const role = view.getUint8(o);
				e.states = view.getUint16(o + 1, true);
				e.level = view.getUint8(o + 3);
				e.live = view.getUint8(o + 4);
				e.flags = view.getUint8(o + 5);
				o += 6;
				e.bounds = [f32(), f32(), f32(), f32()];
				e.now = f64(); e.min = f64(); e.max = f64(); e.step = f64();
				const caret = i32(), anchor = i32();
				e.active = u32();
				e.place = [i32(), i32()]; // a virtual list's row: which, of how many
				e.name = decoder.decode(utf8());
				e.description = decoder.decode(utf8());
				const value = utf8();
				e.value = decoder.decode(value);
				// The byte offsets are the app's: kept within the value.
				e.caret = decoder.decode(value.subarray(0, Math.max(0, Math.min(caret, value.length)))).length;
				e.anchor = decoder.decode(value.subarray(0, Math.max(0, Math.min(anchor, value.length)))).length;
				if (role !== e.role) make(e, role);
				show(e);
				if (role === COMBO_BOX || role === OPTION || role === LIST_BOX) popups.add(e);
				if (e.states & FOCUSED) focus = e;
				else if (focus === e) focus = null;
				const n = i32();
				if (n < 0) continue;
				const kids = new Array(n);
				for (let k = 0; k < n; k++) kids[k] = [u32(), u32()];
				lists.push([e, kids]);
			}
			for (const [e, kids] of lists) order(e, kids);
			const combos = new Set();
			for (const e of popups) {
				for (let el = e.el; el && el !== mirror; el = el.parentElement) {
					if (el.gler?.role === COMBO_BOX) {
						combos.add(el.gler);
						break;
					}
				}
			}
			for (const c of combos) wirePopup(c);
			if (focus && focus.role !== COMBO_BOX && !isField(focus)) activeRow(focus.el, focus); // (speak does it for a field)
			// Moving an element blurs it: focus goes back where it was.
			if (active !== document.activeElement && active?.isConnected && mirror.contains(active)) active.focus({ preventScroll: true });
			if (focus !== focused) moveFocus(focus);
			else if (field) speak(field);
		} finally {
			applying = false;
		}
		if (size[0] !== placed[0] || size[1] !== placed[1]) place();
	}

	// An open dropdown's combo box controls its list box, and the option the
	// keyboard is on (Selected: Up and Down move it before Enter chooses)
	// is its active descendant, while focus stays on the combo box.
	function wirePopup(e) {
		let box = null;
		if (e.states & EXPANDED) for (const c of e.el.children) if (c.gler?.role === LIST_BOX) box = c;
		let current = null;
		if (box) {
			box.id = `${scope}-${box.gler.i}`;
			for (const c of box.children) {
				if (c.gler?.role !== OPTION) continue;
				c.id = `${scope}-${c.gler.i}`;
				if (c.gler.states & SELECTED) current = c;
			}
		}
		attr(e.el, "aria-controls", box ? box.id : null);
		attr(e.el, "aria-activedescendant", current ? current.id : null);
	}

	// The row the user is on while the focus stays on `e` (set_active_row),
	// told by the element that has the focus for it.
	function activeRow(el, e) {
		const row = e.active ? nodes.get(e.active) : null;
		if (row) row.el.id = `${scope}-${row.i}`;
		attr(el, "aria-activedescendant", row ? row.el.id : null);
		attr(el, "aria-controls", row ? ((row.el.parentElement.id ||= `${scope}-${row.el.parentElement.gler?.i ?? "p"}`)) : null);
	}

	// Gives `e` the element its role takes (a slider's is an
	// <input type=range>, whose value assistive technology can set).
	function make(e, role) {
		e.role = role;
		if (role === WINDOW) {
			e.el = mirror;
			mirror.gler = e;
			return;
		}
		const tag = role === SLIDER ? "INPUT" : "DIV";
		if (e.el?.tagName === tag) return;
		const el = document.createElement(tag);
		if (tag === "INPUT") el.type = "range";
		el.gler = e;
		if (e.el) {
			if (e.text) e.text.remove();
			e.text = null;
			el.append(...e.el.childNodes);
			e.el.replaceWith(el);
		}
		e.el = el;
	}

	// A progress bar's or spin button's value; one without (an indeterminate
	// bar) has no aria-valuenow.
	function range(el, e) {
		const has = (e.role === PROGRESS_BAR || e.role === SPIN_BUTTON || e.role === SPLITTER) && !(e.states & INDETERMINATE);
		attr(el, "aria-valuenow", has ? String(e.now) : null);
		attr(el, "aria-valuemin", has ? String(e.min) : null);
		attr(el, "aria-valuemax", has ? String(e.max) : null);
	}

	// Writes `e`'s role, name, states, value and bounds into its element.
	function show(e) {
		const el = e.el, role = e.role, s = e.states;
		attr(el, "role", ROLES[role]);
		// A text's name is its content (below); another node's is a label.
		attr(el, "aria-label", !(e.flags & TEXT_NAME) && e.name ? e.name : null);
		attr(el, "aria-description", e.description || null);
		attr(el, "aria-disabled", s & DISABLED ? "true" : null);
		attr(el, "aria-checked", role === CHECK_BOX || role === SWITCH || role === RADIO ? (s & INDETERMINATE ? "mixed" : String(!!(s & CHECKED))) : null);
		attr(el, "aria-selected", role === TAB || role === OPTION || role === TREE_ITEM ? String(!!(s & SELECTED)) : role === TABLE_ROW && s & SELECTED ? "true" : null);
		attr(el, "aria-expanded", s & EXPANDABLE ? String(!!(s & EXPANDED)) : null);
		attr(el, "aria-haspopup", role === COMBO_BOX ? "listbox" : role === MENU_ITEM && s & EXPANDABLE ? "menu" : null);
		attr(el, "aria-modal", s & MODAL ? "true" : null);
		attr(el, "aria-multiline", role === TEXT_AREA ? "true" : null);
		attr(el, "aria-readonly", s & READ_ONLY ? "true" : null);
		attr(el, "aria-invalid", s & INVALID ? "true" : null);
		attr(el, "aria-required", s & REQUIRED ? "true" : null);
		attr(el, "aria-busy", s & BUSY ? "true" : null);
		attr(el, "aria-posinset", e.place[0] > 0 ? String(e.place[0]) : null);
		attr(el, "aria-setsize", e.place[0] > 0 ? String(e.place[1]) : null);
		attr(el, "aria-level", role === HEADING || (role === TREE_ITEM && e.level > 0) ? String(e.level) : null);
		range(el, e);
		attr(el, "aria-orientation", role === SPLITTER || role === SLIDER ? (e.bounds[3] > e.bounds[2] ? "vertical" : "horizontal") : null);
		attr(el, "aria-live", LIVE_NAMES[e.live] ?? null);
		if (role === WINDOW) {
			size = [e.bounds[2], e.bounds[3]];
			return;
		}
		// A slider's <input> is focusable of itself: kept out of the page's
		// Tab order (Gler's own keys move focus) and off while disabled.
		attr(el, "tabindex", s & FOCUSABLE || role === SLIDER ? "-1" : null);
		// Behind an open modal dialog: out of the accessibility tree and of
		// focus (a slider's <input> would take focus otherwise).
		attr(el, "inert", s & INERT ? "" : null);
		if (role === SLIDER) {
			el.disabled = !!(s & DISABLED);
			el.min = e.min;
			el.max = e.max;
			el.step = e.step > 0 ? e.step : "any";
			el.value = e.now;
			attr(el, "aria-valuetext", e.value || null);
		} else {
			// A text's own text (a label, a heading), a field's or a combo box's
			// value: the content screen readers read.
			const text = e.flags & TEXT_NAME ? e.name : isField(e) || role === COMBO_BOX ? e.value : "";
			if (e.text) {
				if (e.text.data !== text) e.text.data = text;
			} else if (text) {
				e.text = el.insertBefore(document.createTextNode(text), el.firstChild);
			}
		}
		const [x, y, w, h] = e.bounds;
		Object.assign(el.style, { left: `${x}px`, top: `${y}px`, width: `${w}px`, height: `${h}px` });
	}

	// Puts `e`'s children in its element in order, after its text. Children
	// that left move on their new parent's turn (or went with removals).
	function order(e, kids) {
		const el = e.el;
		let at = el.firstChild;
		if (at && at === e.text) at = at.nextSibling;
		for (const [i, g] of kids) {
			const c = nodes.get(i);
			if (!c || c.g !== g) continue;
			if (at === ime) at = at.nextSibling;
			if (at === c.el) at = at.nextSibling;
			else el.insertBefore(c.el, at);
		}
	}

	// Gler's focus moved to `e` (null: none). DOM focus follows to its
	// element, which takes no keys itself: they reach Gler's listener on the
	// window. A text field keeps the IME textarea focused (gler_ime): the
	// textarea speaks for it instead.
	function moveFocus(e) {
		focused = e;
		if (field && field !== e) {
			attr(field.el, "aria-hidden", null);
			for (const name of ["role", "aria-label", "aria-description", "aria-multiline", "aria-readonly", "aria-invalid", "aria-required", "aria-busy", "aria-valuenow", "aria-valuemin", "aria-valuemax", "aria-activedescendant", "aria-controls"]) attr(ime, name, null);
			attr(ime, "aria-hidden", "true");
			// Back to the container, which is never inert: left beside the
			// field, it could end up behind an open dialog and refuse focus.
			if (ime.parentNode !== mirror && !composing) {
				const had = document.activeElement === ime;
				mirror.appendChild(ime);
				if (had) ime.focus({ preventScroll: true });
			}
			field = null;
		}
		if (!e) {
			const a = document.activeElement;
			if (a !== ime && a !== mirror && mirror.contains(a)) a.blur();
		} else if (isField(e)) {
			field = e;
			speak(e);
		} else if (document.activeElement !== e.el) {
			e.el.focus({ preventScroll: true });
		}
	}

	// The IME textarea speaks for the focused field `e`: it takes the field's
	// place in the mirror (the field's own element is hidden, so it is not
	// there twice), role, name, text and selection.
	function speak(e) {
		attr(e.el, "aria-hidden", "true");
		attr(ime, "aria-hidden", null);
		// The password input is a password field of itself.
		attr(ime, "role", ime === secret ? null : e.role === SPIN_BUTTON ? "spinbutton" : "textbox");
		range(ime, e);
		activeRow(ime, e);
		attr(ime, "aria-label", e.name || null);
		attr(ime, "aria-description", e.description || null);
		attr(ime, "aria-multiline", ime === secret ? null : String(e.role === TEXT_AREA));
		attr(ime, "aria-readonly", e.states & READ_ONLY ? "true" : null);
		attr(ime, "aria-invalid", e.states & INVALID ? "true" : null);
		attr(ime, "aria-required", e.states & REQUIRED ? "true" : null);
		attr(ime, "aria-busy", e.states & BUSY ? "true" : null);
		if (composing) return; // moving or rewriting the textarea would end it
		if (e.el.nextSibling !== ime) e.el.after(ime); // which blurs it
		// The textarea has the focus whenever Gler wants it to (gler_ime said
		// so) and the user is with Gler: moving it blurred it, and so did a
		// subtree going inert under it (a dialog opened over the field's page);
		// it may also come before gler_ime has said so.
		if (imeActive && engaged && document.activeElement !== ime) ime.focus({ preventScroll: true });
		restore();
	}

	// Puts the focused field's text and selection (as Gler has them) in the
	// IME textarea.
	function restore() {
		if (!field || composing) return;
		if (ime.value !== field.value) ime.value = field.value;
		const a = field.anchor, c = field.caret;
		ime.setSelectionRange(Math.min(a, c), Math.max(a, c), c < a ? "backward" : "forward");
	}

	// The CPU backend's canvas context (gler_blit), made on its first frame.
	// A canvas WebGPU drew on has none (a lost device that could not be
	// replaced: web.odin): a copy of the canvas (same id, attributes and
	// size) takes its place, with the pointer listeners and size observer.
	let context2d = null;
	let resized = null; // the canvas's ResizeObserver
	function freshCanvas() {
		const old = canvas;
		canvas = old.cloneNode(false);
		const focused = document.activeElement === old;
		old.replaceWith(canvas);
		if (focused) canvas.focus({ preventScroll: true });
		listen(canvas);
		resized.disconnect();
		resized.observe(canvas);
		return canvas;
	}
	// --- Audio output ---
	//
	// An app that plays sound (examples/music) asks for it with
	// gler_audio_play and renders it itself: a ScriptProcessorNode (stereo,
	// AUDIO_BUFFER frames per callback) calls the module's `gler_audio_fill`
	// export, which returns that many interleaved f32 frames in the module's
	// memory, synchronously and from the app's own state, as a desktop audio
	// callback does. Browsers start audio only after a user gesture: until
	// the page has had one, the context is not even made, and the first
	// pointer press, key or touch of the page makes it (and resumes it).
	// Nothing here exists until an app asks: an app without sound pays for
	// none of it.
	const AUDIO_BUFFER = 4096;
	let audio = null; // {ctx, node}
	let audioWanted = false; // the app wants sound now (gler_audio_play, until gler_audio_suspend)
	let audioRate = 0; // the sample rate the app renders at
	let audioFailed = false; // no Web Audio, or no context at that rate: the app is silent
	let audioGesture = false; // the gesture listeners are on
	const audioStats = { callbacks: 0, frames: 0, audible: 0 };
	function audioProcess(e) {
		const out = e.outputBuffer, n = out.length;
		const l = out.getChannelData(0), r = out.getChannelData(1);
		if (!exports?.gler_audio_fill) {
			l.fill(0);
			r.fill(0);
			return;
		}
		const mixed = new Float32Array(memory.buffer, exports.gler_audio_fill(n), n * 2);
		let audible = 0;
		for (let i = 0; i < n; i++) {
			l[i] = mixed[2 * i];
			r[i] = mixed[2 * i + 1];
			if (Math.abs(l[i]) > 1e-4) audible++;
		}
		audioStats.callbacks++;
		audioStats.frames += n;
		audioStats.audible += audible;
	}
	// Makes the context if the page has had a gesture, and starts it.
	function audioTry() {
		if (destroyed || !audioWanted || audioFailed) return;
		if (!audio) {
			if (navigator.userActivation && !navigator.userActivation.hasBeenActive) return;
			const Context = window.AudioContext ?? window.webkitAudioContext;
			if (!Context) {
				audioFailed = true;
				return;
			}
			const ctx = new Context({ sampleRate: audioRate, latencyHint: "playback" });
			if (ctx.sampleRate !== audioRate) { // the app's synthesis is tied to its rate
				ctx.close();
				audioFailed = true;
				return;
			}
			const node = ctx.createScriptProcessor(AUDIO_BUFFER, 0, 2);
			node.onaudioprocess = audioProcess;
			node.connect(ctx.destination);
			audio = { ctx, node };
		}
		if (audio.ctx.state !== "running") audio.ctx.resume().catch(() => {});
	}
	function audioClose() {
		audioWanted = false;
		if (!audio) return;
		audio.node.onaudioprocess = null;
		audio.node.disconnect();
		audio.ctx.close().catch(() => {});
		audio = null;
	}
	const gpuImports = wgpu.getInterface();
	// Odin's own (dev-2026-12) throws in both: it lists no error filters, and
	// hands the callback the message itself for its address. GPU canvases use
	// them (gpu_canvas.odin).
	gpuImports.wgpuDevicePushErrorScope = (device, filter) => {
		wgpu.devices.get(device).pushErrorScope(["", "validation", "out-of-memory", "internal"][filter]);
	};
	gpuImports.wgpuDevicePopErrorScope = (device, info) => {
		const callback = wgpu.CallbackInfo(info);
		wgpu.devices.get(device).popErrorScope().then((error) => {
			if (!error || destroyed) return; // (Success: nothing to say)
			const message = wgpu.makeMessageArg(error.message);
			wgpu.callCallback(callback, [1, 2, message]);
			mem.exports.wgpu_free(message);
		}, () => {}); // (the device was lost)
		return 0n;
	};
	const imports = {
		...odin.setupDefaultImports(mem, null, memory),
		wgpu: gpuImports,
		gler: {
			gler_drag_data: (text, textLen, png, pngLen, picture, w, h, x, y, scale) => {
				const t = dragTransfer;
				if (!t) return false;
				t.effectAllowed = "copy";
				if (textLen) t.setData("text/plain", mem.loadString(text, textLen));
				if (pngLen) t.items.add(new File([mem.loadBytes(png, pngLen).slice()], "image.png", { type: "image/png" }));
				if (!w || !h) return true;
				const c = document.createElement("canvas");
				c.width = w;
				c.height = h;
				c.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(memory.buffer, picture, w * h * 4), w, h), 0, 0);
				// (Drawn at its CSS size only while in the page.)
				c.style.cssText = `position: fixed; left: -10000px; top: 0; width: ${w / scale}px; height: ${h / scale}px;`;
				document.body.append(c);
				t.setDragImage(c, x / scale, y / scale);
				setTimeout(() => c.remove());
				return true;
			},
			gler_clipboard_write: (ptr, len, html, htmlLen) => {
				const text = mem.loadString(ptr, len);
				const plain = () => { navigator.clipboard?.writeText(text).catch(() => {}); };
				if (!htmlLen) { plain(); return; }
				// (A browser that takes no HTML here gets the text alone, as a phone does.)
				const as = (type, s) => new Blob([s], { type });
				try { navigator.clipboard.write([new ClipboardItem({ "text/plain": as("text/plain", text), "text/html": as("text/html", mem.loadString(html, htmlLen)) })]).catch(plain); } catch { plain(); }
			},
			// Sound is wanted (at `rate` Hz): false when this browser cannot
			// give it (the app then plays silently).
			gler_audio_play: (rate) => {
				const resume = !audioWanted;
				audioWanted = true;
				audioRate = rate;
				if (!audioGesture) {
					audioGesture = true;
					for (const type of ["pointerdown", "keydown", "touchend"]) window.addEventListener(type, audioTry, { capture: true, signal });
				}
				if (resume && audio) audio.ctx.resume().catch(() => {}); // after a gler_audio_suspend
				else audioTry();
				return !audioFailed;
			},
			// Sound is not wanted for now: the context stops its thread.
			gler_audio_suspend: () => {
				audioWanted = false;
				audio?.ctx.suspend().catch(() => {});
			},
			// Whether the context runs (its callbacks come).
			gler_audio_running: () => audioWanted && audio?.ctx.state === "running",
			gler_audio_close: audioClose,
			gler_media_prefs: () => queries.reduce((bits, q, i) => (q.matches ? bits | (1 << i) : bits), 0),
			gler_ime: (mode, x, y, w, h, caret, purpose, again) => {
				imeActive = mode !== IME_OFF;
				area.inputMode = ["", "numeric", "decimal", "email", "url", "search", "tel"][purpose]; // (as Input_Purpose)
				area.enterKeyHint = area.inputMode === "search" ? "search" : "";
				// Its text went elsewhere: losing the focus is what ends a composition.
				// (Not from in here: the end of it calls the module.)
				if (again && composing) queueMicrotask(() => {
					ime.blur();
					if (imeActive && engaged) ime.focus({ preventScroll: true });
				});
				if (!imeActive) {
					ime.blur();
					ime.value = "";
					return;
				}
				if ((mode === IME_PASSWORD) !== (ime === secret)) {
					useIme(mode);
					if (field) speak(field); // in the field's place, with its text
				} else {
					area.readOnly = mode === IME_READ_ONLY;
				}
				Object.assign(ime.style, { left: `${x + caret}px`, top: `${y}px`, height: `${h}px`, fontSize: `${Math.max(h * 0.8, 1)}px` });
				// Placing it is not a claim on focus: while the page's own
				// elements have the user (a host input took focus), the
				// textarea waits for the next press on the canvas.
				if (engaged && document.activeElement !== ime) ime.focus({ preventScroll: true });
			},
			gler_keyboard_again: () => {
				// (A keyboard that is there covers a good part of the window.)
				if (window.visualViewport && visualViewport.height * visualViewport.scale < window.innerHeight * 0.8) return;
				if (document.activeElement !== ime || composing) return;
				ime.blur();
				ime.focus({ preventScroll: true });
			},
			gler_a11y: apply,
			// The app opens its window on the canvas with this id, or on
			// `options.canvas` (an element or an id) when the page chose one:
			// the mirror goes after it, pointer input is taken from it, and
			// it is watched for CSS size changes (below). A page without it
			// fails the load. The canvas's id (made when it has none) is
			// written at `out` (`cap` bytes at most) and its length returned:
			// the module addresses its canvas by id.
			gler_canvas: (ptr, len, out, cap) => {
				const id = mem.loadString(ptr, len);
				const want = options.canvas ?? id;
				canvas = typeof want === "string" ? document.getElementById(want) : want;
				if (!(canvas instanceof HTMLCanvasElement)) throw new Error(`gler: the page has no <canvas id="${typeof want === "string" ? want : id}">`);
				if (!canvas.id) canvas.id = `${scope}-canvas`;
				const name = encoder.encode(canvas.id);
				if (name.length > cap) throw new Error(`gler: the canvas's id is longer than ${cap} bytes`);
				new Uint8Array(memory.buffer, out, name.length).set(name);
				canvas.after(mirror);
				mirror.after(announcer);
				place();
				listen(canvas);
				resized = new ResizeObserver(() => {
					place();
					exports?.gler_resized();
				});
				resized.observe(canvas);
				return name.length;
			},
			gler_key_ours: () => keyOurs,
			gler_system: () => mac ? 2 : /Win/i.test(platform) ? 1 : 0,
			gler_wake: wake,
			// Never added to the page: a picker needs no element in it.
			gler_pick_files: (id, many, ptr, len) => {
				const pick = document.createElement("input");
				pick.type = "file";
				pick.multiple = !!many;
				pick.accept = decoder.decode(new Uint8Array(memory.buffer, ptr, len));
				const end = () => give([...pick.files], () => exports.gler_files_end(id));
				pick.addEventListener("change", end, { signal });
				pick.addEventListener("cancel", end, { signal });
				pick.click();
			},
			gler_download: (ptr, len, data, size) => {
				const a = document.createElement("a");
				a.download = decoder.decode(new Uint8Array(memory.buffer, ptr, len));
				a.href = URL.createObjectURL(new Blob([new Uint8Array(memory.buffer, data, size).slice()]));
				a.click();
				setTimeout(() => URL.revokeObjectURL(a.href), 60000);
			},
			// (noopener would hide whether it opened: the link is cut after.)
			gler_set_title: (ptr, len) => {
				document.title = mem.loadString(ptr, len);
			},
			// (Refused unless the user did something a moment ago.)
			gler_fullscreen: (on) => {
				if (on) canvas.requestFullscreen?.().catch(() => {});
				else if (document.fullscreenElement === canvas) document.exitFullscreen().catch(() => {});
			},
			// (Needs a secure page and something the user did a moment ago.)
			gler_copy_image: (ptr, len) => {
				const png = new Blob([new Uint8Array(memory.buffer, ptr, len).slice()], { type: "image/png" });
				try { navigator.clipboard.write([new ClipboardItem({ "image/png": png })]).catch(() => {}); } catch {}
			},
			gler_open_url: (ptr, len) => {
				const url = decoder.decode(new Uint8Array(memory.buffer, ptr, len));
				// A script in a link would run as this page's.
				try { if (new URL(url, location.href).protocol === "javascript:") return false; } catch { return false; }
				const opened = window.open(url, "_blank");
				if (opened) opened.opener = null;
				return !!opened;
			},
			gler_blit: (ptr, w, h, x, y, bw, bh) => {
				context2d ??= canvas.getContext("2d", { alpha: false }) ?? freshCanvas().getContext("2d", { alpha: false });
				context2d.putImageData(new ImageData(new Uint8ClampedArray(memory.buffer, ptr, w * h * 4), w, h), 0, 0, x, y, bw, bh);
			},
		},
	};
	try {
		const more = options.imports?.({ memory, exports: () => exports }) ?? {};
		for (const name in more) {
			if (name in imports) throw new Error(`gler: options.imports: the module "${name}" is Gler's`);
			imports[name] = more[name];
		}
		const { instance } = await instantiate(await response, imports);
		exports = instance.exports;
		mem.setExports(exports);
		exports._start(); // main: the app starts and opens its window
	} catch (e) {
		destroy(); // a start that failed leaves nothing on the page
		throw e;
	}
	wake();
	// The app's window draws once it knows how (requestAdapter resolves null
	// when the browser has WebGPU but no usable adapter: a blocklisted GPU, no
	// driver).
	adapter.then((a) => exports?.gler_webgpu(!!a));

	// Compiles the module as it downloads (instantiateStreaming), unless the
	// server does not say it is wasm (application/wasm), which that needs.
	async function instantiate(res, imports) {
		if (!res.ok) throw new Error(`gler: ${res.url}: ${res.status} ${res.statusText}`);
		if (WebAssembly.instantiateStreaming && res.headers.get("Content-Type")?.startsWith("application/wasm")) {
			return WebAssembly.instantiateStreaming(res, imports);
		}
		return WebAssembly.instantiate(await res.arrayBuffer(), imports);
	}

	// Copies `text` into the module's input buffer; returns its length.
	function put(text) {
		return putBytes(encoder.encode(text));
	}

	function putBytes(bytes) {
		const ptr = exports.gler_input(bytes.length);
		new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
		return bytes.length;
	}

	controller = {
		run(command) {
			if (!exports) throw new Error("gler: no app is running");
			if (!exports.gler_run) throw new Error("gler: this build has no command bridge (GLER_TOOLING=false)");
			flush();
			const n = exports.gler_run(put(command));
			if (n === 0) throw new Error("gler: no app is running");
			const ptr = exports.gler_reply();
			return JSON.parse(decoder.decode(new Uint8Array(memory.buffer, ptr, n)));
		},
		// Animation frames the page has run (an idle page runs none).
		get frames() {
			return frames;
		},
		// For tests: how the window draws ("pending", "gpu" or "cpu"), whether
		// the canvas shows its current frame, how many WebGPU devices it lost
		// and how many frames it drew with WebGPU; `lose` takes its device away first, as a crashed GPU process
		// does (it starts WebGPU again, or draws on the CPU: web.odin).
		gpu(lose = false) {
			if (!exports?.gler_gpu_probe) throw new Error("gler: no app is running, or no tooling in this build");
			const v = exports.gler_gpu_probe(lose);
			return { backend: ["pending", "gpu", "cpu"][v & 3], shown: (v & 4) !== 0, losses: v >> 3, frames: exports.gler_gpu_frames() };
		},
		// For tests: the audio graph (null: the app asked for no sound, or the
		// page has had no gesture yet): the context's state and rate and what
		// its callbacks rendered (frames, and how many were not silent).
		audio() {
			return audio ? { state: audio.ctx.state, rate: audio.ctx.sampleRate, ...audioStats } : null;
		},
		destroy,
	};
	window.gler = controller;
	runGler.live.push(controller);

	// Ends the app and takes everything the script added off the page (the
	// header has the list). A second call does nothing; one after the app
	// quit (or a start that failed) only cleans the page.
	function destroy() {
		if (destroyed) return;
		destroyed = true;
		if (exports) {
			const e = exports;
			e.gler_shutdown(); // on_quit, the window (its listeners, WebGPU device and context, IME)
			e._end?.();
			exports = null;
		}
		abort.abort(); // the window's, document's and canvas's listeners
		cancelAnimationFrame(frameId);
		clearTimeout(timer);
		frameId = timer = 0;
		held = null;
		touchId = null;
		resized?.disconnect();
		audioClose();
		ime.blur();
		announceTimers.forEach(clearTimeout);
		for (const el of [area, secret, mirror, announcer]) el.remove();
		document.adoptedStyleSheets = document.adoptedStyleSheets.filter((s) => s !== sheet);
		// The canvas goes back to what the page gave: no styles of Gler's, and
		// a copy of it in its place, as a canvas keeps for good the context
		// (WebGPU or 2D) it was first asked for.
		if (canvas?.isConnected) {
			for (const name of ["touch-action", "cursor", "min-width", "min-height"]) canvas.style.removeProperty(name);
			canvas.replaceWith(canvas.cloneNode(false));
		}
		const at = runGler.live.indexOf(controller);
		if (at >= 0) runGler.live.splice(at, 1);
		// window.gler is the latest of the apps still running.
		if (window.gler === controller) {
			if (runGler.live.length) window.gler = runGler.live.at(-1);
			else delete window.gler;
		}
	}

	// The system clipboard reaches the page through paste events (what the
	// user pasted, with the permission model of the browser), and Gler's
	// copy and cut through copy and cut events: the browser's Edit menu and
	// the Ctrl+C that web_key_down leaves alone come here, and the text goes
	// into the event's clipboardData, which needs no permission or secure
	// context (navigator.clipboard does). gler_copy runs the app's copy or
	// cut and returns its text's length (-1: nothing was copied: the event
	// is the browser's).
	document.addEventListener("paste", (e) => {
		if (!exports || !ours(e.target)) return; // the app quit; the page's own input
		e.preventDefault();
		flush();
		const text = e.clipboardData?.getData("text") ?? "";
		const image = text ? null : [...(e.clipboardData?.files ?? [])].find((f) => f.type === "image/png");
		if (image) image.arrayBuffer().then((data) => { if (exports) exports.gler_paste_image(putBytes(new Uint8Array(data))); });
		else {
			// (Both at once: the second `put` would take the first one's place.)
			const plain = encoder.encode(text), html = encoder.encode(text ? e.clipboardData?.getData("text/html") ?? "" : "");
			const both = new Uint8Array(plain.length + html.length);
			both.set(plain);
			both.set(html, plain.length);
			putBytes(both);
			exports.gler_paste(plain.length, html.length);
		}
	}, { signal });
	for (const type of ["copy", "cut"]) {
		document.addEventListener(type, (e) => {
			if (!exports || !ours(e.target)) return;
			flush();
			const n = exports.gler_copy(type === "cut");
			if (n < 0) return;
			e.clipboardData?.setData("text/plain", decoder.decode(new Uint8Array(memory.buffer, exports.gler_input(n), n)));
			const h = exports.gler_copied_html();
			if (h > 0) e.clipboardData?.setData("text/html", decoder.decode(new Uint8Array(memory.buffer, exports.gler_input(h), h)));
			e.preventDefault();
		}, { signal });
	}

	// The canvas's drawing buffer and Gler's size follow its CSS box and the
	// device pixel ratio (gler_resized, which is window_sync_size). The window's
	// resize event covers only some changes: a container that changes size
	// (flex or grid layout, a sidebar) and a move to a monitor with another
	// ratio fire none. A ResizeObserver on the canvas (gler_canvas) covers the
	// first; matchMedia names the current ratio, so its listener fires once when
	// the ratio changes and is armed again for the new one.
	let ratio = null;
	function watchRatio() {
		ratio?.removeEventListener("change", onRatio);
		ratio = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`);
		ratio.addEventListener("change", onRatio, { signal });
	}
	function onRatio() {
		watchRatio();
		exports?.gler_resized(); // (not once the app quit)
	}
	watchRatio();

	// Typed and composed text. A composition shows as the field's preedit
	// until it ends; then (and for plain typing) the text is typed in. The
	// textarea holds the field's text (restore): edits that are not typing
	// (a replacement, a soft keyboard's deletion, assistive technology
	// setting the value) give the field the textarea's text and caret
	// (Gler replaces only the part that differs). After each, the textarea
	// goes back to what Gler has (the exports bring the mirror up to date).
	// (None of them reach the module once the app quit: `exports` is null.)
	// Both elements (area, secret) take them: whichever is in use.
	for (const el of [area, secret]) {
		el.addEventListener("compositionstart", () => {
			composing = true;
			compositionStart = ime.selectionStart;
			// (What it takes the place of is selected here; where Gler has the same
			// selected it needs no telling.)
			const from = ime.selectionStart, to = ime.selectionEnd;
			const same = !field || (from === Math.min(field.anchor, field.caret) && to === Math.max(field.anchor, field.caret));
			const bytes = (at) => encoder.encode(ime.value.slice(0, at)).length;
			exports?.gler_compose_start(same ? 0 : bytes(from), same ? 0 : bytes(to)); // its commit goes to this field only
		});
		el.addEventListener("compositionupdate", (e) => {
			if (!exports) return;
			const text = e.data ?? "";
			// The IME's cursor in the composition, as a UTF-8 byte offset.
			const at = Math.max(0, Math.min(ime.selectionEnd - compositionStart, text.length));
			exports.gler_preedit(put(text), encoder.encode(text.slice(0, at)).length);
		});
		el.addEventListener("compositionend", (e) => {
			composing = false;
			if (!exports) return;
			flush();
			// Into the field the composition began in, if it kept focus.
			exports.gler_commit(put(e.data ?? ""));
			// What moved while the composition lasted (focus to another field, a
			// dialog opening) left the textarea where it was: it goes where it
			// belongs now.
			// A composition ends this way when the field's part of the mirror
			// went inert under the textarea (a dialog opened over it): the
			// browser takes the focus away right after this event, wherever the
			// textarea went, so it takes the focus back after that.
			const losing = document.activeElement === ime && ime.parentElement.closest("[inert]") !== null;
			if (field) speak(field);
			else if (ime.parentNode !== mirror) mirror.appendChild(ime);
			if (losing) {
				ime.addEventListener("blur", () => {
					if (field && imeActive && engaged) ime.focus({ preventScroll: true });
				}, { once: true });
			}
		});
		el.addEventListener("input", (e) => {
			if (composing || e.isComposing || !field || !exports) return;
			flush();
			if (e.inputType === "insertText") {
				if (e.data) exports.gler_text(put(e.data));
			} else if (!/Composition/.test(e.inputType ?? "") && ime.value !== field.value) {
				// (A password field's text is its mask, with the change made in
				// it: Gler finds which graphemes it covers.)
				const caret = ime.selectionDirection === "backward" ? ime.selectionStart : ime.selectionEnd;
				exports.gler_a11y_set_text(field.i, field.g, put(ime.value), encoder.encode(ime.value.slice(0, caret)).length);
			}
			restore();
		});
	}

	// The Menu key (or Shift+F10) on a focused element of the mirror is the
	// app's Context_Menu event (web_key_down), not the browser's menu.
	mirror.addEventListener("contextmenu", (e) => e.preventDefault());
	// What screen readers do on the mirror. A click (their activation) on an
	// element activates its node, or focuses it if it does not take that:
	// the nearest node up the tree that takes either.
	mirror.addEventListener("click", (e) => {
		if (e.target === ime || !exports) return;
		flush();
		for (let el = e.target; el && el !== mirror; el = el.parentElement) {
			const n = el.gler;
			if (n && (exports.gler_a11y_do(n.i, n.g, ACTIVATE) || exports.gler_a11y_do(n.i, n.g, FOCUS))) break;
		}
	});
	// Focus moving into an element (not by Gler, see moveFocus) focuses its
	// node.
	mirror.addEventListener("focusin", (e) => {
		if (applying || e.target === ime || !exports) return;
		const n = e.target.gler;
		if (n && n !== focused) exports.gler_a11y_do(n.i, n.g, FOCUS);
	});
	// A slider's value set on its <input type=range>; it shows Gler's after.
	mirror.addEventListener("input", (e) => {
		const n = e.target.gler;
		if (n?.role !== SLIDER || !exports) return;
		flush();
		exports.gler_a11y_set_value(n.i, n.g, e.target.valueAsNumber);
		e.target.value = n.now;
	});

	return controller;
}
