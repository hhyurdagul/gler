package gler_tests

import "core:log"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"
import raster "../gler/raster"

// Styled ranges of a text (gler/highlight.odin).

@(private = "file")
LOOKS :: `
#t { font-size: 16px; width: 260px; }
.kw { color: rgb(200, 0, 0); }
::highlight(kw) { color: rgb(200, 0, 0); }
::highlight(bg) { background-color: rgb(255, 255, 0); }
::highlight(both) { color: rgb(0, 0, 200); background-color: rgb(0, 255, 255); }
#t::highlight(typo) { text-decoration: underline 2px rgb(0, 160, 0); }
`

@(private = "file")
Px :: [4]u8

@(private = "file")
picture :: proc(ui: ^gler.UI) -> raster.Canvas {
	gler.update(ui)
	return gler.render(ui, context.temp_allocator)
}

@(private = "file")
count :: proc(c: raster.Canvas, px: Px, r: gler.Rect) -> (n: int) {
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if c.pixels[y * c.w + x] == px do n += 1
	return
}

@(private = "file")
same :: proc(a, b: raster.Canvas) -> bool {
	for p, k in a.pixels do if p != b.pixels[k] do return false
	return true
}

@(test)
highlight_colors_as_a_span_does :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS, {300, 100})
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.para(id = "t", children = {gler.span("let "), gler.span("answer", class = "kw"), gler.span(" be a number that wraps")}))
	want := picture(ui)
	gler.remove(ui, p)
	texts := [?]gler.Desc{gler.text("let answer be a number that wraps", id = "t"), gler.para(id = "t", children = {gler.span("let ans"), gler.span("wer be a number that wraps")})}
	for d in texts {
		node := gler.mount(ui, d)
		gler.set_highlights(ui, node, {{4, 10, "kw"}})
		got := picture(ui)
		if d.children == nil do testing.expect(t, same(want, got), "colored as a span of its own is")
		testing.expect(t, count(got, {200, 0, 0, 255}, {0, 0, 300, 40}) > 20)
		// And gone again.
		gler.set_highlights(ui, node, nil)
		testing.expect_value(t, count(picture(ui), {200, 0, 0, 255}, {0, 0, 300, 100}), 0)
		gler.remove(ui, node)
	}
}

@(test)
highlights_move_with_typing :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS + "textarea, input { border: 0; padding: 0; color: black; outline: none; accent-color: transparent; caret-color: transparent; }", {300, 200})
	defer gler.destroy(ui)
	for field in ([]gler.Desc{gler.textarea("one two three", id = "t"), gler.input("one two three", id = "t"), gler.para(id = "t", editable = true, children = {gler.span("one two three")})}) {
		n := gler.mount(ui, field)
		r := gler.rect(ui, n)
		gler.update(ui)
		gler.focus(ui, n)
		gler.set_highlights(ui, n, {{4, 7, "bg"}}) // "two"
		// What shows after each edit is what highlighting that word afresh shows.
		check :: proc(t: ^testing.T, ui: ^gler.UI, n: gler.Node, value, word: string, loc := #caller_location) {
			text := gler.rich_text(ui, n) if gler.node_kind(ui, n) == .Text else gler.get_text(ui, n)
			testing.expect_value(t, text, value, loc = loc)
			got := picture(ui)
			at := strings.index(text, word)
			gler.set_highlights(ui, n, nil)
			gler.set_highlights(ui, n, {{at, at + len(word), "bg"}})
			testing.expect(t, same(got, picture(ui)), word, loc = loc)
			testing.expect(t, count(got, {255, 255, 0, 255}, {0, 0, 300, 200}) > 50, word, loc = loc)
		}
		gler.set_selection(ui, n, 0, 0)
		gler.text_input(ui, "X ")
		check(t, ui, n, "X one two three", "two")
		gler.set_selection(ui, n, 8, 8) // inside: it grows
		gler.text_input(ui, "-")
		check(t, ui, n, "X one tw-o three", "tw-o")
		gler.set_selection(ui, n, 10, 10) // at its end: in it
		gler.text_input(ui, "s")
		check(t, ui, n, "X one tw-os three", "tw-os")
		gler.set_selection(ui, n, 1, 8) // cut from before it into it
		gler.text_input(ui, "+")
		check(t, ui, n, "X+-os three", "-os")
		gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
		testing.expect_value(t, gler.rich_text(ui, n) if gler.node_kind(ui, n) == .Text else gler.get_text(ui, n), "X one tw-os three")
		gler.set_selection(ui, n, 0, 17)
		gler.text_input(ui, "all new")
		testing.expect_value(t, count(picture(ui), {255, 255, 0, 255}, {0, 0, 300, 200}), 0)
		_ = r
		gler.remove(ui, n)
	}
}

