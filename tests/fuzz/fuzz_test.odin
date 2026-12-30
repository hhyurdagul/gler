// Fuzzing: `make fuzz` (FUZZ_SECONDS per worker, FUZZ_SEED). Every worker
// builds a UI holding each kind of widget, gives it generated stylesheets or
// commands files, and drives it (pointer, wheel, keys, typing, clock steps,
// CPU renders, snapshots); the font workers mutate Inter and WOFF and
// WOFF2 files, or the fonts FUZZ_FONTS lists; the image workers PNG, WebP
// and JPEG files; the SVG workers the SVG fixtures of tests/data/svg. A
// crash or hang leaves the input that caused it in $FUZZ_DIR (the
// Makefile's: build/fuzz/), else $TMPDIR/gler-fuzz/; replay one with
// `FUZZ_REPRO=FILE make fuzz-repro` (FUZZ_RICH=1 for the workers whose tree
// has mixed-script text: those with an index ending in 3, 7 or 11).
package gler_fuzz

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "../../gler"
import _ "../../gler/formats/jpeg"
import svg "../../gler/formats/svg"
import _ "../../gler/formats/webp"
import _ "../../gler/formats/woff"
import _ "../../gler/formats/woff2"
import raster "../../gler/raster"

FUZZ_SEED :: #config(FUZZ_SEED, 1)
FUZZ_SECONDS :: #config(FUZZ_SECONDS, 30)

Msg :: enum {
	A,
	B,
}

Rng :: struct {
	s: u64,
}

rnd :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

pick :: proc(r: ^Rng, n: int) -> int {
	if n <= 0 do return 0
	return int(rnd(r) % u64(n))
}

seeded :: proc(k: int, salt: u64) -> Rng {
	seed := u64(FUZZ_SEED)
	return Rng{seed * 0x9E3779B97F4A7C15 + u64(k) * 0xD1B54A32D192ED03 + salt}
}

// Real stylesheets: the examples' and the ones inside the tests.
Corpus :: struct {
	sheets: [dynamic]string,
	blocks: [dynamic]string, // their declaration blocks
}

load_corpus :: proc(c: ^Corpus) {
	dirs := [?][]runtime.Load_Directory_File {
		#load_directory("../../examples/counter"),
		#load_directory("../../examples/todo"),
		#load_directory("../../examples/widgets"),
		#load_directory("../../examples/music"),
		#load_directory(".."),
	}
	for files in dirs do for f in files {
		src := string(f.data)
		if strings.has_suffix(f.name, ".css") {
			append(&c.sheets, src)
			continue
		}
		if !strings.has_suffix(f.name, "_test.odin") do continue
		// The raw strings in a test file that look like CSS.
		rest := src
		for {
			a := strings.index_byte(rest, '`')
			if a < 0 do break
			b := strings.index_byte(rest[a + 1:], '`')
			if b < 0 do break
			s := rest[a + 1:][:b]
			rest = rest[a + 1 + b + 1:]
			if strings.contains(s, "{") && strings.contains(s, ":") do append(&c.sheets, s)
		}
	}
	for s in c.sheets {
		open := -1
		for i in 0 ..< len(s) {
			if s[i] == '{' {
				open = i
			} else if s[i] == '}' {
				if open >= 0 && i - open > 3 do append(&c.blocks, s[open + 1:i])
				open = -1
			}
		}
	}
}

SELECTORS := [?]string{":root", "#root", ".a", ".b", ".row", ".label", "button", "text", "input", "textarea", "col", "row", "*", "#box", "#inner", "#list", "#t1", "#t2", "#b1", "#i1", "#ta", "#d1", "#s1", "#c1", "#rg", "#tabs", "#ck", "#img", ".row > *", ".a .b", "#box > .inner", "col:nth-child(2n+1)", "row:first-child", "*:last-child", ".row:hover", "button:active", "input:focus", "#root::before", "#box::after", "#t1::before", ".row:not(.b)", ":root:has(.b)", ".a + .b", ".a ~ *", "#list > *", "slider", "dropdown", "checkbox", "#b1:focus-visible", "*:nth-of-type(2)", "#t1::selection", "#i1::placeholder", "dialog", "#root > *"}

TOKENS := [?]string{"{", "}", "(", ")", ";", ":", "\"", "'", "/*", "*/", "\\", "@media ", "@media (min-width: 1px) {", "@keyframes k {", "@container (min-width: 0) {", "@layer a.b {", "@layer a, b;", "@layer {", "@container c (width > 1px) {", "container: c / inline-size", "container-type: size", "@supports (display: grid) {", "@font-face {", "calc(", "currentcolor", "color-mix(in srgb, currentcolor, ", "rgb(from currentcolor ", "min(", "max(", "clamp(", "calc(100% - ", "min(50%, ", "clamp(1px, ", "rgb(from ", "oklch(from ", "oklch(from #123456 l c h / alpha)", " r g b ", "calc(r * ", " alpha ", " * ", " + ", " - ", "pi", "var(--x", "var(--x)", "--x: ", "!important", ",", "0", "-", "1e9999", "9999999999999999999999px", "%", "#", "\x00", "\xff", "\xf0\x9f", ":nth-child(", ":has(", ":not(", ":is(", ">", "+", "~", "url(", "url(\"x.png\")", "repeat(", "repeat(1000000, 1px)", "repeat(auto-fill, ", "minmax(", "-0", "nan", "infinity", "calc(1px / 0)", "calc(infinity * 1px)", "inherit", "initial", "unset", "auto", "none", "1fr", "100%", "-100%", "1e-30px", "span 100000", "-1", "rotate(", "blur(100000px)", "blur(", "polygon(", "path(\"M 0 0 A", "linear-gradient(", "conic-gradient(", "radial-gradient(", "rgb(", "hsl(", "color-mix(in oklch,", " / ", "from ", "to ", "counter(", "counters(", "attr(", "\"\\", "\n", " ", "em", "rem", "vw", "ch", "deg", "s", "ms", "infinite", "0s", "-1s", "cubic-bezier(", "steps(0)", "steps(", "span", "[", "]", "[a]", "::before", "::after", "&", "|", "^", "$", "=", "U+", "<!--", "-->", "e", "E+", ".5.5", "+.", "--", "---", "#12", "#1234567", "#gg"}

