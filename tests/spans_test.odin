package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Paragraphs of spans (`para`, `span`, `link`; gler/runs.odin): one inline
// text across its spans, each a node for selectors, hit testing, focus,
// accessibility and incremental layout.

@(private = "file")
Msg :: enum {
	Open,
}

@(private = "file")
CSS :: `
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000; background: #ffffff }
.b { font-weight: 700 }
.code { background: #ff0000; padding: 0 4px; border: 1px solid #00ff00 }
.big { font-size: 32px; line-height: 40px }
#p { width: 120px }
`

@(private = "file")
para_ui :: proc(css := CSS) -> ^gler.UI {
	ui := new_ui(css, {400, 300})
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "p", children = {
			gler.span("Some ", id = "s1"),
			gler.span("bold text", id = "s2", class = "b"),
			gler.span(" and ", id = "s3"),
			gler.link("a link here", Msg.Open, data = 7, id = "l"),
			gler.span(" end.", id = "s4"),
		}),
	}))
	gler.update(ui)
	return ui
}

@(private = "file")
r_of :: proc(ui: ^gler.UI, id: string) -> gler.Rect {return gler.rect(ui, gler.find(ui, id))}

@(private = "file")
center :: proc(r: gler.Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

// One text wraps across span boundaries: the spans sit on its lines in
// order, a span that wraps spans two lines, and the paragraph is as tall as
// its lines.
@(test)
spans_wrap_as_one_text :: proc(t: ^testing.T) {
	ui := para_ui(CSS + "#p { width: 90px }")
	defer gler.destroy(ui)
	p := r_of(ui, "p")
	testing.expectf(t, p.h >= 60 && p.h <= 100, "several lines of 20px: %v", p.h)
	s1, s2, s4 := r_of(ui, "s1"), r_of(ui, "s2"), r_of(ui, "s4")
	testing.expectf(t, s1.y < p.y + 20 && abs(s1.x - p.x) < 0.5, "the first span starts the first line: %v in %v", s1, p)
	// "Some bold" fits 90px, "text" wraps: a break inside the span, so it
	// covers two lines, from the first line's end to the next one's start.
	testing.expectf(t, s2.h > 30 && abs(s2.x - p.x) < 0.5, "the wrapped span covers two lines: %v", s2)
	testing.expectf(t, s4.y + s4.h > p.y + p.h - 20, "the last span ends on the last line: %v in %v", s4, p)
	for id in ([]string{"s1", "s2", "s3", "l", "s4"}) {
		r := r_of(ui, id)
		// (A space at a wrap hangs past the line's end.)
		testing.expectf(t, r.x >= p.x - 0.5 && r.x + r.w <= p.x + p.w + 6 && r.y >= p.y && r.y + r.h <= p.y + p.h, "%s inside the paragraph: %v in %v", id, r, p)
	}
}

// Spans of different sizes share a baseline: the line grows to the tallest
// run's line box, and the glyphs of each sit on the same row of pixels.
@(test)
spans_share_a_baseline :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {400, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "q", children = {gler.span("xx ", id = "small"), gler.span("XX", id = "large", class = "big"), gler.span(" xx", id = "after")}),
	}))
	gler.update(ui)
	q := r_of(ui, "q")
	testing.expectf(t, abs(q.h - 40) < 0.5, "one line as tall as the large span's: %v", q.h)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	bottom :: proc(c: ^raster.Canvas, r: gler.Rect) -> int {
		b := -1
		for y in max(int(r.y), 0) ..< min(int(r.y + r.h), c.h) do for x in max(int(r.x), 0) ..< min(int(r.x + r.w), c.w) {
			if raster.pixel(c, x, y).r < 128 do b = y
		}
		return b
	}
	band := gler.Rect{0, q.y, 0, q.h}
	small, large, after := r_of(ui, "small"), r_of(ui, "large"), r_of(ui, "after")
	bs := bottom(&c, {small.x, band.y, small.w, band.h})
	bl := bottom(&c, {large.x, band.y, large.w, band.h})
	ba := bottom(&c, {after.x, band.y, after.w, band.h})
	testing.expectf(t, bs > 0 && abs(bs - bl) <= 1 && abs(ba - bl) <= 1, "glyph bottoms on one baseline: %d, %d, %d", bs, bl, ba)
	testing.expectf(t, large.h > small.h, "the large span's box is taller: %v vs %v", large, small)
}

