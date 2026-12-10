// Loads a Skald app built for js_wasm32 onto <canvas id="skald"> and adds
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
	document.body.appendChild(ime);
	const imports = {
		wgpu: wgpu.getInterface(),
		skald: {
			skald_clipboard_write: (ptr, len) => {
				navigator.clipboard?.writeText(mem.loadString(ptr, len)).catch(() => {});
			},
			skald_media_prefs: () => queries.reduce((bits, q, i) => (q.matches ? bits | (1 << i) : bits), 0),
			skald_ime: (active, x, y, w, h, caret) => {
				if (!active) {
					ime.blur();
					ime.value = "";
					return;
				}
				const r = document.getElementById("skald").getBoundingClientRect();
				Object.assign(ime.style, { left: `${r.left + x + caret}px`, top: `${r.top + y}px`, height: `${h}px`, fontSize: `${Math.max(h * 0.8, 1)}px` });
				if (document.activeElement !== ime) ime.focus({ preventScroll: true });
			},
		},
	};
	await odin.runWasm(wasmPath, null, imports, mem, 4);
	const exports = mem.exports;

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
		e.preventDefault();
		exports.skald_paste(put(e.clipboardData?.getData("text") ?? ""));
	});

	// Typed and composed text. A composition shows as the field's preedit
	// until it ends; then (and for plain typing) the text is typed in.
	let composing = false;
	ime.addEventListener("compositionstart", () => { composing = true; });
	ime.addEventListener("compositionupdate", (e) => {
		const text = e.data ?? "";
		// The IME's cursor in the composition, as a UTF-8 byte offset.
		const at = Math.max(0, Math.min(ime.selectionEnd - (ime.value.length - text.length), text.length));
		exports.skald_preedit(put(text), encoder.encode(text.slice(0, at)).length);
	});
	ime.addEventListener("compositionend", (e) => {
		composing = false;
		exports.skald_preedit(put(""), -1);
		if (e.data) exports.skald_text(put(e.data));
		ime.value = "";
	});
	ime.addEventListener("input", (e) => {
		if (composing || e.isComposing) return;
		if (e.inputType === "insertText" || e.inputType === "insertReplacementText") {
			const text = e.data ?? ime.value;
			if (text) exports.skald_text(put(text));
		}
		ime.value = "";
	});
}