NUMS := [?]string{"0", "-1", "1e9", "99999999", "0.0001", "-0", "1e-9", "1e40", "999999999999999999999", "65536", "-32768", "2147483648", "0.5", "1000000", "3000", "7", "1.5"}

BYTES := [?]u8{0, 0xff, 0x80, '{', '}', '(', ')', ';', ':', '"', '\'', '\\', '/', '*', '\n', ' ', '-', '.', '#', '@', '%', ',', '!'}

// One random edit: cut the end, delete a span, insert a token, duplicate a
// span, replace a number, or overwrite a byte.
mutate :: proc(r: ^Rng, b: ^[dynamic]u8) {
	n := len(b)
	switch pick(r, 7) {
	case 0:
		if n > 0 do resize(b, pick(r, n))
	case 1:
		if n > 1 {
			a := pick(r, n)
			remove_range(b, a, a + min(1 + pick(r, 24), n - a))
		}
	case 2, 3:
		inject_at(b, pick(r, n + 1), TOKENS[pick(r, len(TOKENS))])
	case 4:
		if n > 1 {
			a := pick(r, n)
			span := strings.clone(string(b[a:a + min(1 + pick(r, 40), n - a)]), context.temp_allocator)
			inject_at(b, pick(r, n + 1), span)
		}
	case 5:
		for i in pick(r, max(n, 1)) ..< n {
			if b[i] < '0' || b[i] > '9' do continue
			j := i
			for j < n && ((b[j] >= '0' && b[j] <= '9') || b[j] == '.') do j += 1
			remove_range(b, i, j)
			inject_at(b, i, NUMS[pick(r, len(NUMS))])
			break
		}
	case 6:
		if n > 0 do b[pick(r, n)] = BYTES[pick(r, len(BYTES))]
	}
}

// Mode 0: real declaration blocks under selectors that match the tree.
// 1: a whole real stylesheet, mutated. 2: mode 0, mutated.
gen_css :: proc(r: ^Rng, c: ^Corpus, mode: int) -> [dynamic]u8 {
	buf := make([dynamic]u8)
	if mode == 1 {
		append(&buf, c.sheets[pick(r, len(c.sheets))])
		for _ in 0 ..< 1 + pick(r, 4) do mutate(r, &buf)
		return buf
	}
	for _ in 0 ..< 2 + pick(r, 8) {
		append(&buf, SELECTORS[pick(r, len(SELECTORS))])
		if pick(r, 5) == 0 {
			append(&buf, ", ")
			append(&buf, SELECTORS[pick(r, len(SELECTORS))])
		}
		append(&buf, " {")
		append(&buf, c.blocks[pick(r, len(c.blocks))])
		if pick(r, 3) == 0 {
			append(&buf, ";")
			append(&buf, c.blocks[pick(r, len(c.blocks))])
		}
		append(&buf, "}\n")
	}
	if mode == 2 do for _ in 0 ..< 1 + pick(r, 3) do mutate(r, &buf)
	return buf
}

build_tree :: proc(ui: ^gler.UI, rich: bool) {
	second := "mixed \u0645\u0631\u062d\u0628\u0627 \u05e9\u05dc\u05d5\u05dd \u65e5\u672c\u8a9e e\u0301" if rich else "second text"
	gler.mount(ui, gler.col(id = "root", class = "a", children = {
		gler.row(id = "r1", class = "row a", children = {
			gler.text("Hello world, this is a longer text\tthat wraps onto lines", id = "t1", class = "label"),
			gler.button("Go", Msg.A, id = "b1", class = "b"),
			gler.input("val", "ph", id = "i1"),
		}),
		gler.row(id = "r2", class = "row b", children = {
			gler.checkbox("Check", id = "c1"),
			gler.toggle("T", id = "tg"),
			gler.dropdown({"one", "two", "three"}, id = "d1"),
			gler.slider(id = "s1"),
			gler.textarea("multi\nline", id = "ta"),
		}),
		gler.radio_group({"x", "y"}, id = "rg"),
		gler.tabs({"T1", "T2"}, {gler.text("p1"), gler.text("p2")}, id = "tabs"),
		gler.list(50, 20, id = "list"),
		gler.col(id = "box", class = "box", children = {gler.col(id = "inner", class = "inner b"), gler.text(second, id = "t2")}),
		gler.clickable(gler.row(id = "ck", children = {gler.text("click")}), Msg.B),
		gler.image("nope.png", id = "img"),
		gler.para(id = "para", children = {gler.span("a ", id = "sp1"), gler.link("link", Msg.A, id = "lk"), gler.span(" end")}),
		gler.dialog(id = "dlg", children = {gler.button("OK", Msg.A, id = "ok", tooltip = "Close it"), gler.input(id = "di")}),
		gler.menu(id = "mn", items = {
			gler.menu_item("One", Msg.A),
			gler.menu_item("Two", Msg.B, disabled = true),
			gler.separator(),
			gler.submenu("More", id = "more", items = {gler.menu_item("Deep", Msg.A), gler.menu_item("Down", Msg.B)}),
		}),
		gler.popover(id = "pp", children = {gler.text("Pop"), gler.input(id = "pi"), gler.button("Done", Msg.B, id = "pd")}),
		gler.col(id = "moves", children = {gler.text("m1", class = "row"), gler.text("m2", class = "row b"), gler.text("m3", class = "row")}),
	}))
	gler.set_tooltip(ui, gler.find(ui, "b1"), "Go there")
	gler.set_labelled_by(ui, gler.find(ui, "i1"), gler.find(ui, "t1"))
}