// Bidi goes over a line whole, whatever spans it is in: right-to-left words
// show right to left in a paragraph of either direction, left-to-right ones
// left to right.
@(test)
spans_show_in_bidi_order :: proc(t: ^testing.T) {
	ui := new_ui(CSS + "#r, #l, #e { width: 300px } #r, #e { direction: rtl }", {400, 200})
	defer gler.destroy(ui)
	hebrew :: proc(id: string, a, b, c: string) -> gler.Desc {
		return gler.para(id = id, children = {gler.span("\u05D0\u05D1 ", id = a), gler.span("\u05D2\u05D3 ", id = b, class = "b"), gler.span("\u05D4\u05D5", id = c)})
	}
	gler.mount(ui, gler.col(id = "root", children = {
		hebrew("r", "ra", "rb", "rc"),
		hebrew("l", "la", "lb", "lc"),
		gler.para(id = "e", children = {gler.span("one ", id = "ea"), gler.span("two ", id = "eb", class = "b"), gler.span("three", id = "ec")}),
	}))
	gler.update(ui)
	for p in ([][3]string{{"ra", "rb", "rc"}, {"la", "lb", "lc"}, {"ec", "eb", "ea"}}) {
		a, b, c := r_of(ui, p[0]), r_of(ui, p[1]), r_of(ui, p[2])
		testing.expectf(t, a.x > b.x && b.x > c.x, "%v: right to left: %v %v %v", p, a.x, b.x, c.x)
	}
	r := gler.Rect{0, 0, 300, 0}
	a, l := r_of(ui, "ra"), r_of(ui, "lc")
	testing.expectf(t, abs(a.x + a.w - r.w) < 1, "the first span at the right edge: %v", a)
	testing.expectf(t, abs(l.x) < 1, "the last one at the left edge of a left-to-right paragraph: %v", l)
}

// Hit testing finds the span under a point (a point past the line's text
// is the paragraph's); a click on a link reports its action and data.
@(test)
spans_hit_and_links :: proc(t: ^testing.T) {
	ui := para_ui()
	defer gler.destroy(ui)
	pn, l := gler.find(ui, "p"), gler.find(ui, "l")
	s1 := r_of(ui, "s1")
	hit, ok := gler.node_at(ui, center(s1))
	testing.expect(t, ok && hit == gler.find(ui, "s1"), "the span under its center")
	hit, ok = gler.node_at(ui, center(r_of(ui, "l")))
	testing.expect(t, ok && hit == l, "the link under its center")
	p := r_of(ui, "p")
	hit, ok = gler.node_at(ui, {p.x + p.w - 1, p.y + p.h - 2})
	testing.expectf(t, ok && hit == pn, "past the last line's text: the paragraph, got %v", hit)
	n := len(without_focus(ui))
	testing.expect_value(t, gler.click(ui, l), gler.Click_Result.Clicked)
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), n + 1)
	if len(evs) > n {
		msg, is := gler.action(evs[n], Msg)
		testing.expect(t, is && msg == .Open && evs[n].action.data == 7 && evs[n].node == l, "the link's action")
	}
	f, has := gler.focused(ui)
	testing.expect(t, has && f == l, "a click focuses the link")
	testing.expect_value(t, gler.cursor_at(ui, center(r_of(ui, "l"))), gler.Cursor.Pointer)
	testing.expect_value(t, gler.cursor_at(ui, center(s1)), gler.Cursor.Text)
}

