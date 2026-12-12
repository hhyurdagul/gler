// Loads a Skald app built for js_wasm32 onto its <canvas> (id "skald", or the
// app's Config.canvas: the app names it when it opens its window) and adds
// window.skald.run(command): runs a command (click #inc, tree, screenshot
// shot, ...) like the desktop control socket and returns its JSON reply as an
// object. Needs odin.js and wgpu.js (copied next to it by `make web`).
async function runSkald(wasmPath) {
	const memory = new WebAssembly.Memory({ initial: 256, maximum: 16384 }); // 16 MiB, grows to 1 GiB
	const mem = new odin.WasmMemoryInterface();
	mem.setMemory(memory);
	const wgpu = new odin.WebGPUInterface(mem);
	const encoder = new TextEncoder();
	const decoder = new TextDecoder();
	// matchMedia lists for skald_media_prefs, made once.
	const queries = [
		"(prefers-color-scheme: dark)", "(prefers-reduced-motion: reduce)",
		"(prefers-reduced-transparency: reduce)", "(prefers-contrast: more)",
		"(prefers-contrast: less)", "(forced-colors: active)", "(hover: none)",
		"(pointer: coarse)", "(pointer: none)",
	].map((q) => window.matchMedia(q));
	// The IME textarea: transparent, at the focused field's caret, focused
	// while a field is (skald_ime). Typing, compositions, dead keys and emoji
	// pickers reach it; its text goes to the field (skald_text, skald_preedit).
	// While a field is focused it also speaks for it to screen readers: the
	// field's role, name, text and selection (see speak).
	const ime = document.createElement("textarea");
	ime.setAttribute("autocomplete", "off");
	ime.setAttribute("autocapitalize", "off");
	ime.setAttribute("spellcheck", "false");
	ime.setAttribute("aria-hidden", "true");
	Object.assign(ime.style, {
		position: "fixed", opacity: "0", padding: "0", border: "0", margin: "0", outline: "none",
		resize: "none", overflow: "hidden", whiteSpace: "pre", caretColor: "transparent",
		width: "1px", height: "1px", left: "0px", top: "0px", pointerEvents: "none",
	});

	// The mirror DOM (a11y_web.odin): one element per node of Skald's
	// accessibility tree, nested as the tree is and each at its node's bounds,
	// for screen readers. The container lies over the canvas, scaled from
	// Skald's px to the canvas's CSS box (they match unless the page's CSS
	// transforms the canvas); its transform makes it the containing block of
	// the fixed elements inside, so each takes its bounds as they are, nested
	// or not. All of it is transparent and lets the mouse through to the
	// canvas, but nothing is display: none or visibility: hidden, which would
	// take it out of the page's accessibility tree. The IME textarea lives in
	// it, so its position is in Skald's px too.
	let canvas = null; // the app's canvas (skald_canvas)
	let exports = null; // the module's exports, once it has loaded
	const mirror = document.createElement("div");
	mirror.id = "skald-a11y";
	const sheet = document.createElement("style");
	sheet.textContent = "#skald-a11y { position: fixed; transform-origin: 0 0; opacity: 0; pointer-events: none; }\n"
		+ "#skald-a11y * { position: fixed; margin: 0; padding: 0; border: 0; box-sizing: border-box; appearance: none; overflow: visible; white-space: pre; font-size: 12px; }";
	document.head.appendChild(sheet);
	mirror.appendChild(ime);
	// ARIA roles by Skald's Role (a11y.odin, same order).
	const ROLES = [
		"application", "group", "none", "button", "textbox", "textbox", "checkbox", "switch", "radiogroup", "radio",
		"combobox", "option", "tablist", "tab", "tabpanel", "dialog", "list", "listitem", "img", "slider", "tooltip",
	];
	const WINDOW = 0, LABEL = 2, TEXT_FIELD = 4, TEXT_AREA = 5, CHECK_BOX = 6, SWITCH = 7, RADIO = 9, COMBO_BOX = 10,
		OPTION = 11, TAB = 13, SLIDER = 19;
	// A11y_States bits and A11y_Action values.
	const FOCUSABLE = 1, FOCUSED = 2, DISABLED = 4, CHECKED = 8, SELECTED = 16, EXPANDABLE = 32, EXPANDED = 64, MODAL = 128,
		INERT = 1024;
	const ACTIVATE = 0, FOCUS = 1;
	// The mirror's nodes by node index: {i, g (the node's gen), el, text (its
	// text node), role, states, name, description, value, bounds, now, min,
	// max, step, caret, anchor (UTF-16 offsets in value)}.
	const nodes = new Map();
	let size = [0, 0]; // Skald's window, in its px
	let applying = false; // the mirror is being written: focus moving in it is Skald's own doing
	let focused = null; // Skald's focused node
	let field = null; // the focused text field, which the IME textarea speaks for
	let composing = false;
	let compositionStart = 0; // where the composition starts in the textarea's text

	// Puts the container over the canvas.
	function place() {
		if (!canvas) return;
		const r = canvas.getBoundingClientRect();
		const w = size[0] || r.width, h = size[1] || r.height;
		Object.assign(mirror.style, {
			left: `${r.left}px`, top: `${r.top}px`, width: `${w}px`, height: `${h}px`,
			transform: `scale(${w > 0 ? r.width / w : 1}, ${h > 0 ? r.height / h : 1})`,
		});
	}
	window.addEventListener("resize", place);
	window.addEventListener("scroll", place, { capture: true, passive: true });

	// Whose keys and pastes these are. Skald's window listeners see every key
	// of the page, so a page that hosts the canvas next to its own inputs
	// would lose Backspace, Tab, arrows and paste there. Input is Skald's
	// when it targets the canvas, the mirror DOM (with the IME textarea) or,
	// with focus nowhere (the target is <body>), while Skald is the last
	// thing the user engaged: true at load, false once focus or a press went
	// to something else on the page, true again when it comes back.
	let engaged = true;
	const inside = (t) => t === canvas || (t instanceof Node && mirror.contains(t));
	const ours = (t) => inside(t) || ((t === document.body || t === document.documentElement) && engaged);
	// A press on the canvas is Skald's, so DOM focus must follow: the canvas's
	// mousedown is default-prevented (no focus change, no text selection),
	// which would leave it on the page's input, still taking the keys.
	// Focus goes to the IME textarea while a field is focused, else nowhere.
	let imeActive = false; // a field is focused (skald_ime)
	document.addEventListener("pointerdown", (e) => {
		engaged = inside(e.target);
		const a = document.activeElement;
		if (e.target === canvas && a && a !== document.body && !mirror.contains(a)) {
			a.blur();
			if (imeActive) ime.focus({ preventScroll: true });
		}
	}, true);
	document.addEventListener("focusin", (e) => { engaged = inside(e.target); }, true);
	// The last keydown's verdict, read by Skald's own handler (skald_key_ours)
	// that runs after this capturing one.
	let keyOurs = true;
	window.addEventListener("keydown", (e) => { keyOurs = ours(e.target); }, true);
	// Where the last wheel event happened (client px), for skald_wheel_at:
	// odin.js hands the module a wheel event's deltas but not its position.
	// This capturing listener runs before Skald's own, on the canvas.
	let wheelAt = [0, 0];
	window.addEventListener("wheel", (e) => { wheelAt = [e.clientX, e.clientY]; }, { capture: true, passive: true });
	// An error the page should show (the window cannot draw): the app's
	// canvas stays blank otherwise. It goes in the element #error, the one a
	// page keeps for load errors (index.html), made here when there is none.
	function showError(text) {
		let pre = document.getElementById("error");
		if (!pre) {
			pre = document.createElement("pre");
			pre.id = "error";
			Object.assign(pre.style, {
				position: "fixed", inset: "0", margin: "0", padding: "24px", color: "#f88",
				font: "14px monospace", whiteSpace: "pre-wrap", pointerEvents: "none",
			});
			document.body.appendChild(pre);
		}
		pre.textContent = text;
	}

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
		let focus = focused;
		applying = true;
		try {
			while (o < len) {
				const op = view.getUint8(o++);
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
				o += 3;
				e.bounds = [f32(), f32(), f32(), f32()];
				e.now = f64(); e.min = f64(); e.max = f64(); e.step = f64();
				const caret = i32(), anchor = i32();
				e.name = decoder.decode(utf8());
				e.description = decoder.decode(utf8());
				const value = utf8();
				e.value = decoder.decode(value);
				// The byte offsets are the app's: kept within the value.
				e.caret = decoder.decode(value.subarray(0, Math.max(0, Math.min(caret, value.length)))).length;
				e.anchor = decoder.decode(value.subarray(0, Math.max(0, Math.min(anchor, value.length)))).length;
				if (role !== e.role) make(e, role);
				show(e);
				if (e.states & FOCUSED) focus = e;
				else if (focus === e) focus = null;
				const n = i32();
				if (n < 0) continue;
				const kids = new Array(n);
				for (let k = 0; k < n; k++) kids[k] = [u32(), u32()];
				lists.push([e, kids]);
			}
			for (const [e, kids] of lists) order(e, kids);
			// Moving an element blurs it: focus goes back where it was.
			if (active !== document.activeElement && active?.isConnected && mirror.contains(active)) active.focus({ preventScroll: true });
			if (focus !== focused) moveFocus(focus);
			else if (field) speak(field);
		} finally {
			applying = false;
		}
		place();
	}

	// Gives `e` the element its role takes (a slider's is an
	// <input type=range>, whose value assistive technology can set).
	function make(e, role) {
		e.role = role;
		if (role === WINDOW) {
			e.el = mirror;
			mirror.skald = e;
			return;
		}
		const tag = role === SLIDER ? "INPUT" : "DIV";
		if (e.el?.tagName === tag) return;
		const el = document.createElement(tag);
		if (tag === "INPUT") el.type = "range";
		el.skald = e;
		if (e.el) {
			if (e.text) e.text.remove();
			e.text = null;
			el.append(...e.el.childNodes);
			e.el.replaceWith(el);
		}
		e.el = el;
	}

	// Writes `e`'s role, name, states, value and bounds into its element.
	function show(e) {
		const el = e.el, role = e.role, s = e.states;
		attr(el, "role", ROLES[role]);
		attr(el, "aria-label", role !== LABEL && e.name ? e.name : null);
		attr(el, "aria-description", e.description || null);
		attr(el, "aria-disabled", s & DISABLED ? "true" : null);
		attr(el, "aria-checked", role === CHECK_BOX || role === SWITCH || role === RADIO ? String(!!(s & CHECKED)) : null);
		attr(el, "aria-selected", role === TAB || role === OPTION ? String(!!(s & SELECTED)) : null);
		attr(el, "aria-expanded", s & EXPANDABLE ? String(!!(s & EXPANDED)) : null);
		attr(el, "aria-haspopup", role === COMBO_BOX ? "listbox" : null);
		attr(el, "aria-modal", s & MODAL ? "true" : null);
		attr(el, "aria-multiline", role === TEXT_AREA ? "true" : null);
		if (role === WINDOW) {
			size = [e.bounds[2], e.bounds[3]];
			return;
		}
		// A slider's <input> is focusable of itself: kept out of the page's
		// Tab order (Skald's own keys move focus) and off while disabled.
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
			// A label's text, a field's or a combo box's value: the content
			// screen readers read.
			const text = role === LABEL ? e.name : role === TEXT_FIELD || role === TEXT_AREA || role === COMBO_BOX ? e.value : "";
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

	// Skald's focus moved to `e` (null: none). DOM focus follows to its
	// element, which takes no keys itself: they reach Skald's listener on the
	// window. A text field keeps the IME textarea focused (skald_ime): the
	// textarea speaks for it instead.
	function moveFocus(e) {
		focused = e;
		if (field && field !== e) {
			attr(field.el, "aria-hidden", null);
			for (const name of ["role", "aria-label", "aria-description", "aria-multiline"]) attr(ime, name, null);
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
		} else if (e.role === TEXT_FIELD || e.role === TEXT_AREA) {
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
		attr(ime, "role", "textbox");
		attr(ime, "aria-label", e.name || null);
		attr(ime, "aria-description", e.description || null);
		attr(ime, "aria-multiline", String(e.role === TEXT_AREA));
		if (composing) return; // moving or rewriting the textarea would end it
		if (e.el.nextSibling !== ime) e.el.after(ime); // which blurs it
		// The textarea has the focus whenever Skald wants it to (skald_ime said
		// so) and the user is with Skald: moving it blurred it, and so did a
		// subtree going inert under it (a dialog opened over the field's page);
		// it may also come before skald_ime has said so.
		if (imeActive && engaged && document.activeElement !== ime) ime.focus({ preventScroll: true });
		restore();
	}

	// Puts the focused field's text and selection (as Skald has them) in the
	// IME textarea.
	function restore() {
		if (!field || composing) return;
		if (ime.value !== field.value) ime.value = field.value;
		const a = field.anchor, c = field.caret;
		ime.setSelectionRange(Math.min(a, c), Math.max(a, c), c < a ? "backward" : "forward");
	}

	const imports = {
		wgpu: wgpu.getInterface(),
		skald: {
			skald_clipboard_write: (ptr, len) => {
				navigator.clipboard?.writeText(mem.loadString(ptr, len)).catch(() => {});
			},
			skald_media_prefs: () => queries.reduce((bits, q, i) => (q.matches ? bits | (1 << i) : bits), 0),
			skald_ime: (active, x, y, w, h, caret) => {
				imeActive = active;
				if (!active) {
					ime.blur();
					ime.value = "";
					return;
				}
				Object.assign(ime.style, { left: `${x + caret}px`, top: `${y}px`, height: `${h}px`, fontSize: `${Math.max(h * 0.8, 1)}px` });
				if (document.activeElement !== ime) ime.focus({ preventScroll: true });
			},
			skald_a11y: apply,
			// The app opens its window on the canvas with this id: the mirror
			// goes after it, and it is watched for CSS size changes (below). A
			// page without it fails the load.
			skald_canvas: (ptr, len) => {
				const id = mem.loadString(ptr, len);
				canvas = document.getElementById(id);
				if (!(canvas instanceof HTMLCanvasElement)) throw new Error(`skald: the page has no <canvas id="${id}">`);
				canvas.after(mirror);
				place();
				new ResizeObserver(() => exports?.skald_resized()).observe(canvas);
			},
			skald_key_ours: () => keyOurs,
			skald_wheel_at: (ptr) => {
				const v = new DataView(memory.buffer, ptr, 16);
				v.setFloat64(0, wheelAt[0], true);
				v.setFloat64(8, wheelAt[1], true);
			},
			skald_is_mac: () => /Mac|iPhone|iPad|iPod/i.test(navigator.userAgentData?.platform ?? navigator.platform ?? ""),
			skald_failed: (ptr, len) => showError(mem.loadString(ptr, len)),
		},
	};
	// requestAdapter resolves null when the browser has WebGPU but no usable
	// adapter (a blocklisted GPU, no driver), which wgpu.js hands to the module
	// as a success: nothing would ever draw or say why. Asked here first, the
	// page says so. (A device that is refused later reaches the module as an
	// error: skald_failed.)
	const adapter = await navigator.gpu?.requestAdapter().catch(() => null);
	if (!adapter) {
		const reason = "No WebGPU adapter: this browser or machine cannot run the app.";
		showError(reason);
		throw new Error(reason);
	}
	await odin.runWasm(wasmPath, null, imports, mem, 4);
	exports = mem.exports;

	// Copies `text` into the module's input buffer; returns its length.
	function put(text) {
		const bytes = encoder.encode(text);
		const ptr = exports.skald_input(bytes.length);
		new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
		return bytes.length;
	}

	window.skald = {
		run(command) {
			const n = exports.skald_run(put(command));
			if (n === 0) throw new Error("skald: no app is running");
			const ptr = exports.skald_reply();
			return JSON.parse(decoder.decode(new Uint8Array(memory.buffer, ptr, n)));
		},
	};

	// The system clipboard reaches the page only through paste events.
	document.addEventListener("paste", (e) => {
		if (!ours(e.target)) return; // the page's own input
		e.preventDefault();
		exports.skald_paste(put(e.clipboardData?.getData("text") ?? ""));
	});

	// The canvas's drawing buffer and Skald's size follow its CSS box and the
	// device pixel ratio (skald_resized, which is window_sync_size). The window's
	// resize event covers only some changes: a container that changes size
	// (flex or grid layout, a sidebar) and a move to a monitor with another
	// ratio fire none. A ResizeObserver on the canvas (skald_canvas) covers the
	// first; matchMedia names the current ratio, so its listener fires once when
	// the ratio changes and is armed again for the new one.
	let ratio = null;
	function watchRatio() {
		ratio?.removeEventListener("change", onRatio);
		ratio = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`);
		ratio.addEventListener("change", onRatio);
	}
	function onRatio() {
		watchRatio();
		exports.skald_resized();
	}
	watchRatio();

	// Typed and composed text. A composition shows as the field's preedit
	// until it ends; then (and for plain typing) the text is typed in. The
	// textarea holds the field's text (restore): edits that are not typing
	// (a replacement, a soft keyboard's deletion, assistive technology
	// setting the value) give the field the textarea's text and caret
	// (Skald replaces only the part that differs). After each, the textarea
	// goes back to what Skald has (the exports bring the mirror up to date).
	ime.addEventListener("compositionstart", () => {
		composing = true;
		compositionStart = ime.selectionStart;
	});
	ime.addEventListener("compositionupdate", (e) => {
		const text = e.data ?? "";
		// The IME's cursor in the composition, as a UTF-8 byte offset.
		const at = Math.max(0, Math.min(ime.selectionEnd - compositionStart, text.length));
		exports.skald_preedit(put(text), encoder.encode(text.slice(0, at)).length);
	});
	ime.addEventListener("compositionend", (e) => {
		composing = false;
		exports.skald_preedit(put(""), -1);
		if (e.data) exports.skald_text(put(e.data));
		// What moved while the composition lasted (focus to another field, a
		// dialog opening) left the textarea where it was: it goes where it
		// belongs now.
		if (field) speak(field);
		else if (ime.parentNode !== mirror) mirror.appendChild(ime);
	});
	ime.addEventListener("input", (e) => {
		if (composing || e.isComposing || !field) return;
		if (e.inputType === "insertText") {
			if (e.data) exports.skald_text(put(e.data));
		} else if (!/Composition/.test(e.inputType ?? "") && ime.value !== field.value) {
			const caret = ime.selectionDirection === "backward" ? ime.selectionStart : ime.selectionEnd;
			exports.skald_a11y_set_text(field.i, field.g, put(ime.value), encoder.encode(ime.value.slice(0, caret)).length);
		}
		restore();
	});

	// What screen readers do on the mirror. A click (their activation) on an
	// element activates its node, or focuses it if it does not take that:
	// the nearest node up the tree that takes either.
	mirror.addEventListener("click", (e) => {
		if (e.target === ime) return;
		for (let el = e.target; el && el !== mirror; el = el.parentElement) {
			const n = el.skald;
			if (n && (exports.skald_a11y_do(n.i, n.g, ACTIVATE) || exports.skald_a11y_do(n.i, n.g, FOCUS))) break;
		}
	});
	// Focus moving into an element (not by Skald, see moveFocus) focuses its
	// node.
	mirror.addEventListener("focusin", (e) => {
		if (applying || e.target === ime) return;
		const n = e.target.skald;
		if (n && n !== focused) exports.skald_a11y_do(n.i, n.g, FOCUS);
	});
	// A slider's value set on its <input type=range>; it shows Skald's after.
	mirror.addEventListener("input", (e) => {
		const n = e.target.skald;
		if (n?.role !== SLIDER) return;
		exports.skald_a11y_set_value(n.i, n.g, e.target.valueAsNumber);
		e.target.value = n.now;
	});
}