// Fills the list rows the batch asks for.
fill :: proc(ui: ^gler.UI) {
	for ev in gler.poll(ui) do if ev.kind == .Fill && gler.is_valid(ui, ev.node) {
		gler.add(ui, ev.node, gler.text(fmt.tprintf("Item %d", ev.index)))
	}
}

// What an app does between its events, the `k`th time: a row comes, goes, moves or hides (with
// the stylesheet's `leave-animation` and the change animated, pictures and slides at any moment).
change_rows :: proc(ui: ^gler.UI, k: int) {
	box := gler.find(ui, "moves")
	first, any := gler.first_child(ui, box)
	switch k % 5 {
	case 0: if gler.child_count(ui, box) < 8 do gler.insert_at(ui, box, k % (gler.child_count(ui, box) + 1), gler.text(fmt.tprintf("m%d", k), class = "row"))
	case 1: if any do gler.remove(ui, first)
	case 2: if any do gler.move_node(ui, first, box)
	case 3: if any do gler.set_class(ui, first, "hidden", !gler.has_class(ui, first, "hidden"))
	case 4: if last, ok := gler.last_child(ui, box); ok do gler.move_node(ui, last, box, 0)
	}
}

// The same outside `wait` (driving the UI directly): the events are done.
fill_now :: proc(ui: ^gler.UI) {
	fill(ui)
	clear(&ui.events)
}

render :: proc(ui: ^gler.UI) {
	c := gler.render(ui)
	raster.destroy_canvas(&c)
}

// Every so often a stylesheet's frames also go through the GPU renderer
// (instances, passes, filters, the atlases), partial frames over whole ones
// on one session, where a machine has an adapter (CI: Lavapipe).
gpu_frames :: proc(ui: ^gler.UI) {
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	for _ in 0 ..< 2 {
		c, ok := gler.render_gpu(ui, session = &s)
		raster.destroy_canvas(&c)
		if !ok do return
		gler.pointer_move(ui, {120, 80})
		gler.step_clock(ui, 50)
		fill_now(ui)
	}
}

exercise :: proc(css: string, rich: bool, gpu := false) {
	ui := gler.create({size = {320, 240}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "fuzz.css", css)
	build_tree(ui, rich)
	gler.update(ui)
	fill_now(ui)
	gler.pointer_move(ui, {50, 20})
	gler.pointer_down(ui, {60, 20})
	gler.pointer_up(ui, {60, 20})
	gler.update(ui)
	gler.pointer_wheel(ui, {100, 150}, {0, 40})
	fill_now(ui)
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .Tab)
	gler.text_input(ui, "ab")
	gler.step_clock(ui, 600) // the tooltip shows
	gler.update(ui)
	render(ui)
	_ = gler.snapshot_text(ui, context.temp_allocator)
	_ = gler.explain(ui, gler.find(ui, "b1"), context.temp_allocator)
	_ = gler.a11y_tree(ui)
	_ = gler.check_usability(ui, {}, {}, context.temp_allocator)
	gler.open_dialog(ui, gler.find(ui, "dlg"))
	gler.key_down(ui, .Tab)
	gler.update(ui)
	render(ui)
	_ = gler.a11y_tree(ui)
	gler.key_down(ui, .Escape)
	// The menu at a point, its submenu by the pointer and the keys, then
	// a popover against a node, dismissed by a press outside it.
	gler.open_popover_at(ui, gler.find(ui, "mn"), {100, 100})
	gler.update(ui)
	more := gler.rect(ui, gler.find(ui, "more"))
	gler.pointer_move(ui, {more.x + more.w / 2, more.y + more.h / 2})
	gler.key_down(ui, .Right)
	gler.key_down(ui, .D)
	gler.update(ui)
	render(ui)
	_ = gler.a11y_tree(ui)
	gler.key_down(ui, .Left)
	gler.key_down(ui, .Enter)
	gler.open_popover(ui, gler.find(ui, "pp"), gler.find(ui, "b1"), .End)
	gler.update(ui)
	render(ui)
	gler.pointer_down(ui, {5, 235})
	gler.pointer_up(ui, {5, 235})
	gler.pointer_move(ui, {200, 120})
	gler.pointer_down(ui, {200, 120})
	gler.pointer_move(ui, {210, 160})
	gler.pointer_up(ui, {210, 160})
	gler.step_clock(ui, 700)
	fill_now(ui)
	render(ui)
	if gpu do gpu_frames(ui)
}