// Tab reaches a link (:focus-visible), Enter activates it; a disabled link
// takes no focus.
@(test)
spans_link_keyboard :: proc(t: ^testing.T) {
	ui := new_ui(CSS + "link:focus-visible { color: #ff0000 }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(children = {gler.span("see "), gler.link("off", Msg.Open, id = "off", disabled = true), gler.span(" and "), gler.link("here", Msg.Open, data = 2, id = "on")}),
	}))
	gler.update(ui)
	on := gler.find(ui, "on")
	gler.key_down(ui, .Tab)
	f, has := gler.focused(ui)
	testing.expect(t, has && f == on, "Tab skips the disabled link, reaches the other")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, on).color, gler.Color{255, 0, 0, 255})
	n := len(gler.poll(ui))
	gler.key_down(ui, .Enter)
	evs := gler.poll(ui)
	testing.expect(t, len(evs) == n + 1 && evs[n].kind == .Action && evs[n].action.data == 2 && evs[n].key == .Enter, "Enter activates the link")
	testing.expect(t, !gler.focus(ui, gler.find(ui, "off")), "a disabled link takes no focus")
}

// Selectors match spans: type, class, :hover on the span under the pointer
// (and its paragraph), structure among its siblings.
@(test)
spans_match_selectors :: proc(t: ^testing.T) {
	ui := para_ui(CSS + `
span:first-child { color: #0000ff }
#p > span.b { letter-spacing: 1px }
span:hover { color: #ff0000 }
text:hover { background: #eeeeee }
link:hover { text-decoration-color: #00ff00 }
`)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s1")).color, gler.Color{0, 0, 255, 255})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s2")).letter_spacing, 1)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s2")).font_weight, 700)
	gler.pointer_move(ui, center(r_of(ui, "s3")))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s3")).color, gler.Color{255, 0, 0, 255})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s4")).color, gler.Color{0, 0, 0, 255})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "p")).background, gler.Color{0xee, 0xee, 0xee, 255})
	sel, err := gler.find_all(ui, "#p span")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(sel), 4)
}

// A span's text or style change lays out its paragraph again and nothing
// else: the paragraph alone is marked (its ancestors only to reach it);
// CHECKED compares each such layout with a whole one. A color change lays
// out nothing.
@(test)
spans_edit_lays_out_the_paragraph :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ".red { color: #ff0000 }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("before", id = "t0"),
		gler.para(id = "q", children = {gler.span("one ", id = "a"), gler.span("two", id = "b")}),
		gler.text("after", id = "t1"),
	}))
	gler.update(ui)
	// What the next layout lays out again (layout.odin, mark_layout).
	marked :: proc(ui: ^gler.UI, id: string) -> bool {
		n := gler.find(ui, id).index
		return ui.nodes[n].lay_epoch == ui.lay_epoch && ui.nodes[n].lay & {.Self, .Style} != {}
	}
	b0 := r_of(ui, "b")
	gler.set_text(ui, gler.find(ui, "a"), "one longer ")
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1") && !marked(ui, "root") && !marked(ui, "b"), "only the paragraph (and the span itself) is laid out again")
	gler.update(ui)
	testing.expectf(t, r_of(ui, "b").x > b0.x, "the next span moved along: %v -> %v", b0, r_of(ui, "b"))
	// A style change of a span (its font size) relays the paragraph out.
	gler.set_class(ui, gler.find(ui, "b"), "big", true)
	gler.update(ui)
	testing.expectf(t, abs(r_of(ui, "q").h - 40) < 0.5, "the line grew to the large span: %v", r_of(ui, "q"))
	// A color is no layout.
	layouts := ui.perf.stages[.Layout].calls
	gler.set_class(ui, gler.find(ui, "a"), "red", true)
	gler.update(ui)
	testing.expect_value(t, ui.perf.stages[.Layout].calls, layouts)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).color, gler.Color{255, 0, 0, 255})
	// Spans added and removed.
	gler.add(ui, gler.find(ui, "q"), gler.span(" three", id = "c"))
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1"), "an added span lays out its paragraph")
	gler.update(ui)
	testing.expect(t, r_of(ui, "c").x > r_of(ui, "b").x, "an added span follows")
	gler.remove(ui, gler.find(ui, "a"))
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1"), "a removed span lays out its paragraph")
	gler.update(ui)
	testing.expectf(t, abs(r_of(ui, "b").x - r_of(ui, "q").x) < 0.5, "the next span takes the removed one's place: %v", r_of(ui, "b"))
}