@(test)
overlapping_highlights_add_up :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS, {300, 60})
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.text("aaaa bbbb cccc dddd", id = "t"))
	// Yellow under all, cyan over a part of it with a color, a line under both.
	gler.set_highlights(ui, n, {{0, 19, "bg"}, {5, 14, "both"}, {10, 19, "typo"}, {7, 7, "kw"}, {500, 600, "kw"}})
	c := picture(ui)
	r := gler.rect(ui, n)
	testing.expect(t, count(c, {255, 255, 0, 255}, r) > 200)
	testing.expect(t, count(c, {0, 255, 255, 255}, r) > 200)
	testing.expect(t, count(c, {0, 0, 200, 255}, r) > 20)
	testing.expect(t, count(c, {0, 160, 0, 255}, r) > 60)
	// The same painted as four that do not overlap, in any order.
	gler.set_highlights(ui, n, {{14, 19, "bg"}, {14, 19, "typo"}, {5, 10, "both"}, {10, 14, "typo"}, {0, 5, "bg"}, {10, 14, "both"}})
	testing.expect(t, same(c, picture(ui)))
	// A rule that changes repaints; a name no rule styles shows nothing.
	gler.add_stylesheet(ui, "more.css", "::highlight(bg) { background-color: rgb(9, 9, 9); }")
	testing.expect(t, count(picture(ui), {9, 9, 9, 255}, r) > 200)
	gler.set_highlights(ui, n, {{0, 4, "nothing"}})
	plain := picture(ui)
	gler.set_highlights(ui, n, nil)
	testing.expect(t, same(plain, picture(ui)))
}

// Ranges at random, against the same worked out byte by byte.
@(test)
random_highlights_add_up :: proc(t: ^testing.T) {
	NAMES := [?]string{"kw", "bg", "both", "typo", "nothing"}
	ui := new_ui(LOOKS)
	defer gler.destroy(ui)
	TEXT :: "abcdefghijklmnopqrstuvwxyz"
	n := gler.mount(ui, gler.text(TEXT, id = "t"))
	rand.reset(7)
	for round in 0 ..< 300 {
		list := make([]gler.Highlight, 2 + rand.int_max(9), context.temp_allocator)
		for &r in list {
			r.from = rand.int_max(len(TEXT))
			r.to = r.from + 1 + rand.int_max(len(TEXT) - r.from)
			r.name = rand.choice(NAMES[:])
		}
		gler.set_highlights(ui, n, list)
		_ = picture(ui)
		h := ui.highlights[n.index]
		looks: [len(NAMES)]type_of(h.looks[0])
		for name, k in NAMES do for l in h.looks do if l.name == name do looks[k] = l
		for at in 0 ..< len(TEXT) {
			want, got: type_of(h.segs[0])
			for r in list do if r.from <= at && at < r.to do for name, k in NAMES do if name == r.name {
				if looks[k].color != nil do want.color = looks[k].color
				if looks[k].background[3] > 0 do want.background = looks[k].background
				if looks[k].decoration.lines != {} do want.decoration = looks[k].decoration
			}
			for s in h.segs do if int(s.from) <= at && at < int(s.to) do got = s
			got.from, got.to = 0, 0
			if !testing.expectf(t, got == want, "round %d, byte %d of %v: %v, not %v", round, at, list, got, want) do return
		}
	}
}

// Thousands of ranges in one another do not take the square of their count.
@(test)
nested_highlights_are_quick :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS)
	defer gler.destroy(ui)
	N :: 10_000
	n := gler.mount(ui, gler.textarea(strings.repeat("ab\n", N, context.temp_allocator), id = "t"))
	_ = picture(ui)
	list := make([]gler.Highlight, N, context.temp_allocator)
	for &r, k in list do r = {k, 3 * N - k, "bg" if k % 2 == 0 else "both"}
	gler.set_highlights(ui, n, list)
	start := time.tick_now()
	_ = picture(ui)
	took := time.tick_since(start)
	testing.expectf(t, took < 500 * time.Millisecond, "%v", took) // (2.5 s before; some 20 ms)
	log.debug("nested highlights:", took)
}

@(test)
highlights_during_a_composition :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS + "input { caret-color: transparent; outline: none; }", {300, 60})
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.input("ab cd", id = "t"))
	gler.focus(ui, n)
	gler.set_highlights(ui, n, {{3, 5, "both"}})
	gler.set_selection(ui, n, 0, 0)
	gler.set_preedit(ui, "xyz")
	got := picture(ui)
	gler.set_preedit(ui, "")
	gler.text_input(ui, "xyz")
	committed := picture(ui)
	r := gler.rect(ui, n)
	testing.expect_value(t, count(got, {0, 255, 255, 255}, r), count(committed, {0, 255, 255, 255}, r))
	// A password shows none.
	gler.set_password(ui, n, true)
	testing.expect_value(t, count(picture(ui), {0, 255, 255, 255}, r), 0)
}

@(test)
highlights_are_no_edit :: proc(t: ^testing.T) {
	ui := new_ui(LOOKS)
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.textarea("one", id = "t"))
	gler.focus(ui, n)
	gler.update(ui)
	for gler.poll(ui) != nil && len(ui.events) > 0 do clear(&ui.events)
	gler.set_highlights(ui, n, {{0, 3, "kw"}})
	gler.update(ui)
	testing.expect_value(t, len(gler.poll(ui)), 0)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, n), "one")
	gler.update(ui)
	frame := gler.frame(ui)
	gler.set_highlights(ui, n, {{0, 3, "kw"}}) // the same again
	gler.update(ui)
	testing.expect_value(t, gler.frame(ui), frame)
}

@(test)
highlight_rules_are_checked :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "bad.css", "::highlight { color: red; }\n::highlight() { color: red; }\n::highlight(a b) { color: red; }\ntext::highlight( ok ) { color: red; }\n::highlight(a):hover { color: red; }")
	testing.expect_value(t, len(errs), 4)
	testing.expect_value(t, errs[0].message, "::highlight() takes a name, ::highlight(typo)")
	testing.expect_value(t, errs[1].message, "::highlight() takes one name, ::highlight(typo)")
	testing.expect_value(t, errs[3].message, "nothing can follow the pseudo-element '::highlight'")
}