// $FUZZ_DIR (the Makefile sets build/fuzz, which outlives the dev shell's
// own TMPDIR), else $TMPDIR/gler-fuzz: the workers' current directory, so
// commands that write files at relative paths (`record FILE`, `screenshot
// NAME` past --out) write there and never among the sources. Every worker
// enters it (the same directory, so the process-wide change is harmless).
work_dir :: proc() -> string {
	dir := os.get_env("FUZZ_DIR", context.temp_allocator)
	if dir == "" {
		tmp := os.get_env("TMPDIR", context.temp_allocator)
		if tmp == "" do tmp = "/tmp"
		dir = fmt.tprintf("%s/gler-fuzz", strings.trim_right(tmp, "/"))
	}
	_ = os.make_directory_all(dir)
	return dir
}

enter_work_dir :: proc(t: ^testing.T) -> bool {
	err := os.change_directory(work_dir())
	return testing.expectf(t, err == nil, "cannot enter %s: %v", work_dir(), err)
}

// Where a worker keeps the input it is on: still there after a crash.
work_path :: proc(name: string) -> string {
	return fmt.aprintf("%s/%s-seed%d", work_dir(), name, FUZZ_SEED)
}

// The input a worker was longest on: logged with its time, and kept for
// fuzz-repro.
Slowest :: struct {
	path:  string,
	since: time.Tick, // when the worker took the one it is on
	took:  time.Duration,
}

start_input :: proc(s: ^Slowest, path: string, data: []u8) {
	take_input(path, data)
	s.since = time.tick_now()
}

end_input :: proc(s: ^Slowest, data: []u8) {
	took := time.tick_since(s.since)
	if took <= s.took do return
	s.took = took
	_ = os.write_entire_file(s.path, data)
}

run_css :: proc(t: ^testing.T, k: int, mode: int) {
	testing.set_fail_timeout(t, time.Duration(FUZZ_SECONDS + 60) * time.Second)
	if !enter_work_dir(t) do return
	c: Corpus
	load_corpus(&c)
	defer delete(c.sheets)
	defer delete(c.blocks)
	r := seeded(k, 1)
	path := work_path(fmt.tprintf("css%d.css", k))
	defer delete(path)
	slowest := Slowest{path = work_path(fmt.tprintf("slowest%d.css", k))}
	defer delete(slowest.path)
	start := time.tick_now()
	n := 0
	for time.tick_since(start) < time.Duration(FUZZ_SECONDS) * time.Second {
		buf := gen_css(&r, &c, mode)
		start_input(&slowest, path, buf[:])
		exercise(string(buf[:]), k % 4 == 3, gpu = n % 16 == 0)
		end_input(&slowest, buf[:])
		delete(buf)
		free_all(context.temp_allocator)
		n += 1
	}
	drop_input(path)
	log.infof("%d stylesheets, the slowest %v: %s", n, slowest.took, slowest.path)
}

@(test) fuzz_css_0 :: proc(t: ^testing.T) {run_css(t, 0, 0)}
@(test) fuzz_css_1 :: proc(t: ^testing.T) {run_css(t, 1, 0)}
@(test) fuzz_css_2 :: proc(t: ^testing.T) {run_css(t, 2, 0)}
@(test) fuzz_css_3 :: proc(t: ^testing.T) {run_css(t, 3, 0)}
@(test) fuzz_css_4 :: proc(t: ^testing.T) {run_css(t, 4, 1)}
@(test) fuzz_css_5 :: proc(t: ^testing.T) {run_css(t, 5, 1)}
@(test) fuzz_css_6 :: proc(t: ^testing.T) {run_css(t, 6, 1)}
@(test) fuzz_css_7 :: proc(t: ^testing.T) {run_css(t, 7, 1)}
@(test) fuzz_css_8 :: proc(t: ^testing.T) {run_css(t, 8, 2)}
@(test) fuzz_css_9 :: proc(t: ^testing.T) {run_css(t, 9, 2)}
@(test) fuzz_css_10 :: proc(t: ^testing.T) {run_css(t, 10, 2)}
@(test) fuzz_css_11 :: proc(t: ^testing.T) {run_css(t, 11, 2)}

// --- Font and image files ------------------------------------------------------

FONT_SEED := #load("../../assets/fonts/Inter-Regular.ttf")

// WOFF and WOFF2 files (of a subset of Inter, and a CFF font): their
// decoders (zlib; Brotli and the glyf, loca and hmtx transforms) are
// fuzzed with the fonts.
WOFF_SEEDS := [?][]u8 {
	#load("../data/formats/inter.woff"),
	#load("../data/formats/inter.woff2"),
	#load("../data/formats/inter-hmtx.woff2"),
	#load("../data/formats/inter-null.woff2"),
	#load("../data/formats/cff.woff2"),
	#load("../data/formats/collection-hmtx.woff2"),
}

// The SVG files the SVG workers mutate: the tests' fixtures.
SVG_SEEDS := #load_directory("../data/svg")