// Accessibility: the paragraph is a label named by all its text; its links
// are link children (plain spans are part of its text).
@(test)
spans_accessibility :: proc(t: ^testing.T) {
	ui := para_ui()
	defer gler.destroy(ui)
	tree := gler.a11y_tree(ui)
	p, l := gler.find(ui, "p"), gler.find(ui, "l")
	pk, lk := -1, -1
	for a, k in tree {
		if a.node == p do pk = k
		if a.node == l do lk = k
		testing.expectf(t, gler.node_kind(ui, a.node) != .Span, "a plain span is part of its paragraph")
	}
	testing.expect(t, pk >= 0 && lk >= 0)
	if pk < 0 || lk < 0 do return
	testing.expect_value(t, tree[pk].role, gler.Role.Label)
	testing.expect_value(t, tree[pk].name, "Some bold text and a link here end.")
	testing.expect_value(t, tree[lk].role, gler.Role.Link)
	testing.expect_value(t, tree[lk].name, "a link here")
	testing.expect_value(t, tree[lk].parent, i32(pk))
	testing.expect(t, .Focusable in tree[lk].states && .Activate in gler.a11y_actions_of(ui, l))
	n := len(without_focus(ui))
	testing.expect(t, gler.a11y_do(ui, l, .Activate))
	testing.expect_value(t, len(without_focus(ui)), n + 1)
}

// A selection runs across spans: dragging from one span into another
// selects the text between, copied whole; a double click selects a word
// that spans join.
@(test)
spans_select_across :: proc(t: ^testing.T) {
	ui := para_ui()
	defer gler.destroy(ui)
	gler.add(ui, gler.find(ui, "root"), gler.para(id = "w", children = {gler.span("half", id = "w1"), gler.span("way", id = "w2", class = "b"), gler.span(" there")}))
	gler.update(ui)
	s1, s2 := r_of(ui, "s1"), r_of(ui, "s2")
	gler.pointer_down(ui, {s1.x + 1, s1.y + s1.h / 2})
	gler.pointer_move(ui, {s2.x + s2.w - 0.5, s2.y + s2.h / 2})
	gler.pointer_up(ui, {s2.x + s2.w - 0.5, s2.y + s2.h / 2})
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "Some bold text")
	w1 := r_of(ui, "w1")
	gler.pointer_down(ui, center(w1), clicks = 2)
	gler.pointer_up(ui, center(w1))
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "halfway")
	// Editing a span drops the selection (its offsets moved): nothing to copy.
	gler.set_text(ui, gler.find(ui, "w1"), "mid")
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "halfway")
}

// Span backgrounds, borders and decorations paint where the span is, and
// under :hover they repaint without a layout.
@(test)
spans_paint_boxes :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {400, 120})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(children = {gler.span("call "), gler.span("f(x)", id = "code", class = "code"), gler.span(" now")}),
	}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	code := r_of(ui, "code")
	reds, greens := 0, 0
	for y in 0 ..< c.h do for x in 0 ..< c.w {
		px := raster.pixel(&c, x, y)
		inside := f32(x) >= code.x - 1 && f32(x) < code.x + code.w + 1 && f32(y) >= code.y - 1 && f32(y) < code.y + code.h + 1
		if px.r > 200 && px.g < 60 && px.b < 60 {
			reds += 1
			testing.expectf(t, inside, "red at %d,%d outside the span's box %v", x, y, code)
		}
		if px.g > 200 && px.r < 60 && px.b < 60 do greens += 1
	}
	testing.expectf(t, reds > 50 && greens > 20, "the span's background and border painted: %d, %d", reds, greens)
}

