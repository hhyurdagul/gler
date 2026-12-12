package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

// Incremental layout (skald/layout.odin) lays out only what a change can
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
span_para :: proc(r: ^Rng, class := "") -> sk.Desc {
	kids := make([]sk.Desc, 1 + next(r, 4), context.temp_allocator)
	for &k in kids do k = random_span(r)
	return sk.para(class = class, children = kids)
}

@(private = "file")
random_span :: proc(r: ^Rng) -> sk.Desc {
	w := words(r, 1 + next(r, 5))
	switch next(r, 4) {
	case 0: return sk.link(w, Msg.Go)
	case 1: return sk.span(w, class = CLASSES[next(r, len(CLASSES))])
	}
	return sk.span(strings.concatenate({w, " "}, context.temp_allocator))
}

@(private = "file")
initial :: proc(r: ^Rng) -> sk.Desc {
	cells := make([]sk.Desc, 6, context.temp_allocator)
	for &c in cells do c = sk.text(words(r, 1 + next(r, 6)))
	paras := make([]sk.Desc, 10, context.temp_allocator)
	for &p, k in paras do p = span_para(r) if k % 3 == 1 else sk.text(words(r, 4 + next(r, 30)))
	items := make([]sk.Desc, 8, context.temp_allocator)
	for &it, k in items do it = sk.row(class = "w1" if k % 2 == 0 else "", children = {sk.text(words(r, 2)), sk.button("+", Msg.Go)})
	return sk.col(id = "page", children = {
		sk.row(children = {sk.text(words(r, 3)), sk.input(words(r, 2)), sk.button("Go", Msg.Go), sk.text("0", class = "grow")}),
		sk.col(class = "grid", children = cells),
		sk.col(class = "scroll", children = paras),
		sk.row(class = "wrap", children = items),
		sk.col(class = "abs", children = {sk.text(words(r, 4))}),
		sk.textarea(long_text(r), class = "h1"),
		sk.list(30, 18, class = "scroll"),
		sk.col(children = {sk.text(words(r, 8), class = "clamp"), span_para(r, "clamp"), sk.row(children = {sk.text(words(r, 5)), span_para(r)})}),
	})
}

// Every node below `n` (the list's rows left out: the list builds them).
@(private = "file")
collect :: proc(ui: ^sk.UI, n: sk.Node, out: ^[dynamic]sk.Node) {
	if sk.node_kind(ui, n) == .List do return
	for c in sk.children(ui, n) {
		append(out, c)
		collect(ui, c, out)
	}
}

// One random change.
@(private = "file")
change :: proc(ui: ^sk.UI, r: ^Rng) {
	nodes := make([dynamic]sk.Node, context.temp_allocator)
	collect(ui, sk.root(ui), &nodes)
	if len(nodes) == 0 do return
	n := nodes[next(r, len(nodes))]
	kind := sk.node_kind(ui, n)
	switch next(r, 11) {
	case 0, 1:
		if kind == .Text || kind == .Button || kind == .Span || kind == .Link do sk.set_text(ui, n, words(r, 1 + next(r, 12)))
	case 2, 3:
		c := CLASSES[next(r, len(CLASSES))]
		sk.set_class(ui, n, c, !sk.has_class(ui, n, c))
	case 4:
		if kind == .Col || kind == .Row {
			d: sk.Desc
			switch next(r, 4) {
			case 0: d = sk.text(words(r, 1 + next(r, 10)))
			case 1: d = sk.row(children = {sk.text(words(r, 2)), sk.text(words(r, 1))})
			case 2: d = sk.col(class = CLASSES[next(r, len(CLASSES))], children = {sk.text(words(r, 3))})
			case 3: d = span_para(r)
			}
			sk.add(ui, n, d)
		} else if kind == .Text {
			sk.add(ui, n, random_span(r)) // a text gains a span after its own text
		}
	case 5:
		if len(nodes) > 12 do sk.remove(ui, n)
	case 6:
		sk.set_window_size(ui, {f32(300 + next(r, 500)), f32(200 + next(r, 400))})
	case 7:
		sk.scroll_to(ui, n, {f32(next(r, 200)), f32(next(r, 400))})
	case 8:
		// An edit inside a long text: a few words in, a paragraph break, or
		// a cut, at the start, the end or between.
		for m in nodes do if sk.node_kind(ui, m) == .Textarea {
			old := sk.get_text(ui, m)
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
			sk.set_text(ui, m, strings.concatenate({old[:at], ins, old[at + cut:]}, context.temp_allocator))
			break
		}
	case 9:
		for m in nodes do if sk.node_kind(ui, m) == .Input || sk.node_kind(ui, m) == .Textarea {
			if next(r, 2) == 0 do continue
			sk.focus(ui, m)
			sk.text_input(ui, words(r, 1))
			break
		}
	case 10:
		for m in nodes do if sk.node_kind(ui, m) == .List {
			sk.set_list_count(ui, m, next(r, 60))
			break
		}
	}
}