// The fonts the font workers mutate: the files FUZZ_FONTS lists (paths
// separated by ':'), to reach the parsers Inter does not (CFF, CFF2, gvar,
// CBDT, collections), else Inter and WOFF_SEEDS. `ok` is false when a file
// cannot be read.
font_seeds :: proc(t: ^testing.T) -> (seeds: [][]u8, ok: bool) {
	list := os.get_env("FUZZ_FONTS", context.temp_allocator)
	if list == "" {
		seeds = make([][]u8, 1 + len(WOFF_SEEDS))
		seeds[0] = FONT_SEED
		copy(seeds[1:], WOFF_SEEDS[:])
		return seeds, true
	}
	paths := strings.split(list, ":", context.temp_allocator)
	seeds = make([][]u8, len(paths))
	for path, k in paths {
		data, err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, err == nil, "FUZZ_FONTS: cannot read %s: %v", path, err) {
			delete_font_seeds(seeds)
			return nil, false
		}
		seeds[k] = data
	}
	return seeds, true
}

delete_font_seeds :: proc(seeds: [][]u8) {
	if os.get_env("FUZZ_FONTS", context.temp_allocator) != "" do for s in seeds do delete(s)
	delete(seeds)
}

// Binary mutations: bytes flipped, zeroed or set to extremes (most in the
// first 4 KiB: the table directory and the small tables), spans cut or
// duplicated, the end cut.
mutate_binary :: proc(r: ^Rng, b: ^[dynamic]u8) {
	n := len(b)
	if n == 0 do return
	EXTREMES := [?]u8{0, 0xff, 0x7f, 0x80, 1}
	switch pick(r, 8) {
	case 0, 1, 2:
		for _ in 0 ..< 1 + pick(r, 8) {
			at := pick(r, min(n, 4096)) if pick(r, 3) > 0 else pick(r, n)
			b[at] = u8(rnd(r)) if pick(r, 2) == 0 else EXTREMES[pick(r, len(EXTREMES))]
		}
	case 3:
		at := pick(r, min(n, 4096))
		for k in at ..< min(at + 4, n) do b[k] = 0xff
	case 4:
		resize(b, pick(r, n))
	case 5:
		a := pick(r, n)
		remove_range(b, a, a + min(1 + pick(r, 64), n - a))
	case 6:
		a := pick(r, n)
		span := make([]u8, min(1 + pick(r, 64), n - a), context.temp_allocator)
		copy(span, b[a:])
		inject_at(b, pick(r, n + 1), ..span)
	case 7:
		at := pick(r, max(n - 4, 1))
		for k in at ..< min(at + 4, n) do b[k] = 0
	}
}

// A font that may be broken: registered (or refused), then text in it
// laid out, rendered, selected and measured.
exercise_font :: proc(data: []u8) {
	ui := gler.create({size = {240, 160}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	_ = gler.add_font(ui, "Fz", data)
	_ = gler.add_font(ui, "Fz", data, weight = 700, italic = true)
	gler.add_stylesheet(ui, "f.css", `#root { font-family: Fz; font-size: 17px } #b { font-weight: 700; font-style: italic; letter-spacing: 1px } #v { writing-mode: vertical-rl; height: 100px }`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("Hello fi ffl Wörld 123 مرحبا é 日本", id = "t"),
		gler.text("Bold italic AV To", id = "b"),
		gler.text("日本語 ab", id = "v"),
		gler.input("typed text", id = "i"),
	}))
	gler.update(ui)
	gler.focus(ui, gler.find(ui, "i"))
	gler.text_input(ui, "x́y")
	render(ui)
}