// Changing only a paragraph's text-align (or text-align-last) moves its
// spans and links: their boxes follow, as in a UI built with that alignment.
@(test)
alignment_alone_moves_span_boxes :: proc(t: ^testing.T) {
	for prop in ([]string{"text-align: right", "text-align-last: center"}) {
		css := strings.concatenate({CSS, "#p { width: 300px } #p.moved { ", prop, " }"}, context.temp_allocator)
		ui := para_ui(css)
		gler.set_class(ui, gler.find(ui, "p"), "moved", true)
		gler.update(ui)
		// A fresh UI with the class from the start.
		twin := new_ui(css, {400, 300})
		gler.mount(twin, gler.col(id = "root", children = {
			gler.para(id = "p", class = "moved", children = {
				gler.span("Some ", id = "s1"),
				gler.span("bold text", id = "s2", class = "b"),
				gler.span(" and ", id = "s3"),
				gler.link("a link here", Msg.Open, data = 7, id = "l"),
				gler.span(" end.", id = "s4"),
			}),
		}))
		gler.update(twin)
		for id in ([]string{"s1", "s2", "l", "s4"}) {
			got, want := r_of(ui, id), r_of(twin, id)
			testing.expectf(t, got == want, "%s: #%s is at %v, %v in a fresh UI", prop, id, got, want)
		}
		l := r_of(twin, "l")
		hit, ok := gler.node_at(ui, center(l))
		testing.expectf(t, ok && hit == gler.find(ui, "l"), "%s: the link is not hit where it shows", prop)
		gler.destroy(ui)
		gler.destroy(twin)
	}
}

// Hiding (or showing) a span takes its text out of its paragraph's: a
// selection over that text goes, so nothing half-a-character is copied.
@(test)
hiding_a_span_drops_the_selection :: proc(t: ^testing.T) {
	ui := new_ui(`.gone { display: none }`, {300, 100})
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.para(id = "p", children = {gler.span("a", id = "a"), gler.span("é", id = "e")}))
	gler.update(ui)
	r := gler.rect(ui, p)
	gler.pointer_down(ui, {r.x + 1, r.y + r.h / 2}, clicks = 3) // select all
	gler.pointer_up(ui, {r.x + 1, r.y + r.h / 2})
	ui.nodes[p.index].anchor, ui.nodes[p.index].caret = 0, 1 // just "a"
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "a")
	for hide in ([]bool{true, false}) {
		gler.set_class(ui, gler.find(ui, "a"), "gone", hide)
		gler.update(ui)
		gler.key_down(ui, .C, {gler.PRIMARY_MOD}) // nothing selected: the clipboard keeps "a"
		testing.expectf(t, ui.clipboard == "a", "hidden %v: copied %q", hide, ui.clipboard)
	}
}

