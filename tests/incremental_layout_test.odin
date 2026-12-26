package gler_tests

import "core:strings"
import "core:testing"
import "../gler"

// Incremental layout (gler/layout.odin) lays out only what a change can
// reach. Under CHECKED, as in these tests, every incremental layout is
// compared with a whole one node by node (rects, boxes, ink, sizes, scroll,
// lines) and panics on the first difference. These tests drive random
// sequences of changes through it, and at the end compare the tree with a
// fresh UI built from what the tree has become.

@(private = "file")
CSS :: `
#page { height: 100%; gap: 4px; padding: 6px }
.scroll { overflow: auto; height: 120px; flex-shrink: 0 }
.w1 { width: 150px }
.h1 { height: 70px }
.grow { flex: 1 }
.pad { padding: 4px 6% }
.mpct { margin-left: 4% }
.wrap { flex-wrap: wrap }
.rowd { flex-direction: row }
.colwrap { flex-direction: column; flex-wrap: wrap; height: 160px }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(90px, 1fr)); gap: 3px }
.hide { display: none }
.abs { position: absolute; top: 3px; right: 5px; width: 40% }
.rel { position: relative; left: 7px; top: 2px }
.center { align-items: center; justify-content: center }
.big { font-size: 21px; line-height: 1.4 }
.clamp { line-clamp: 2 }
.nowrap { white-space: nowrap }
.vert { writing-mode: vertical-rl; height: 110px }
.ratio { aspect-ratio: 3 }
.half { width: 50% }
.rtl { direction: rtl }
.tf { transform: rotate(4deg) }
.minw { min-width: 0 }
.basis { flex-basis: 80px }
.edge { border: 3px solid; margin: 5px }
.shadow { box-shadow: 0 4px 14px 3px black }
.ring { outline: 3px solid red; outline-offset: 2px }
.op { opacity: 0.5 }
.tshadow { text-shadow: 3px 3px 6px black }
`

@(private = "file")
CLASSES := []string{"scroll", "w1", "h1", "grow", "pad", "mpct", "wrap", "rowd", "colwrap", "grid", "hide", "abs", "rel", "center", "big", "clamp", "nowrap", "vert", "ratio", "half", "rtl", "tf", "minw", "basis", "edge", "shadow", "ring", "op", "tshadow"}

@(private = "file")
WORDS := []string{"layout", "a", "incremental", "box", "wraps", "here", "and", "text", "moves", "only", "what", "changed", "W", "longerwordthanmost", "x"}

@(private = "file")
Rng :: struct {
	s: u64,
}

@(private = "file")
next :: proc(r: ^Rng, n: int) -> int {
	r.s = r.s * 6364136223846793005 + 1442695040888963407
	return int((r.s >> 33) % u64(n))
}

// `n` random words (temp-allocated), now and then a line break.
@(private = "file")
words :: proc(r: ^Rng, n: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for k in 0 ..< n {
		if k > 0 do strings.write_byte(&b, '\n' if next(r, 12) == 0 else ' ')
		strings.write_string(&b, WORDS[next(r, len(WORDS))])
	}
	return strings.to_string(b)
}

// A long multi-paragraph text: past wrap_node's memo threshold, so edits of
// it reuse the lines of the paragraphs they leave alone.
@(private = "file")
long_text :: proc(r: ^Rng) -> string {
	b := strings.builder_make(context.temp_allocator)
	for strings.builder_len(b) < 3000 {
		strings.write_string(&b, words(r, 6 + next(r, 20)))
		strings.write_byte(&b, '\n' if next(r, 3) == 0 else ' ')
	}
	return strings.to_string(b)
}

@(private = "file")
Msg :: enum {
	Go,
}

// A paragraph of 1 to 4 spans of random words (a link now and then).
@(private = "file")
span_para :: proc(r: ^Rng, class := "") -> gler.Desc {
	kids := make([]gler.Desc, 1 + next(r, 4), context.temp_allocator)
	for &k in kids do k = random_span(r)
	return gler.para(class = class, children = kids)
}

