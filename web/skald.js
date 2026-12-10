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
	const imports = {
		wgpu: wgpu.getInterface(),
		skald: {
			skald_clipboard_write: (ptr, len) => {
				navigator.clipboard?.writeText(mem.loadString(ptr, len)).catch(() => {});
			},
			skald_media_prefs: () => queries.reduce((bits, q, i) => (q.matches ? bits | (1 << i) : bits), 0),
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
}