// A selection across many spans repaints its text in ::selection's color
// in every span, once per stretch of the line (not once per span).
@(test)
selection_recolors_every_span :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #ffffff } #p { white-space: nowrap; color: #000000; font-size: 20px } .s:nth-child(odd) { font-weight: 700 } #p::selection { color: #ff0000; background-color: transparent }`, {600, 100})
	defer gler.destroy(ui)
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for k in 0 ..< 12 do append(&kids, gler.span(fmt.tprintf("w%d ", k), class = "s", id = fmt.tprintf("s%d", k)))
	p := gler.mount(ui, gler.para(id = "p", children = kids[:]))
	gler.update(ui)
	r := gler.rect(ui, p)
	gler.pointer_down(ui, {r.x + 1, r.y + r.h / 2}, clicks = 3)
	gler.pointer_up(ui, {r.x + 1, r.y + r.h / 2})
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	for k in 0 ..< 12 {
		b := gler.rect(ui, gler.find(ui, fmt.tprintf("s%d", k)))
		red, black := 0, 0
		for y in int(b.y) ..< int(b.y + b.h) do for x in int(b.x) ..< int(b.x + b.w) {
			px := canvas.pixels[y * canvas.w + x]
			if px.r > 200 && px.g < 80 do red += 1
			if px.r < 60 && px.g < 60 && px.b < 60 do black += 1
		}
		testing.expectf(t, red > 5 && black == 0, "span %d: %d red, %d black px", k, red, black)
	}
}

// A span's box edges are not lost at a '\n' (browsers keep a box's edge with
// the forced break next to it): one ending right after the '\n' ends on its
// line, its padding after its text there; one starting at the '\n' starts
// there, an empty box with its padding at the line's end. A box edge after
// spaces at a wrap takes room though the spaces hang: the line breaks
// before the word it would not fit with, and min-content counts it.
@(test)
spans_box_edges_at_breaks :: proc(t: ^testing.T) {
	ui := new_ui(CSS + `
.end { background: #ff0000; padding-right: 30px }
.start { background: #ff0000; padding-left: 30px }
#w { width: 70px }
.min { display: grid; grid-template-columns: min-content }
`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "p", children = {gler.span("ab\n", id = "e", class = "end"), gler.span("cd", id = "after")}),
		gler.para(id = "q", children = {gler.span("ab", id = "before"), gler.span("\ncd", id = "s", class = "start")}),
		gler.para(id = "w", children = {gler.span("x aaaa ", id = "pad", class = "end"), gler.span("bbbb", id = "next")}),
		gler.col(class = "min", children = {gler.para(id = "m", children = {gler.span("x aaaa ", class = "end"), gler.span("bbbb")})}),
	}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red_to :: proc(c: ^raster.Canvas, r: gler.Rect) -> int {
		x1 := -1
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			p := raster.pixel(c, x, y)
			if p.r > 200 && p.g < 80 && p.b < 80 do x1 = max(x1, x)
		}
		return x1
	}
	// "ab" then its padding on the first line; "cd" starts the second.
	e, after, p := r_of(ui, "e"), r_of(ui, "after"), r_of(ui, "p")
	ab := r_of(ui, "before").w
	testing.expectf(t, abs(e.w - (ab + 30)) < 0.5 && e.h <= 20, "the box ends on the first line: %v (ab %v)", e, ab)
	testing.expectf(t, abs(red_to(&c, {p.x, p.y, 200, 20}) - int(p.x + ab + 29)) <= 1, "its padding painted after ab")
	testing.expectf(t, abs(after.x - p.x) < 0.5 && after.y >= p.y + 19, "cd starts the second line: %v", after)
	// An empty box with its padding after "ab"; "cd" from the line's start.
	q, s := r_of(ui, "q"), r_of(ui, "s")
	testing.expectf(t, abs(red_to(&c, {q.x, q.y, 200, 20}) - int(q.x + ab + 29)) <= 1, "the box's start after ab: red to %d", red_to(&c, {q.x, q.y, 200, 20}))
	testing.expectf(t, s.y < q.y + 1 && s.h > 30, "the box on both lines: %v", s)
	// "x aaaa" fits 70px, not with the 30px after "aaaa ": "x " | "aaaa " | "bbbb".
	w, pad := r_of(ui, "w"), r_of(ui, "pad")
	testing.expectf(t, abs(w.h - 60) < 0.5, "three lines: %v", w.h)
	testing.expectf(t, pad.x + pad.w <= w.x + w.w + 0.5, "the padding within the paragraph: %v in %v", pad, w)
	testing.expectf(t, r_of(ui, "m").w >= r_of(ui, "next").w + 25, "min-content counts the padding: %v", r_of(ui, "m").w)
}