@(private = "file")
random_span :: proc(r: ^Rng) -> gler.Desc {
	w := words(r, 1 + next(r, 5))
	switch next(r, 4) {
	case 0: return gler.link(w, Msg.Go)
	case 1: return gler.span(w, class = CLASSES[next(r, len(CLASSES))])
	}
	return gler.span(strings.concatenate({w, " "}, context.temp_allocator))
}

@(private = "file")
initial :: proc(r: ^Rng) -> gler.Desc {
	cells := make([]gler.Desc, 6, context.temp_allocator)
	for &c in cells do c = gler.text(words(r, 1 + next(r, 6)))
	paras := make([]gler.Desc, 10, context.temp_allocator)
	for &p, k in paras do p = span_para(r) if k % 3 == 1 else gler.text(words(r, 4 + next(r, 30)))
	items := make([]gler.Desc, 8, context.temp_allocator)
	for &it, k in items do it = gler.row(class = "w1" if k % 2 == 0 else "", children = {gler.text(words(r, 2)), gler.button("+", Msg.Go)})
	return gler.col(id = "page", children = {
		gler.row(children = {gler.text(words(r, 3)), gler.input(words(r, 2)), gler.button("Go", Msg.Go), gler.text("0", class = "grow")}),
		gler.col(class = "grid", children = cells),
		gler.col(class = "scroll", children = paras),
		gler.row(class = "wrap", children = items),
		gler.col(class = "abs", children = {gler.text(words(r, 4))}),
		gler.textarea(long_text(r), class = "h1"),
		gler.list(30, 18, class = "scroll"),
		gler.col(children = {gler.text(words(r, 8), class = "clamp"), span_para(r, "clamp"), gler.row(children = {gler.text(words(r, 5)), span_para(r)})}),
	})
}

// Every node below `n` (the list's rows left out: the list builds them).
@(private = "file")
collect :: proc(ui: ^gler.UI, n: gler.Node, out: ^[dynamic]gler.Node) {
	if gler.node_kind(ui, n) == .List do return
	for c in gler.children(ui, n) {
		append(out, c)
		collect(ui, c, out)
	}
}

// One random change.
@(private = "file")
change :: proc(ui: ^gler.UI, r: ^Rng) {
	nodes := make([dynamic]gler.Node, context.temp_allocator)
	collect(ui, gler.root(ui), &nodes)
	if len(nodes) == 0 do return
	n := nodes[next(r, len(nodes))]
	kind := gler.node_kind(ui, n)
	switch next(r, 11) {
	case 0, 1:
		if kind == .Text || kind == .Button || kind == .Span || kind == .Link do gler.set_text(ui, n, words(r, 1 + next(r, 12)))
	case 2, 3:
		c := CLASSES[next(r, len(CLASSES))]
		gler.set_class(ui, n, c, !gler.has_class(ui, n, c))
	case 4:
		if kind == .Col || kind == .Row {
			d: gler.Desc
			switch next(r, 4) {
			case 0: d = gler.text(words(r, 1 + next(r, 10)))
			case 1: d = gler.row(children = {gler.text(words(r, 2)), gler.text(words(r, 1))})
			case 2: d = gler.col(class = CLASSES[next(r, len(CLASSES))], children = {gler.text(words(r, 3))})
			case 3: d = span_para(r)
			}
			gler.add(ui, n, d)
		} else if kind == .Text {
			gler.add(ui, n, random_span(r)) // a text gains a span after its own text
		}
	case 5:
		if len(nodes) > 12 do gler.remove(ui, n)
	case 6:
		gler.set_window_size(ui, {f32(300 + next(r, 500)), f32(200 + next(r, 400))})
	case 7:
		gler.scroll_to(ui, n, {f32(next(r, 200)), f32(next(r, 400))})
	case 8:
		// An edit inside a long text: a few words in, a paragraph break, or
		// a cut, at the start, the end or between.
		for m in nodes do if gler.node_kind(ui, m) == .Textarea {
			old := gler.get_text(ui, m)
			at := next(r, len(old) + 1)
			if next(r, 3) == 0 do at = 0 if next(r, 2) == 0 else len(old)
			for at > 0 && at < len(old) && old[at] & 0xC0 == 0x80 do at -= 1
			ins := ""
			cut := 0
			switch next(r, 3) {
			case 0: ins = words(r, 1 + next(r, 4))
			case 1: ins = "\n"
			case 2: cut = min(next(r, 40), len(old) - at)
			}
			gler.set_text(ui, m, strings.concatenate({old[:at], ins, old[at + cut:]}, context.temp_allocator))
			break
		}
	case 9:
		for m in nodes do if gler.node_kind(ui, m) == .Input || gler.node_kind(ui, m) == .Textarea {
			if next(r, 2) == 0 do continue
			gler.focus(ui, m)
			gler.text_input(ui, words(r, 1))
			break
		}
	case 10:
		for m in nodes do if gler.node_kind(ui, m) == .List {
			gler.set_list_count(ui, m, next(r, 60))
			break
		}
	}
}