// An image that may be broken: registered (or refused) and drawn, scaled
// and as a cursor.
exercise_image :: proc(data: []u8) {
	ui := gler.create({size = {200, 120}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	_ = gler.add_image(ui, "img", data)
	gler.add_stylesheet(ui, "i.css", `#a { width: 37px; height: 21px; object-fit: cover; border-radius: 5px } #c { width: 50px; height: 30px; background-image: url(img); background-size: 13px 7px; cursor: url(img) 2 3, pointer }`)
	gler.mount(ui, gler.row(children = {gler.image("img", id = "a"), gler.image("img"), gler.col(id = "c")}))
	gler.update(ui)
	_ = gler.cursor_at(ui, {150, 10})
	render(ui)
}

// WebP (lossy and lossless, alpha raw and compressed, animated) and JPEG
// files the image workers mutate besides PNGs.
IMAGE_SEEDS := [?][]u8 {
	#load("../data/formats/lossy.webp"),
	#load("../data/formats/lossy-simple.webp"),
	#load("../data/formats/lossy-alpha.webp"),
	#load("../data/formats/lossy-alpha-raw.webp"),
	#load("../data/formats/lossless.webp"),
	#load("../data/formats/animated.webp"),
	#load("../data/formats/halves.jpg"),
	#load("../data/formats/halves-progressive.jpg"),
}

// A PNG of a few pixels made here (a seed for the image worker).
png_seed :: proc(r: ^Rng) -> []u8 {
	w, h := 1 + pick(r, 40), 1 + pick(r, 40)
	c := raster.make_canvas(w, h, {u8(rnd(r)), u8(rnd(r)), u8(rnd(r)), u8(rnd(r))}, context.temp_allocator)
	for &p in c.pixels do if pick(r, 4) == 0 do p = {u8(rnd(r)), u8(rnd(r)), u8(rnd(r)), u8(rnd(r))}
	data, _ := raster.encode_png(&c, context.temp_allocator)
	return data
}

// Mutated fonts (k even) or images (k odd); the input is left in the work
// directory while it runs (`.ttf` or `.png` for fuzz-repro).
run_files :: proc(t: ^testing.T, k: int) {
	testing.set_fail_timeout(t, time.Duration(FUZZ_SECONDS + 60) * time.Second)
	if !enter_work_dir(t) do return
	r := seeded(k, 99)
	fonts := k % 2 == 0
	seeds: [][]u8
	if fonts {
		ok: bool
		seeds, ok = font_seeds(t)
		if !ok do return
	}
	defer if fonts do delete_font_seeds(seeds)
	path := work_path(fmt.tprintf("file%d.%s", k, "ttf" if fonts else "png"))
	defer delete(path)
	slowest := Slowest{path = work_path(fmt.tprintf("slowest%d.%s", k, "ttf" if fonts else "png"))}
	defer delete(slowest.path)
	start := time.tick_now()
	n := 0
	for time.tick_since(start) < time.Duration(FUZZ_SECONDS) * time.Second {
		buf := make([dynamic]u8)
		switch {
		case !fonts:         append(&buf, ..(png_seed(&r) if pick(&r, 2) == 0 else IMAGE_SEEDS[pick(&r, len(IMAGE_SEEDS))]))
		case len(seeds) > 1: append(&buf, ..seeds[pick(&r, len(seeds))])
		case:                append(&buf, ..seeds[0])
		}
		if !fonts && pick(&r, 5) == 0 do inject_at(&buf, 0, ..[]u8{0xff, 0xd8, 0xff, 0xe0}) // a JPEG's start, garbage after
		for _ in 0 ..< 1 + pick(&r, 6) do mutate_binary(&r, &buf)
		start_input(&slowest, path, buf[:])
		if fonts do exercise_font(buf[:])
		else do exercise_image(buf[:])
		end_input(&slowest, buf[:])
		delete(buf)
		free_all(context.temp_allocator)
		n += 1
	}
	drop_input(path)
	log.infof("%d %s files, the slowest %v: %s", n, "font" if fonts else "image", slowest.took, slowest.path)
}

@(test) fuzz_files_0 :: proc(t: ^testing.T) {run_files(t, 0)}
@(test) fuzz_files_1 :: proc(t: ^testing.T) {run_files(t, 1)}
@(test) fuzz_files_2 :: proc(t: ^testing.T) {run_files(t, 2)}
@(test) fuzz_files_3 :: proc(t: ^testing.T) {run_files(t, 3)}

// Pieces of SVG the SVG workers put into files: elements (unclosed,
// nested, referencing each other), attributes with extreme or broken
// values, path data, XML's own syntax.
SVG_TOKENS := [?]string{"<g>", "</g>", "<g opacity=\".5\">", "<g transform=\"rotate(30) scale(1e9)\">", "<defs>", "</defs>", "<use href=\"#a\"/>", "<use href=\"#b\" x=\"3\"/>", "<use xlink:href=\"#a\" width=\"50%\"/>", " id=\"a\"", " id=\"b\"", "<symbol id=\"a\" viewBox=\"0 0 1 1\">", "</symbol>", "<svg viewBox=\"0 0 0 1\">", "<svg x=\"1\" width=\"-5\">", "</svg>", "<path d=\"M0 0", "\"/>", "<rect width=\"10\" height=\"1e30\" rx=\"-1\"/>", "<circle r=\"5\"/>", "<ellipse rx=\"0\" ry=\"3\"/>", "<line x2=\"NaN\"/>", "<polyline points=\"1 2 3\"/>", "<polygon points=\"0,0 1e38,1e38 -1e38,5\"/>", " fill=\"url(#a) red\"", " fill=\"url(#g)\"", " stroke=\"currentColor\"", " stroke-width=\"1e9\"", " stroke-width=\"0.0001\"", " stroke-dasharray=\"0 0.0001\"", " stroke-dasharray=\"1e-30,1\"", " stroke-dashoffset=\"-1e30\"", " stroke-linejoin=\"round\"", " stroke-linecap=\"square\"", " stroke-miterlimit=\"1e30\"", " fill-rule=\"evenodd\"", " transform=\"matrix(0 0 0 0 0 0)\"", " transform=\"skewX(90)\"", " transform=\"translate(", " style=\"fill:none;stroke:red;;\"", " style=\"color: inherit; opacity: 200%\"", " display=\"none\"", " preserveAspectRatio=\"xMaxYMin slice\"", "<linearGradient id=\"g\" href=\"#g\" spreadMethod=\"repeat\" x2=\"0.001\">", "<radialGradient id=\"g\" fr=\"2\" fx=\"5\" r=\"0.0001\" spreadMethod=\"reflect\">", "<stop offset=\"2\" stop-color=\"currentColor\"/>", "<stop offset=\"-1%\" style=\"stop-opacity: .3\"/>", "</linearGradient>", "</radialGradient>", " A1 1 0 1 1", " a0 0 0 0 0 5 5", " C1e30 0 0 1e30", " Z", " z m", " Q", " T", " S", " H", " v", "e+", "e-99", "1e40", "&amp;", "&#0;", "&#x10ffff;", "&nope;", "<!--", "-->", "<![CDATA[", "]]>", "<?x ?>", "<!DOCTYPE svg [<!ENTITY a \"b\">]>", "\"", "'", "<", ">", "/>", "=", "\x00", "\xff"}

// One random edit of SVG text: an edit `mutate` makes (cut, delete, a
// span duplicated, a number replaced, a byte), or an SVG piece put in.
mutate_svg :: proc(r: ^Rng, b: ^[dynamic]u8) {
	if pick(r, 2) == 0 {
		inject_at(b, pick(r, len(b) + 1), SVG_TOKENS[pick(r, len(SVG_TOKENS))])
		return
	}
	for {
		before := len(b)
		mutate(r, b)
		if len(b) != before || pick(r, 2) == 0 do return // `mutate`'s CSS tokens mean little here: one in two kept
	}
}

// An SVG that may be broken: drawn by the image paths (exercise_image:
// node, scaled, background, cursor) and on its own at a random size.
// Whether it was well-formed (drawn, not refused).
exercise_svg :: proc(r: ^Rng, data: []u8) -> bool {
	exercise_image(data)
	w, h := 1 + pick(r, 300), 1 + pick(r, 300)
	px, _, err := svg.render(data, w, h, {200, 0, 0, 255}, context.temp_allocator)
	if err == "" do delete(px, context.temp_allocator)
	return err == ""
}

// Mutated SVG files (the tests' fixtures); the input is left in the work
// directory while it runs (`.svg` for fuzz-repro).
run_svg :: proc(t: ^testing.T, k: int) {
	testing.set_fail_timeout(t, time.Duration(FUZZ_SECONDS + 60) * time.Second)
	if !enter_work_dir(t) do return
	r := seeded(k, 55)
	seeds := make([dynamic][]u8, context.allocator)
	defer delete(seeds)
	for f in SVG_SEEDS do if strings.has_suffix(f.name, ".svg") do append(&seeds, f.data)
	path := work_path(fmt.tprintf("svg%d.svg", k))
	defer delete(path)
	slowest := Slowest{path = work_path(fmt.tprintf("slowest%d.svg", k))}
	defer delete(slowest.path)
	start := time.tick_now()
	n, drawn := 0, 0
	for time.tick_since(start) < time.Duration(FUZZ_SECONDS) * time.Second {
		buf := make([dynamic]u8)
		append(&buf, ..seeds[pick(&r, len(seeds))])
		for _ in 0 ..< 1 + pick(&r, 4) do mutate_svg(&r, &buf)
		start_input(&slowest, path, buf[:])
		if exercise_svg(&r, buf[:]) do drawn += 1
		end_input(&slowest, buf[:])
		delete(buf)
		free_all(context.temp_allocator)
		n += 1
	}
	drop_input(path)
	log.infof("%d SVG files, %d well-formed, the slowest %v: %s", n, drawn, slowest.took, slowest.path)
}

@(test) fuzz_svg_0 :: proc(t: ^testing.T) {run_svg(t, 0)}
@(test) fuzz_svg_1 :: proc(t: ^testing.T) {run_svg(t, 1)}

CMDS := [?]string{"help", "tree", "files", "dump", "pick", "explain", "click", "hover", "move", "down", "up", "focus", "blur", "type", "key", "fill", "choose", "slide", "wheel", "scroll", "check", "screenshot", "expect", "record", "clock", "css", "errors", "media", "matches", "popover", "clipboard", "diff", "drag", "drop", "select", "selection", "wait", "window", "windows", "zoom", "quit", "bogus", ""}

ARGS := [?]string{":text(two)", "button:contains(o", ":role(button)", "\"#list :role(x):text(\"", "*:text(()):contains())", ",:text(a)", "--controls", "--depth", "--cancel", "--not", "#b1", ".row", "nosuch", "#", ".", "*", ">", "#b1 >", "::before", "-1", "0", "1e9", "99999999999", "NaN", "inf", "abc", "\"unterminated", "'q'", "50", "20", "-0", "3.5", "tab", "shift+tab", "ctrl+", "+", "primary+a", "--labels", "--target", "--contrast", "--pid", "#list", "#s1", "#d1", "two", "#i1", "#ta", "#rg", "#tabs", "#ck", "dark", "prefers-color-scheme", "(min-width: 100px)", "(", "step", "settle", "pause", "stop", "#root", "#t1", "text", "{", "}", "\\", "%d", "%s", "{}", "\xff", "y", "x", "#img", "#c1", "#tg", "#box::before", ":root", "enter", "space", "escape", "left", "f99", "a+b+c", "1 2", ","}

VALID := [?]string{"popover #mn 40 30", "popover #mn #b1 end", "popover #pp #i1", "popover #pp 300 230", "choose #mn One", "choose #mn More", "hover #more", "click #more", "key d", "click #b1", "focus #i1", "type hello", "key tab", "hover #b1", "down 60 20", "up 70 30", "wheel 100 150 0 40", "clock step 100", "size 200 150", "choose #d1 two", "slide #s1 50", "fill #i1 xyz", "scroll #list 30", "media prefers-color-scheme dark", "focus #ta", "key primary+a", "click #c1", "click #ck", "key enter", "move 10 10", "clock settle", "focus #d1", "key down", "key space", "focus #s1", "key right", "key end", "key home", "focus #rg", "size 0 0", "size 1 1", "key escape", "key shift+tab", "type \xc3", "key backspace", "key delete", "key left", "key up", "size 16384 2", "size 2 16384", "size 0.01 0.01", "size 100000 100000", "size 1e30 5", "size 3000 2000", "screenshot big", "perf", "perf reset", "perf frames on 1.5", "check", "click #lk", "hover #b1", "clock step 600"}

BASE_CSS :: `
#root { gap: 4px; padding: 4px }
.row { gap: 4px; transition: padding 200ms }
.row:hover { padding: 6px }
#list { height: 60px }
#box { display: grid; grid-template-columns: 1fr 1fr }
#t1::before { content: "> " }
button:focus-visible { outline: 2px solid #ff0000 }
@keyframes pulse { from { opacity: 1 } to { opacity: 0.2 } }
#inner { width: 20px; height: 20px; animation: pulse 300ms 2 }
@keyframes goes { to { opacity: 0; translate: 5px 3px; rotate: 10deg } }
* { leave-animation: goes 200ms }
.hidden { display: none }
`

run_commands :: proc(script, out_dir: string) {
	ui := gler.create({size = {320, 240}, quiet = true, ignore_args = true, no_window = true, commands_name = "fuzz.txt", commands = script, out_dir = out_dir})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "fuzz.css", BASE_CSS)
	build_tree(ui, false)
	for waits := 0; gler.wait(ui) && waits < 5000; waits += 1 {
		gler.animate_changes(ui, gler.root(ui))
		fill(ui)
		change_rows(ui, waits + len(script))
		// Drawn on the way: what closes or goes leaves a picture of what was drawn.
		if size := gler.window_size(ui); waits % 3 == 0 && size.x * size.y < 200_000 do gler.render(ui, context.temp_allocator)
	}
}

// A few valid commands, then one or two with random arguments.
run_cmd :: proc(t: ^testing.T, k: int) {
	testing.set_fail_timeout(t, time.Duration(FUZZ_SECONDS + 60) * time.Second)
	if !enter_work_dir(t) do return
	r := seeded(k, 77)
	path := work_path(fmt.tprintf("cmd%d.txt", k))
	defer delete(path)
	slowest := Slowest{path = work_path(fmt.tprintf("slowest%d.txt", k))}
	defer delete(slowest.path)
	out_dir := work_path(fmt.tprintf("cmd%d-out", k))
	defer delete(out_dir)
	start := time.tick_now()
	n := 0
	for time.tick_since(start) < time.Duration(FUZZ_SECONDS) * time.Second {
		b := strings.builder_make()
		for _ in 0 ..< pick(&r, 4) do fmt.sbprintln(&b, VALID[pick(&r, len(VALID))])
		for _ in 0 ..< 1 + pick(&r, 2) {
			strings.write_string(&b, CMDS[pick(&r, len(CMDS))])
			for _ in 0 ..< pick(&r, 6) {
				strings.write_byte(&b, ' ')
				strings.write_string(&b, ARGS[pick(&r, len(ARGS))])
			}
			strings.write_byte(&b, '\n')
		}
		script := strings.to_string(b)
		start_input(&slowest, path, transmute([]u8)script)
		run_commands(script, out_dir)
		if !strings.contains(script, "wait ") do end_input(&slowest, transmute([]u8)script) // (one sits out its time)
		strings.builder_destroy(&b)
		free_all(context.temp_allocator)
		n += 1
	}
	drop_input(path)
	log.infof("%d commands files, the slowest %v: %s", n, slowest.took, slowest.path)
}

@(test) fuzz_cmd_0 :: proc(t: ^testing.T) {run_cmd(t, 0)}
@(test) fuzz_cmd_1 :: proc(t: ^testing.T) {run_cmd(t, 1)}
@(test) fuzz_cmd_2 :: proc(t: ^testing.T) {run_cmd(t, 2)}
@(test) fuzz_cmd_3 :: proc(t: ^testing.T) {run_cmd(t, 3)}

// Replays one input a worker left behind: FUZZ_REPRO=FILE (a .css file is a
// stylesheet, a .ttf a font, a .png an image, a .svg an SVG image, anything else a commands file); FUZZ_RICH=1 for the mixed-script
// tree. Does nothing without FUZZ_REPRO.
@(test)
fuzz_repro :: proc(t: ^testing.T) {
	path := os.get_env("FUZZ_REPRO", context.temp_allocator)
	if path == "" do return
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "cannot read %s: %v", path, err) do return
	defer delete(data)
	if !enter_work_dir(t) do return // after reading FILE, which may be relative
	if strings.contains(path, ".css") { // (or FILE.css-seedN: stuck_test.odin)
		exercise(string(data), os.get_env("FUZZ_RICH", context.temp_allocator) != "", gpu = true)
	} else if strings.contains(path, ".ttf") {
		exercise_font(data)
	} else if strings.contains(path, ".png") {
		exercise_image(data)
	} else if strings.contains(path, ".svg") {
		r := seeded(0, 55)
		_ = exercise_svg(&r, data)
	} else {
		out_dir := work_path("repro-out")
		defer delete(out_dir)
		run_commands(string(data), out_dir)
	}
}