// A paragraph's spans paint a line at a time, as browsers paint line
// boxes: its boxes, then its text shadows, then its text. With line-height
// under the font's height, the second line's box covers the first line's
// descenders (the first line has fewer black pixels than alone); within a
// line, the second span's shadow (drawn over the first span) stays under
// the first span's text (its black pixels as without shadows).
@(test)
spans_paint_line_by_line :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff; color: #000000; font-size: 20px; line-height: 14px; gap: 20px }
.p { width: 60px }
.bg { background: #ff0000 }
.sh { text-shadow: -16px 0 #00ff00 }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "two", class = "p", children = {gler.span("gggg gggg", class = "bg")}),
		gler.para(id = "one", class = "p", children = {gler.span("gggg", class = "bg")}),
		gler.para(children = {gler.span("gg", id = "first"), gler.span("gg", class = "sh")}),
		gler.para(children = {gler.span("gg", id = "plain"), gler.span("gg")}),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// Black pixels (glyphs' insides: their edges blend with what is under
	// them) in the first 14 px rows of `r`.
	black :: proc(c: ^raster.Canvas, r: gler.Rect) -> int {
		n := 0
		for y in int(r.y) ..< int(r.y + 14) do for x in int(r.x) ..< int(r.x + r.w) {
			p := raster.pixel(c, x, y)
			if p.r < 10 && p.g < 10 && p.b < 10 do n += 1
		}
		return n
	}
	two, one := r_of(ui, "two"), r_of(ui, "one")
	testing.expectf(t, abs(two.h - 28) < 0.5 && abs(one.h - 14) < 0.5, "two lines, one line: %v %v", two.h, one.h)
	n2, n1 := black(&c, two), black(&c, one)
	testing.expectf(t, n1 > 0 && n2 * 10 < n1 * 9, "the second line's box over the first line's descenders: %d vs %d black pixels", n2, n1)
	first, plain := r_of(ui, "first"), r_of(ui, "plain")
	nf, np := black(&c, first), black(&c, plain)
	testing.expectf(t, np > 0 && abs(nf - np) * 50 <= np, "the first span's text over the second's shadow: %d vs %d black pixels", nf, np)
}

// Each line is as tall as what is on it, and all that asks where a line is goes
// by that: the caret, the point under the mouse, a highlight, a selection; so
// does a paragraph whose span changes its size later.
@(test)
spans_make_only_their_line_taller :: proc(t: ^testing.T) {
	ui := new_ui(CSS + `
#p { width: 200px }
#p::highlight(find) { background: #0000ff }
#p::selection { background: #ff00ff }
`, {400, 300})
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "p", editable = true, ref = &p, children = {gler.span("One\n", id = "a", class = "big"), gler.span("two\nthree\nfour", id = "b")}),
	}))
	gler.update(ui)
	rows :: proc(ui: ^gler.UI, color: [3]u8) -> [2]int { // the first and the last with a pixel of it
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		out := [2]int{-1, -1}
		for y in 0 ..< c.h do for x in 0 ..< c.w do if p := raster.pixel(&c, x, y); p.r == color.r && p.g == color.g && p.b == color.b {
			if out[0] < 0 do out[0] = y
			out[1] = y
		}
		return out
	}
	testing.expect_value(t, r_of(ui, "p").h, 40 + 3 * 20)
	gler.focus(ui, p)
	starts := [?]int{0, 4, 8, 14}
	for want, k in ([][3]int{{0, 0, 40}, {5, 40, 20}, {9, 60, 20}, {14, 80, 20}}) { // an offset, its line's top and height
		gler.set_selection(ui, p, want[0], want[0])
		area, _ := gler.ime_area(ui)
		testing.expectf(t, int(area[1]) == want[1] && int(area[3]) == want[2], "the caret on line %d: %v", k, area)
		for y in ([]int{want[1] + 1, want[1] + want[2] - 1}) {
			at := gler.text_offset_at(ui, p, {1, f32(y)})
			testing.expectf(t, at == starts[k], "the start of line %d at y %d: %d", k, y, at)
		}
	}
	gler.set_highlights(ui, p, {{8, 13, "find"}}) // "three"
	testing.expect_value(t, rows(ui, {0, 0, 255}), [2]int{60, 79})
	gler.set_highlights(ui, p, nil)
	gler.set_selection(ui, p, 4, 7) // "two"
	testing.expect_value(t, rows(ui, {255, 0, 255}), [2]int{40, 59})

	gler.set_class(ui, gler.find(ui, "a"), "big", false)
	gler.update(ui)
	testing.expect_value(t, r_of(ui, "p").h, 80)
	gler.set_class(ui, gler.find(ui, "b"), "big", true)
	gler.update(ui)
	testing.expect_value(t, r_of(ui, "p").h, 20 + 3 * 40)
}