// What node `n` has become, as a Desc to build afresh.
@(private = "file")
describe :: proc(ui: ^gler.UI, n: gler.Node) -> gler.Desc {
	b := strings.builder_make(context.temp_allocator)
	for c in CLASSES do if gler.has_class(ui, n, c) {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, c)
	}
	class := strings.to_string(b)
	text := gler.get_text(ui, n)
	id := gler.node_id(ui, n)
	#partial switch gler.node_kind(ui, n) {
	case .Text:
		// Its spans after its own text.
		kids := gler.children(ui, n)
		for c in kids do if !gler.has_class(ui, c, "hide") do text = text[:len(text) - len(gler.get_text(ui, c))]
		d := gler.text(text, id = id, class = class)
		d.children = make([]gler.Desc, len(kids), context.temp_allocator)
		for c, k in kids do d.children[k] = describe(ui, c)
		return d
	case .Span:     return gler.span(text, id = id, class = class)
	case .Link:     return gler.link(text, Msg.Go, id = id, class = class)
	case .Button:   return gler.button(text, Msg.Go, id = id, class = class)
	case .Input:    return gler.input(text, id = id, class = class)
	case .Textarea: return gler.textarea(text, id = id, class = class)
	case .List:     return gler.list(gler.list_count(ui, n), 18, id = id, class = class)
	}
	kids := gler.children(ui, n)
	descs := make([]gler.Desc, len(kids), context.temp_allocator)
	for c, k in kids do descs[k] = describe(ui, c)
	if gler.node_kind(ui, n) == .Row do return gler.row(id = id, class = class, children = descs)
	return gler.col(id = id, class = class, children = descs)
}

// The rects of `n`'s subtree in tree order (a list's rows left out).
@(private = "file")
rects :: proc(ui: ^gler.UI, n: gler.Node, out: ^[dynamic]gler.Rect) {
	append(out, gler.rect(ui, n))
	if gler.node_kind(ui, n) == .List do return
	for c in gler.children(ui, n) do rects(ui, c, out)
}

@(private = "file")
scrolls :: proc(ui: ^gler.UI, n: gler.Node, out: ^[dynamic][2]f32) {
	append(out, gler.scroll_offset(ui, n))
	if gler.node_kind(ui, n) == .List do return
	for c in gler.children(ui, n) do scrolls(ui, c, out)
}

@(private = "file")
apply_scrolls :: proc(ui: ^gler.UI, n: gler.Node, offsets: [][2]f32, next: ^int) {
	o := offsets[next^]
	next^ += 1
	if o != {} do gler.scroll_to(ui, n, o)
	if gler.node_kind(ui, n) == .List do return
	for c in gler.children(ui, n) do apply_scrolls(ui, c, offsets, next)
}