// What node `n` has become, as a Desc to build afresh.
@(private = "file")
describe :: proc(ui: ^sk.UI, n: sk.Node) -> sk.Desc {
	b := strings.builder_make(context.temp_allocator)
	for c in CLASSES do if sk.has_class(ui, n, c) {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, c)
	}
	class := strings.to_string(b)
	text := sk.get_text(ui, n)
	id := sk.node_id(ui, n)
	#partial switch sk.node_kind(ui, n) {
	case .Text:
		// Its spans after its own text.
		d := sk.text(text, id = id, class = class)
		kids := sk.children(ui, n)
		d.children = make([]sk.Desc, len(kids), context.temp_allocator)
		for c, k in kids do d.children[k] = describe(ui, c)
		return d
	case .Span:     return sk.span(text, id = id, class = class)
	case .Link:     return sk.link(text, Msg.Go, id = id, class = class)
	case .Button:   return sk.button(text, Msg.Go, id = id, class = class)
	case .Input:    return sk.input(text, id = id, class = class)
	case .Textarea: return sk.textarea(text, id = id, class = class)
	case .List:     return sk.list(sk.list_count(ui, n), 18, id = id, class = class)
	}
	kids := sk.children(ui, n)
	descs := make([]sk.Desc, len(kids), context.temp_allocator)
	for c, k in kids do descs[k] = describe(ui, c)
	if sk.node_kind(ui, n) == .Row do return sk.row(id = id, class = class, children = descs)
	return sk.col(id = id, class = class, children = descs)
}

// The rects of `n`'s subtree in tree order (a list's rows left out).
@(private = "file")
rects :: proc(ui: ^sk.UI, n: sk.Node, out: ^[dynamic]sk.Rect) {
	append(out, sk.rect(ui, n))
	if sk.node_kind(ui, n) == .List do return
	for c in sk.children(ui, n) do rects(ui, c, out)
}

@(private = "file")
scrolls :: proc(ui: ^sk.UI, n: sk.Node, out: ^[dynamic][2]f32) {
	append(out, sk.scroll_offset(ui, n))
	if sk.node_kind(ui, n) == .List do return
	for c in sk.children(ui, n) do scrolls(ui, c, out)
}

@(private = "file")
apply_scrolls :: proc(ui: ^sk.UI, n: sk.Node, offsets: [][2]f32, next: ^int) {
	o := offsets[next^]
	next^ += 1
	if o != {} do sk.scroll_to(ui, n, o)
	if sk.node_kind(ui, n) == .List do return
	for c in sk.children(ui, n) do apply_scrolls(ui, c, offsets, next)
}

// More sequences: -define:INCREMENTAL_SEEDS=N.
@(private = "file")
INCREMENTAL_SEEDS :: #config(INCREMENTAL_SEEDS, 32)

@(test)
incremental_layout_matches_whole :: proc(t: ^testing.T) {
	for seed in 0 ..< INCREMENTAL_SEEDS {
		r := Rng{u64(seed) * 7919 + 1}
		ui := new_ui(CSS, {640, 480})
		sk.mount(ui, initial(&r))
		sk.update(ui)
		for _ in 0 ..< 60 {
			for _ in 0 ..= next(&r, 2) do change(ui, &r)
			sk.update(ui) // CHECKED: compared with a whole layout here
		}
		// A fresh UI built from what the tree has become lays out the same.
		fresh := new_ui(CSS, {int(sk.window_size(ui).x), int(sk.window_size(ui).y)})
		sk.set_window_size(fresh, sk.window_size(ui))
		page := sk.children(ui, sk.root(ui))
		for p in page do sk.mount(fresh, describe(ui, p))
		sk.update(fresh)
		offsets := make([dynamic][2]f32, context.temp_allocator)
		scrolls(ui, sk.root(ui), &offsets)
		at := 0
		apply_scrolls(fresh, sk.root(fresh), offsets[:], &at)
		sk.update(fresh)
		got := make([dynamic]sk.Rect, context.temp_allocator)
		want := make([dynamic]sk.Rect, context.temp_allocator)
		rects(ui, sk.root(ui), &got)
		rects(fresh, sk.root(fresh), &want)
		testing.expectf(t, len(got) == len(want), "seed %d: %d nodes, a fresh UI %d", seed, len(got), len(want))
		for k in 0 ..< min(len(got), len(want)) {
			if got[k] != want[k] {
				testing.expectf(t, false, "seed %d: node %d at %v, in a fresh UI %v", seed, k, got[k], want[k])
				break
			}
		}
		sk.destroy(fresh)
		sk.destroy(ui)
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
	defer sk.destroy(ui)
	tree :: proc(class: string) -> sk.Desc {
		return sk.col(id = "page", children = {sk.col(id = "tall", class = class, children = {sk.text("x")})})
	}
	sk.mount(ui, tree(""))
	sk.update(ui)
	tall := sk.find(ui, "tall")
	for class in ([]string{"rel", "blend"}) {
		for on in ([]bool{true, false}) {
			sk.set_class(ui, tall, class, on)
			sk.update(ui) // CHECKED: compared with a whole layout here
			fresh := new_ui(css, {300, 200})
			sk.mount(fresh, tree(class if on else ""))
			sk.update(fresh)
			for id in ([]string{"page", "tall"}) {
				got, want := ui.nodes[sk.find(ui, id).index].ink, fresh.nodes[sk.find(fresh, id).index].ink
				testing.expectf(t, got == want, "#%s with .%s %v: ink %v, a fresh UI's %v", id, class, on, got, want)
			}
			testing.expectf(t, ui.nodes[sk.root(ui).index].ink == fresh.nodes[sk.root(fresh).index].ink, "window with .%s %v: ink %v, a fresh UI's %v", class, on, ui.nodes[sk.root(ui).index].ink, fresh.nodes[sk.root(fresh).index].ink)
			sk.destroy(fresh)
		}
	}
}