// A line without text keeps the paragraph's own line height, and after a line
// break at the end the height of what is typed there.
@(test)
spans_empty_lines :: proc(t: ^testing.T) {
	ui := new_ui(CSS + "#p { width: 200px }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.para(id = "last", children = {gler.span("one\n"), gler.span("Two\n", class = "big")}),
		gler.para(id = "none", editable = true),
		gler.para(id = "small", children = {gler.span("one\ntwo", class = "tiny")}),
	}))
	gler.add_stylesheet(ui, "tiny.css", ".tiny { font-size: 8px; line-height: 10px }")
	gler.update(ui)
	testing.expect_value(t, r_of(ui, "last").h, 20 + 40 + 40)
	testing.expect_value(t, r_of(ui, "none").h, 20)
	testing.expect_value(t, r_of(ui, "small").h, 40)
}

// Vertical lines stand side by side, each as wide as what is on it: a point maps
// to the text there in every writing mode.
@(test)
spans_of_lines_of_two_widths_in_vertical_text :: proc(t: ^testing.T) {
	bands := [?][2]f32{{0, 20}, {20, 60}, {60, 80}}
	ids := [?]string{"a", "b", "c"}
	for mode in ([]string{"vertical-rl", "vertical-lr", "sideways-lr"}) {
		ui := new_ui(strings.concatenate({CSS, "#p { width: 200px; height: 150px; writing-mode: ", mode, " }"}, context.temp_allocator), {400, 300})
		defer gler.destroy(ui)
		p: gler.Node
		gler.mount(ui, gler.col(id = "root", children = {
			gler.para(id = "p", ref = &p, children = {gler.span("one\n", id = "a"), gler.span("Two\n", id = "b", class = "big"), gler.span("three", id = "c")}),
		}))
		gler.update(ui)
		box, a, b, c := r_of(ui, "p"), r_of(ui, "a"), r_of(ui, "b"), r_of(ui, "c")
		// Along the lines' stack from where it starts.
		along :: proc(box, r: gler.Rect, mode: string) -> [2]f32 {
			return {box.x + box.w - r.x - r.w, r.w} if mode == "vertical-rl" else {r.x - box.x, r.w}
		}
		for r, k in ([]gler.Rect{a, b, c}) {
			at := along(box, r, mode)
			band := bands[k]
			testing.expectf(t, at[0] >= band[0] && at[0] + at[1] <= band[1], "%s: span %d in %v: %v", mode, k, band, at)
			testing.expectf(t, gler.text_offset_at(ui, p, center(r)) / 4 == k, "%s: the text at the middle of span %d: %d", mode, k, gler.text_offset_at(ui, p, center(r)))
			hit, _ := gler.node_at(ui, center(r))
			testing.expectf(t, hit == gler.find(ui, ids[k]), "%s: span %d is under its middle", mode, k)
		}
	}
}