// More sequences: -define:INCREMENTAL_SEEDS=N.
@(private = "file")
INCREMENTAL_SEEDS :: #config(INCREMENTAL_SEEDS, 32)

@(test)
incremental_layout_matches_whole :: proc(t: ^testing.T) {
	for seed in 0 ..< INCREMENTAL_SEEDS {
		r := Rng{u64(seed) * 7919 + 1}
		ui := new_ui(CSS, {640, 480})
		gler.mount(ui, initial(&r))
		gler.update(ui)
		for _ in 0 ..< 60 {
			for _ in 0 ..= next(&r, 2) do change(ui, &r)
			gler.update(ui) // CHECKED: compared with a whole layout here
		}
		// A fresh UI built from what the tree has become lays out the same.
		fresh := new_ui(CSS, {gler.window_size(ui).x, gler.window_size(ui).y})
		gler.set_window_size(fresh, gler.window_size(ui))
		page := gler.children(ui, gler.root(ui))
		for p in page do gler.mount(fresh, describe(ui, p))
		gler.update(fresh)
		offsets := make([dynamic][2]f32, context.temp_allocator)
		scrolls(ui, gler.root(ui), &offsets)
		at := 0
		apply_scrolls(fresh, gler.root(fresh), offsets[:], &at)
		gler.update(fresh)
		got := make([dynamic]gler.Rect, context.temp_allocator)
		want := make([dynamic]gler.Rect, context.temp_allocator)
		rects(ui, gler.root(ui), &got)
		rects(fresh, gler.root(fresh), &want)
		testing.expectf(t, len(got) == len(want), "seed %d: %d nodes, a fresh UI %d", seed, len(got), len(want))
		for k in 0 ..< min(len(got), len(want)) {
			if got[k] != want[k] {
				testing.expectf(t, false, "seed %d: node %d at %v, in a fresh UI %v", seed, k, got[k], want[k])
				break
			}
		}
		gler.destroy(fresh)
		gler.destroy(ui)
		free_all(context.temp_allocator)
	}
}

// A box that becomes a layer, or stops being one, leaves or joins its
// parent's ink even when its own ink stays: an incremental layout computes
// the parent's again (make fuzz found the root's ink left too large or too
// small when a hovered row became positioned or blended).
@(test)
incremental_layout_layer_leaves_parent_ink :: proc(t: ^testing.T) {
	css := `#page { height: 100px } #tall { height: 900px; flex-shrink: 0 } .rel { position: relative } .blend { mix-blend-mode: multiply }`
	ui := new_ui(css, {300, 200})
	defer gler.destroy(ui)
	tree :: proc(class: string) -> gler.Desc {
		return gler.col(id = "page", children = {gler.col(id = "tall", class = class, children = {gler.text("x")})})
	}
	gler.mount(ui, tree(""))
	gler.update(ui)
	tall := gler.find(ui, "tall")
	for class in ([]string{"rel", "blend"}) {
		for on in ([]bool{true, false}) {
			gler.set_class(ui, tall, class, on)
			gler.update(ui) // CHECKED: compared with a whole layout here
			fresh := new_ui(css, {300, 200})
			gler.mount(fresh, tree(class if on else ""))
			gler.update(fresh)
			for id in ([]string{"page", "tall"}) {
				got, want := ui.nodes[gler.find(ui, id).index].ink, fresh.nodes[gler.find(fresh, id).index].ink
				testing.expectf(t, got == want, "#%s with .%s %v: ink %v, a fresh UI's %v", id, class, on, got, want)
			}
			testing.expectf(t, ui.nodes[gler.root(ui).index].ink == fresh.nodes[gler.root(fresh).index].ink, "window with .%s %v: ink %v, a fresh UI's %v", class, on, ui.nodes[gler.root(ui).index].ink, fresh.nodes[gler.root(fresh).index].ink)
			gler.destroy(fresh)
		}
	}
}
